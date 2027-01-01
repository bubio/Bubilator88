import AppKit
import AVFoundation
import Testing
@testable import Bubilator88

@MainActor
struct WindowStreamTests {

  @Test("Video size is even and at most 1920 on the long side")
  func videoSize() {
    #expect(WindowStream.videoSize(for: CGSize(width: 640, height: 457)) == (640, 458))
    #expect(WindowStream.videoSize(for: CGSize(width: 1280, height: 914)) == (1280, 914))
    #expect(WindowStream.videoSize(for: CGSize(width: 2560, height: 1828)) == (1920, 1372))
  }

  @Test("A window keeps its shape, centered in the video")
  func placement() {
    // The extra line of an odd height must not resample the picture.
    #expect(WindowStream.placement(of: CGSize(width: 640, height: 457), width: 640, height: 458)
      == CGRect(x: 0, y: 0, width: 640, height: 457))
    #expect(WindowStream.placement(of: CGSize(width: 640, height: 274), width: 640, height: 458)
      == CGRect(x: 0, y: 92, width: 640, height: 274))
    #expect(WindowStream.placement(of: CGSize(width: 320, height: 229), width: 640, height: 458)
      == CGRect(x: 0, y: 0, width: 640, height: 458))
  }

  @Test("Finds the window in a picture that also holds its child windows")
  func position() {
    func position(_ window: CGRect, in area: CGRect) -> CGRect {
      WindowCapture.position(of: window, in: area, pixelsPerPoint: 1, width: 640, height: 458)
    }
    // Shrunk when larger than the picture, not enlarged when smaller.
    let wide = CGRect(x: 50, y: 50, width: 1280, height: 458)
    #expect(position(wide, in: wide) == CGRect(x: 0, y: 0, width: 640, height: 229))
    let small = CGRect(x: 50, y: 50, width: 320, height: 229)
    #expect(position(small, in: small) == CGRect(x: 0, y: 0, width: 320, height: 229))
    // In full screen the title bar is above the window.
    let screen = CGRect(x: 0, y: 0, width: 1280, height: 720)
    #expect(position(screen, in: screen.union(CGRect(x: 0, y: 720, width: 1280, height: 32)))
      == CGRect(x: 0, y: 16, width: 640, height: 360))
  }

  @Test("Child windows outside the window do not shrink it in the capture")
  func captureSize() {
    func size(_ window: CGSize, _ area: CGSize, _ scale: CGFloat) -> (width: Int, height: Int) {
      WindowStream.captureSize(window: window, area: area, pixelsPerPoint: scale,
                               width: 1920, height: 1080)
    }
    let screen = CGSize(width: 1920, height: 1080)
    #expect(size(screen, CGSize(width: 1920, height: 1112), 1) == (1920, 1112))
    #expect(size(screen, CGSize(width: 1920, height: 1112), 2) == (1920, 1112))
    #expect(size(CGSize(width: 640, height: 360), CGSize(width: 640, height: 360), 1) == (640, 360))
  }

  @Test("H.264 bit rate grows with the picture, within limits")
  func bitRate() {
    #expect(VideoRecorder.bitRate(width: 640, height: 400) == 6_000_000)
    #expect(VideoRecorder.bitRate(width: 1280, height: 800) == 24_000_000)
    #expect(VideoRecorder.bitRate(width: 1920, height: 1372) == 40_000_000)
  }

  @Test("Records a window, and keeps the video size when the window changes shape",
        arguments: VideoRecorder.RecordingFormat.allCases)
  func recordsWindow(format: VideoRecorder.RecordingFormat) async throws {
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    window.orderFrontRegardless()
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))

    let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let stream = try #require(await WindowStream.start(window: window))
    let recorder = VideoRecorder()
    try recorder.start(baseDirectory: directory, format: format, baseName: "window",
                       windowStream: stream)
    let screen = [UInt8](repeating: 0, count: 640 * 400 * 4)
    func record(frames: Int) async throws {
      for _ in 0..<frames {
        recorder.appendFrame(screen, width: 640, height: 400, duration: 1.0 / 60)
        try await Task.sleep(for: .milliseconds(16))
      }
    }
    try await record(frames: 30)
    // Twice as wide: the window then fills only the middle of the video.
    window.setContentSize(NSSize(width: 800, height: 300))
    try await Task.sleep(for: .milliseconds(500))
    try await record(frames: 30)
    await withCheckedContinuation { done in recorder.stop { _ in done.resume() } }

    let asset = AVURLAsset(url: try #require(recorder.lastOutputURL))
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let size = try await track.load(.naturalSize)
    #expect(size == CGSize(width: stream.width, height: stream.height))
    #expect(abs(try await track.load(.timeRange).duration.seconds - 1) < 0.1)

    let generator = AVAssetImageGenerator(asset: asset)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let before = try await generator.image(at: CMTime(value: 10, timescale: 60)).image
    let after = try await generator.image(at: CMTime(value: 50, timescale: 60)).image
    let bottom = Int(size.height) - 10
    #expect(isRed(before, x: 200, y: 200))
    #expect(isRed(before, x: 200, y: bottom))
    #expect(isRed(after, x: 200, y: Int(size.height) / 2 + 20))
    #expect(!isRed(after, x: 200, y: bottom))
  }

  @Test("A minimized window is still captured as it changes")
  func capturesMinimizedWindow() async throws {
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
                          styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    window.orderFrontRegardless()
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))
    let stream = try #require(await WindowStream.start(window: window))
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, stream.width, stream.height, kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    let target = try #require(buffer)
    func center() -> [UInt8] {
      #expect(stream.draw(into: target))
      CVPixelBufferLockBaseAddress(target, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(target, .readOnly) }
      let pixel = CVPixelBufferGetBaseAddress(target)!
        + stream.height / 2 * CVPixelBufferGetBytesPerRow(target) + stream.width / 2 * 4
      return (0..<3).map { pixel.load(fromByteOffset: 2 - $0, as: UInt8.self) }
    }
    #expect(center() == [255, 0, 0])

    window.miniaturize(nil)
    for _ in 0..<50 where !window.isMiniaturized { try await Task.sleep(for: .milliseconds(50)) }
    try #require(window.isMiniaturized)
    window.backgroundColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    window.display()
    for _ in 0..<50 where center() != [0, 0, 255] {
      await withCheckedContinuation { done in stream.requestPicture { done.resume() } }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(center() == [0, 0, 255])
  }

  @Test("Sound that comes faster than the encoder takes it is all kept")
  func keepsAllSound() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let recorder = VideoRecorder()
    try recorder.start(baseDirectory: directory, format: .proRes4444, baseName: "sound")
    // Without any picture, the writer takes some 11 seconds and refuses the rest
    // until the recording stops.
    for _ in 0..<60 { recorder.appendStereo([Float](repeating: 0.1, count: 44100 * 2)) }
    let succeeded = await withCheckedContinuation { done in recorder.stop { done.resume(returning: $0) } }
    #expect(succeeded)
    let asset = AVURLAsset(url: try #require(recorder.lastOutputURL))
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    #expect(abs(try await track.load(.timeRange).duration.seconds - 60) < 0.05)
  }

  @Test("Says so when the file can no longer be written, and keeps what was",
        arguments: VideoRecorder.RecordingFormat.allCases)
  func reportsWriterFailure(format: VideoRecorder.RecordingFormat) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let recorder = VideoRecorder()
    var failures = 0
    try recorder.start(baseDirectory: directory, format: format, baseName: "failure",
                       onFailure: { failures += 1 })
    let screen = [UInt8](repeating: 0, count: 640 * 400 * 4)
    for _ in 0..<20 {
      recorder.appendFrame(screen, width: 640, height: 400, duration: 0.5)
      recorder.appendStereo([Float](repeating: 0.1, count: 22050 * 2))
      try await Task.sleep(for: .milliseconds(50))
    }
    // Time running backwards fails the writer, as a full disk does. Frames keep
    // coming, as they do from the machine: the writer fails some time later.
    for frame in 0..<100 where failures == 0 {
      recorder.appendFrame(screen, width: 640, height: 400, duration: frame % 2 == 0 ? 1 : -0.9)
      // Without sound to go with them the writer may take no more frames.
      recorder.appendStereo([Float](repeating: 0.1, count: 22050 * 2))
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(failures == 1)
    let succeeded = await withCheckedContinuation { done in recorder.stop { done.resume(returning: $0) } }
    #expect(!succeeded)
    let asset = AVURLAsset(url: try #require(recorder.lastOutputURL))
    #expect(try await asset.load(.isPlayable))
    #expect(try await asset.load(.duration).seconds >= 4)
  }

  @Test("A video lasts as long as the machine ran, at its own frame rate")
  func followsMachineFrameRate() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let recorder = VideoRecorder()
    try recorder.start(baseDirectory: directory, format: .h264Mp4, baseName: "screen")
    let screen = [UInt8](repeating: 0, count: 640 * 400 * 4)
    for _ in 0..<111 {
      recorder.appendFrame(screen, width: 640, height: 400, duration: 1 / 55.42)
      try await Task.sleep(for: .milliseconds(5))
    }
    await withCheckedContinuation { done in recorder.stop { _ in done.resume() } }
    let asset = AVURLAsset(url: try #require(recorder.lastOutputURL))
    #expect(abs(try await asset.load(.duration).seconds - 111 / 55.42) < 0.03)
  }

  private func isRed(_ image: CGImage, x: Int, y: Int) -> Bool {
    guard let color = NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?
      .usingColorSpace(.sRGB) else { return false }
    return color.redComponent > 0.8 && color.greenComponent < 0.25 && color.blueComponent < 0.25
  }
}
