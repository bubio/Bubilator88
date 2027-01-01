import AppKit
import Logging
import ScreenCaptureKit
import VideoToolbox

private let captureLog = Logger(label: "App.WindowCapture")

/// Pictures of the app's own windows, title bar included.
enum WindowCapture {

  /// What to capture for one of this app's windows, or nil if it is not on
  /// screen.
  ///
  /// `SCShareableContent.currentProcess` offers only this app's windows and
  /// needs no Screen Recording permission; the other ways to list windows do.
  static func filter(for window: NSWindow) async throws -> SCContentFilter? {
    let content = try await SCShareableContent.currentProcess
    let id = CGWindowID(window.windowNumber)
    guard let target = content.windows.first(where: { $0.windowID == id }) else {
      captureLog.error("window \(id) is not on screen")
      return nil
    }
    return SCContentFilter(desktopIndependentWindow: target)
  }

  /// The area a capture of `window` covers, in screen coordinates: its sheets and
  /// child windows are in the picture too. In full screen one of them is the
  /// title bar, hidden above the top of the screen.
  static func capturedArea(of window: NSWindow) -> CGRect {
    ((window.childWindows ?? []) + window.sheets).filter(\.isVisible)
      .reduce(window.frame) { $0.union($1.frame) }
  }

  /// Where ScreenCaptureKit puts the window in a picture of `area` that is at
  /// most `width` × `height`: the area goes to the top left, shrunk if it does
  /// not fit but never enlarged. In pixels from the top left.
  nonisolated static func position(of window: CGRect, in area: CGRect, pixelsPerPoint: CGFloat,
                                   width: Int, height: Int) -> CGRect {
    let scale = min(pixelsPerPoint, CGFloat(width) / area.width, CGFloat(height) / area.height)
    return CGRect(x: (window.minX - area.minX) * scale, y: (area.maxY - window.maxY) * scale,
                  width: window.width * scale, height: window.height * scale).integral
      .intersection(CGRect(x: 0, y: 0, width: width, height: height))
  }

  /// The window as it is on screen, at its own resolution and without its
  /// shadow. The area outside the rounded corners is transparent.
  ///
  /// Uses `captureSampleBuffer` because `captureImage` fails for a window that
  /// is minimized or hidden with its app.
  static func image(of window: NSWindow) async -> CGImage? {
    do {
      guard let filter = try await filter(for: window) else { return nil }
      let scale = CGFloat(filter.pointPixelScale)
      let configuration = SCStreamConfiguration()
      let frame = window.frame
      let area = capturedArea(of: window)
      configuration.width = Int((area.width * scale).rounded())
      configuration.height = Int((area.height * scale).rounded())
      configuration.showsCursor = false
      configuration.ignoreShadowsSingleWindow = true
      configuration.pixelFormat = kCVPixelFormatType_32BGRA
      configuration.colorSpaceName = CGColorSpace.sRGB
      let sample = try await SCScreenshotManager.captureSampleBuffer(
        contentFilter: filter, configuration: configuration
      )
      guard let buffer = sample.imageBuffer else { return nil }
      var picture: CGImage?
      VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &picture)
      guard let image = picture else { return nil }
      return image.cropping(to: position(of: frame, in: area, pixelsPerPoint: scale,
                                         width: image.width, height: image.height))
    } catch {
      captureLog.error("window capture failed: \(error)")
      return nil
    }
  }

  /// JPEG has no transparency and would turn the corners black, so give it a
  /// white background. Other formats take the picture as it is.
  static func prepare(_ image: CGImage, format: String) -> CGImage? {
    guard format == "jpeg" else { return image }
    guard let context = CGContext(
      data: nil, width: image.width, height: image.height,
      bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(bounds)
    context.draw(image, in: bounds)
    return context.makeImage()
  }
}
