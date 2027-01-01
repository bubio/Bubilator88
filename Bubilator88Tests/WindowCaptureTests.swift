import AppKit
import Testing
@testable import Bubilator88

@MainActor
struct WindowCaptureTests {

  /// Red, green, blue and alpha at a point measured from the top left.
  private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(
      data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1,
                                   width: image.width, height: image.height))
    return bytes
  }

  @Test("A picture of a window holds the title bar and the contents")
  func capturesWholeWindow() async throws {
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    window.titlebarAppearsTransparent = false
    window.orderFrontRegardless()
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))

    let image = try #require(await WindowCapture.image(of: window))
    let scale = Double(image.width) / window.frame.width
    #expect(scale >= 1)
    #expect(abs(Double(image.height) - window.frame.height * scale) <= 1)
    let center = try pixel(image, x: image.width / 2, y: image.height * 2 / 3)
    #expect(center == [255, 0, 0, 255])
    #expect(try pixel(image, x: 0, y: 0)[3] == 0)
  }

  @Test("JPEG gets white where the window is transparent")
  func jpegCornersAreWhite() throws {
    let context = try #require(CGContext(
      data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let clear = try #require(context.makeImage())

    let jpeg = try #require(WindowCapture.prepare(clear, format: "jpeg"))
    #expect(try pixel(jpeg, x: 0, y: 0) == [255, 255, 255, 255])
    let png = try #require(WindowCapture.prepare(clear, format: "png"))
    #expect(try pixel(png, x: 0, y: 0)[3] == 0)
  }

  @Test("A minimized window can be captured too")
  func capturesMinimizedWindow() async throws {
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
                          styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    window.orderFrontRegardless()
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))
    window.miniaturize(nil)
    for _ in 0..<50 where !window.isMiniaturized { try await Task.sleep(for: .milliseconds(50)) }
    try #require(window.isMiniaturized)

    let image = try #require(await WindowCapture.image(of: window))
    let scale = window.backingScaleFactor
    #expect(image.width == Int(window.frame.width * scale))
    #expect(image.height == Int(window.frame.height * scale))
    #expect(try pixel(image, x: image.width / 2, y: image.height / 2) == [255, 0, 0, 255])
  }
}
