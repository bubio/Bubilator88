import AppKit
import CoreImage
import Logging
import ScreenCaptureKit
import Synchronization

nonisolated private let streamLog = Logger(label: "App.WindowStream")

/// A live picture of one of the app's own windows, for `VideoRecorder`.
///
/// Keeps only the newest picture. The recorder takes it once per emulated
/// frame and asks for the next, so the emulator and not the display sets the
/// pace of the video.
///
/// Takes a screenshot per frame instead of using `SCStream`: while a window is
/// being streamed, macOS replaces its close, minimize and zoom buttons with a
/// screen sharing button, which would then be in the video.
///
/// A window that is covered, minimized or hidden with its app is captured as
/// well, as long as it keeps drawing. That holds for `captureSampleBuffer`;
/// `captureImage` fails for the last two.
///
/// `@unchecked Sendable`: the filter is not changed after `init`, and
/// everything that changes is in a `Mutex`.
nonisolated final class WindowStream: @unchecked Sendable {

  /// The longest side of a video. A 2x window on a Retina display is 2560
  /// pixels wide, and ProRes at that size takes about 10 GB per minute.
  static let maxLongSide: CGFloat = 1920

  /// Size of the video in pixels. Stays the same when the window is resized.
  let width: Int
  let height: Int

  private struct Picture: @unchecked Sendable {
    let buffer: CVPixelBuffer
    /// Where in `buffer` the window is, in pixels from the top left.
    let window: CGRect
  }

  private struct State {
    var latest: Picture?
    /// Number of the capture `latest` came from. Captures overlap, and one that
    /// finishes late must not replace a newer picture.
    var latestNumber = 0
    var lastNumber = 0
    var inFlight = 0
    var failuresInARow = 0
  }

  /// A capture takes 10 to 15 ms, less than a frame; this leaves room for a
  /// slow one without letting them pile up.
  private static let maxInFlight = 4
  /// About two seconds of failures end the recording.
  private static let maxFailuresInARow = 120

  private let state = Mutex(State())
  @MainActor private weak var window: NSWindow?
  private let filter: SCContentFilter

  /// Copies values as they are: like the 640×400 recording, the video carries
  /// sRGB values tagged as Rec.709.
  private let context = CIContext(options: [
    .workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false,
  ])

  /// Video size for a window of this many pixels: shrunk to `maxLongSide`, and
  /// even, as H.264 requires. Rounded up, so that a window of odd size gets a
  /// black line instead of being resampled.
  static func videoSize(for pixels: CGSize) -> (width: Int, height: Int) {
    let scale = min(1, maxLongSide / max(pixels.width, pixels.height, 1))
    func even(_ length: CGFloat) -> Int { max(2, (Int((length * scale).rounded()) + 1) / 2 * 2) }
    return (even(pixels.width), even(pixels.height))
  }

  /// Where a window goes in the video: as large as fits, centered. Within 1%
  /// of its own size it is left alone, which keeps single pixels sharp.
  static func placement(of window: CGSize, width: Int, height: Int) -> CGRect {
    var scale = min(CGFloat(width) / window.width, CGFloat(height) / window.height)
    if abs(scale - 1) < 0.01 { scale = 1 }
    let size = CGSize(width: window.width * scale, height: window.height * scale)
    return CGRect(origin: CGPoint(x: ((CGFloat(width) - size.width) / 2).rounded(.down),
                                  y: ((CGFloat(height) - size.height) / 2).rounded(.down)),
                  size: size)
  }

  /// Size of a capture of `area` in which `window` comes out as large as the
  /// video needs it, or at its own size if that is smaller. The area can be
  /// larger than the window; fitting all of it into the video's size would
  /// shrink the window, only for `draw` to enlarge it again.
  static func captureSize(window: CGSize, area: CGSize, pixelsPerPoint: CGFloat,
                          width: Int, height: Int) -> (width: Int, height: Int) {
    let scale = min(pixelsPerPoint, CGFloat(width) / window.width, CGFloat(height) / window.height)
    return (max(1, Int((area.width * scale).rounded(.up))),
            max(1, Int((area.height * scale).rounded(.up))))
  }

  @MainActor
  private init(window: NSWindow, filter: SCContentFilter) {
    self.window = window
    self.filter = filter
    let scale = window.backingScaleFactor
    let size = Self.videoSize(for: CGSize(width: window.frame.width * scale,
                                          height: window.frame.height * scale))
    width = size.width
    height = size.height
  }

  private static func configuration(width: Int, height: Int) -> SCStreamConfiguration {
    let configuration = SCStreamConfiguration()
    configuration.width = width
    configuration.height = height
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.colorSpaceName = CGColorSpace.sRGB
    configuration.showsCursor = false
    configuration.ignoreShadowsSingleWindow = true
    return configuration
  }

  /// Get ready to capture, with a first picture taken. Nil if the window
  /// cannot be captured.
  @MainActor
  static func start(window: NSWindow) async -> WindowStream? {
    do {
      guard let filter = try await WindowCapture.filter(for: window) else { return nil }
      let stream = WindowStream(window: window, filter: filter)
      await withCheckedContinuation { done in stream.requestPicture { done.resume() } }
      return stream.state.withLock { $0.latest != nil } ? stream : nil
    } catch {
      streamLog.error("window capture failed to start: \(error)")
      return nil
    }
  }

  /// Whether the window can no longer be captured.
  var hasFailed: Bool { state.withLock { $0.failuresInARow >= Self.maxFailuresInARow } }

  /// Capture the window as it is now, to become the newest picture.
  func requestPicture(completion: (@Sendable () -> Void)? = nil) {
    let number = state.withLock { state -> Int? in
      guard state.inFlight < Self.maxInFlight else { return nil }
      state.inFlight += 1
      state.lastNumber += 1
      return state.lastNumber
    }
    guard let number else {
      completion?()
      return
    }
    // A screenshot does not tell where in it the window is, and only the main
    // thread can look that up. While that thread is busy the window does not
    // change either.
    DispatchQueue.main.async { [self] in
      guard let window else {
        finish(number, picture: nil, error: nil)
        completion?()
        return
      }
      let frame = window.frame
      let area = WindowCapture.capturedArea(of: window)
      let scale = window.backingScaleFactor
      let size = Self.captureSize(window: frame.size, area: area.size, pixelsPerPoint: scale,
                                  width: width, height: height)
      let position = WindowCapture.position(of: frame, in: area, pixelsPerPoint: scale,
                                            width: size.width, height: size.height)
      SCScreenshotManager.captureSampleBuffer(
        contentFilter: filter,
        configuration: Self.configuration(width: size.width, height: size.height)
      ) { [self] sample, error in
        finish(number,
               picture: sample?.imageBuffer.map { Picture(buffer: $0, window: position) },
               error: error)
        completion?()
      }
    }
  }

  private func finish(_ number: Int, picture: Picture?, error: (any Error)?) {
    let failures = state.withLock { state in
      state.inFlight -= 1
      guard let picture else {
        state.failuresInARow += 1
        return state.failuresInARow
      }
      state.failuresInARow = 0
      if number > state.latestNumber {
        state.latest = picture
        state.latestNumber = number
      }
      return 0
    }
    if failures == Self.maxFailuresInARow {
      streamLog.error("window capture stopped: \(String(describing: error))")
    }
  }

  /// Draw the newest picture, on black, into a `width` × `height` buffer.
  func draw(into target: CVPixelBuffer) -> Bool {
    guard let picture = state.withLock({ $0.latest }),
          picture.window.width >= 1, picture.window.height >= 1 else { return false }
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    let source = picture.window
    let place = Self.placement(of: source.size, width: width, height: height)
    // Core Image measures from the bottom left.
    let sourceBottom = CGFloat(CVPixelBufferGetHeight(picture.buffer)) - source.maxY
    let placeBottom = CGFloat(height) - place.maxY
    let image = CIImage(cvPixelBuffer: picture.buffer, options: [.colorSpace: NSNull()])
      .cropped(to: CGRect(x: source.minX, y: sourceBottom, width: source.width, height: source.height))
      .transformed(by: CGAffineTransform(translationX: -source.minX, y: -sourceBottom))
      .transformed(by: CGAffineTransform(scaleX: place.width / source.width,
                                         y: place.height / source.height))
      .transformed(by: CGAffineTransform(translationX: place.minX, y: placeBottom))
      .composited(over: CIImage(color: .black).cropped(to: bounds))
    context.render(image, to: target, bounds: bounds, colorSpace: nil)
    return true
  }
}
