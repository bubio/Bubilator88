import AppKit
import Logging
import ScreenCaptureKit

private let captureLog = Logger(label: "App.WindowCapture")

/// Pictures of the app's own windows, title bar included.
enum WindowCapture {

  /// The window as it is on screen, at its own resolution and without its
  /// shadow. The area outside the rounded corners is transparent.
  ///
  /// `SCShareableContent.currentProcess` offers only this app's windows and
  /// needs no Screen Recording permission; the other ways to list windows do.
  static func image(of window: NSWindow) async -> CGImage? {
    do {
      let content = try await SCShareableContent.currentProcess
      let id = CGWindowID(window.windowNumber)
      guard let target = content.windows.first(where: { $0.windowID == id }) else {
        captureLog.error("window \(id) is not on screen")
        return nil
      }
      let filter = SCContentFilter(desktopIndependentWindow: target)
      let scale = CGFloat(filter.pointPixelScale)
      let configuration = SCStreamConfiguration()
      configuration.width = Int((filter.contentRect.width * scale).rounded())
      configuration.height = Int((filter.contentRect.height * scale).rounded())
      configuration.showsCursor = false
      configuration.ignoreShadowsSingleWindow = true
      configuration.colorSpaceName = CGColorSpace.sRGB
      return try await SCScreenshotManager.captureImage(
        contentFilter: filter, configuration: configuration
      )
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
