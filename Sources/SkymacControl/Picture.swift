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

/// A window, or a part of it, as an image in memory. Password fields are black.
struct MaskedPicture: @unchecked Sendable {
    let image: CGImage
    /// What it shows, in global points.
    let area: CGRect
}

/// Which window of an app a picture is for.
enum Spot: @unchecked Sendable {
    case largestWindow
    /// All of the window that this control is in.
    case window(of: AXNode)
    /// Only this control, which is there.
    case control(AXNode, CGRect)
    /// A little around a place, in the window that a click there goes to.
    case place(CGPoint)
}

extension Hands {
    /// Refuses when skymac cannot rule out that a password would be in it. What is drawn on the controls of the last look is read in it too.
    public func picture(of app: NSRunningApplication, for request: String?) async throws -> WindowPicture {
        try mayPhotograph(app, request)
        // Vision first gets ready with an image of its own, so that this picture is not held for that.
        _ = await within(Self.readingSeconds, for: request) { [words] in await words.warm() }
        let picture = try await photograph(app, .largestWindow, request)
        guard let jpeg = NSBitmapImageRep(cgImage: picture.image).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
        else { throw PictureError.noWindow }
        if words.isWarm { _ = await within(Self.readingSeconds, for: request) { [self] in await readControls(of: app, for: request) { picture } } }
        try check(request)
        return WindowPicture(jpeg: jpeg, frame: picture.area)
    }

    /// Throws if there can be no picture. It takes no time, so it comes before Vision is loaded.
    func allowPicture(of app: NSRunningApplication, for request: String?) throws {
        try check(request)
        guard AXPermission.trusted else { throw HandsError.needsAccessibility }
        if let why = offLimits(app, for: request) { throw HandsError.offLimits(why) }
        // A picture would show what it holds.
        if Gate.holdsSecrets(app.bundleIdentifier ?? "") { throw HandsError.offLimits("there are no pictures of a password manager") }
        guard CGPreflightScreenCaptureAccess() else { throw PictureError.needsPermission }
    }

    /// The only way to a picture. Every wait can be the end of the request, so it is asked again after each.
    func masked(_ app: NSRunningApplication, _ spot: Spot, for request: String?) async throws -> MaskedPicture {
        /// Whoever wanted it can also have given up.
        func goOn() throws {
            try check(request)
            try Task.checkCancellation()
        }
        try goOn()
        try allowPicture(of: app, for: request)
        let pid = app.processIdentifier
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = await Self.window(spot, of: pid, in: content.windows.filter { $0.owningApplication?.processID == pid }) else { throw PictureError.noWindow }
        try goOn()

        // The first check of an app starts a scan of it. Only a later one knows its result.
        var secret: [CGRect]?
        for attempt in 0..<5 {
            if case .mask(let frames) = SecureFieldMask.shared.verdict(.app(pid)), attempt > 0 {
                secret = frames
                break
            }
            try await Task.sleep(for: .milliseconds(350))
            try goOn()
        }
        guard var secret else { throw PictureError.mayShowPassword }
        guard let fields = await secureFrames(of: app) else { throw PictureError.mayShowPassword }
        secret += fields
        try goOn()

        var area = window.frame
        var longest = 1280.0
        switch spot {
        case .largestWindow: break
        case .window: longest = 2560
        // The edge helps to recognise what is close to it.
        case .control(_, let frame): (area, longest) = (area.intersection(frame.insetBy(dx: -8, dy: -8)), 3840)
        case .place(let point): (area, longest) = (area.intersection(CGRect(x: point.x - 80, y: point.y - 24, width: 160, height: 48)), 3840)
        }
        let settings = SCStreamConfiguration()
        let scale = min(longest / max(window.frame.width, window.frame.height), 2)
        settings.width = Int(window.frame.width * scale)
        settings.height = Int(window.frame.height * scale)
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: settings)
        try goOn()
        let size = area == window.frame ? CGSize(width: image.width, height: image.height) : CGSize(width: (area.width * scale).rounded(), height: (area.height * scale).rounded())
        guard size.width >= 1, size.height >= 1,
            let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw PictureError.noWindow }
        // The context counts from the bottom, and the window may reach past the area.
        let left = (window.frame.minX - area.minX) * scale
        let bottom = size.height - (window.frame.minY - area.minY) * scale - Double(image.height)
        context.draw(image, in: CGRect(x: left, y: bottom, width: Double(image.width), height: Double(image.height)))
        context.setFillColor(.black)
        for field in secret {
            let hidden = field.insetBy(dx: -4, dy: -4).offsetBy(dx: -area.minX, dy: -area.minY)
            context.fill(
                CGRect(
                    x: hidden.minX * scale, y: size.height - hidden.maxY * scale, width: hidden.width * scale,
                    height: hidden.height * scale))
        }
        guard let masked = context.makeImage() else { throw PictureError.noWindow }
        return MaskedPicture(image: masked, area: area)
    }

    /// Nil if it is not clear which one it is. The words of another window would be worse than none.
    private static func window(_ spot: Spot, of pid: pid_t, in windows: [SCWindow]) async -> SCWindow? {
        switch spot {
        case .largestWindow:
            return windows.filter { $0.windowLayer == 0 && $0.frame.width > 60 }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        case .window(let node), .control(let node, _):
            guard let frame = await away({ windowFrame(of: node) }) else { return nil }
            let same = windows.filter { isSame($0.frame, frame) }
            return same.count == 1 ? same[0] : nil
        case .place(let point):
            let number = window(of: pid, at: point)?.number
            return windows.first { Int($0.windowID) == number }
        }
    }

    /// A sheet or an open menu is a window of its own.
    nonisolated static func windowFrame(of node: AXNode) -> CGRect? {
        for name in ["AXTopLevelUIElement", kAXWindowAttribute] {
            if let window = node.attr(name), CFGetTypeID(window) == AXUIElementGetTypeID() { return AXNode(window as! AXUIElement).frame }
        }
        return nil
    }

    nonisolated static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].allSatisfy { abs($0) <= 1 }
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
