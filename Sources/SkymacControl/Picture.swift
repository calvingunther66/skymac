import AppKit
import FreefallClient
import ScreenCaptureKit
import SkymacCore

/// A picture of one app's window, with password fields blacked out.
public struct WindowPicture: Sendable {
    public let jpeg: Data
    /// Where the window was, in global points.
    public let frame: CGRect
}

extension Hands {
    /// Refuses when skymac cannot rule out that a password would be in it.
    public func picture(of app: NSRunningApplication) async throws -> WindowPicture {
        guard AXPermission.trusted else { throw HandsError.needsAccessibility }
        if let why = Gate.offLimits(Self.context(app)) { throw HandsError.offLimits(why) }
        guard CGPreflightScreenCaptureAccess() else { throw PictureError.needsPermission }
        let pid = app.processIdentifier
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard
            let window = content.windows.filter({ $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 60 })
                .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
        else { throw PictureError.noWindow }

        // The first check of an app starts a scan of it. Only a later one knows its result.
        var secret: [CGRect]?
        for attempt in 0..<5 {
            if case .mask(let frames) = SecureFieldMask.shared.verdict(.app(pid)), attempt > 0 {
                secret = frames
                break
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        guard var secret else { throw PictureError.mayShowPassword }
        guard let fields = await secureFrames(of: app) else { throw PictureError.mayShowPassword }
        secret += fields

        let settings = SCStreamConfiguration()
        let scale = min(1280 / max(window.frame.width, window.frame.height), 2)
        settings.width = Int(window.frame.width * scale)
        settings.height = Int(window.frame.height * scale)
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: settings)
        let size = CGSize(width: image.width, height: image.height)
        guard
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw PictureError.noWindow }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.setFillColor(.black)
        for field in secret {
            let hidden = field.insetBy(dx: -4, dy: -4).offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
            context.fill(
                CGRect(
                    x: hidden.minX * scale, y: size.height - hidden.maxY * scale, width: hidden.width * scale,
                    height: hidden.height * scale))
        }
        guard let masked = context.makeImage(),
            let jpeg = NSBitmapImageRep(cgImage: masked).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
        else { throw PictureError.noWindow }
        return WindowPicture(jpeg: jpeg, frame: window.frame)
    }
}

public enum PictureError: LocalizedError {
    case needsPermission, noWindow, mayShowPassword

    public var errorDescription: String? {
        switch self {
        case .needsPermission: "skymac needs Screen Recording permission for pictures. Use the list of controls."
        case .noWindow: "That app has no window on this desktop."
        case .mayShowPassword: "No picture: a password field may be showing. Use the list of controls."
        }
    }
}
