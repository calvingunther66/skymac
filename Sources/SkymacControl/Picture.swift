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
        // One that is never shown has its windows off the screen. Some of them have a picture all the same.
        let unseen = isNeverShown(pid)
        let none = unseen ? PictureError.neverOnScreen : .noWindow
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: !unseen)
        guard let window = await Self.window(spot, of: pid, unseen: unseen, in: content.windows.filter { $0.owningApplication?.processID == pid }) else { throw none }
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
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: settings)
        } catch where unseen { throw none }
        try goOn()
        if unseen, Self.isBlank(image) { throw none }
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

    /// All of one colour, as far as a small copy shows: nothing was drawn.
    nonisolated static func isBlank(_ image: CGImage) -> Bool {
        var pixels = [UInt32](repeating: 0, count: 64 * 64)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return true }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            let all = bytes.bindMemory(to: UInt32.self)
            return all.allSatisfy { $0 == all[0] }
        }
    }

    /// Nil if it is not clear which one it is. The words of another window would be worse than none.
    private static func window(_ spot: Spot, of pid: pid_t, unseen: Bool, in windows: [SCWindow]) async -> SCWindow? {
        switch spot {
        // Off the screen there are also closed windows and helpers, so it has to be the one that accessibility has as main.
        case .largestWindow where unseen:
            guard let frame = await away({ mainFrame(of: pid) }) else { return nil }
            return only(frame, in: windows.map(\.frame)).map { windows[$0] }
        case .largestWindow:
            return windows.filter { $0.windowLayer == 0 && $0.frame.width > 60 }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        case .window(let node), .control(let node, _):
            guard let frame = await away({ windowFrame(of: node) }) else { return nil }
            return only(frame, in: windows.map(\.frame)).map { windows[$0] }
        case .place(let point):
            let number = window(of: pid, at: point)?.number
            return windows.first { Int($0.windowID) == number }
        }
    }

    /// Which of them is there, if only one is.
    nonisolated static func only(_ frame: CGRect, in frames: [CGRect]) -> Int? {
        let same = frames.indices.filter { isSame(frames[$0], frame) }
        return same.count == 1 ? same[0] : nil
    }

    /// The app's main window, or its only one.
    private nonisolated static func mainFrame(of pid: pid_t) -> CGRect? {
        let app = AXNode.application(pid: pid)
        if let main = app.attr(kAXMainWindowAttribute), CFGetTypeID(main) == AXUIElementGetTypeID() { return AXNode(main as! AXUIElement).frame }
        return app.windows.count == 1 ? app.windows[0].frame : nil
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
    case needsPermission, noWindow, mayShowPassword, neverOnScreen

    public var errorDescription: String? {
        switch self {
        case .needsPermission: "skymac needs Screen Recording permission for pictures. Use the list of controls."
        case .noWindow: "That app has no window on this desktop."
        case .neverOnScreen: "There is no picture, since this window has never been on a screen. Use the list of controls."
        case .mayShowPassword: "No picture: a password field may be showing. Use the list of controls."
        }
    }
}
