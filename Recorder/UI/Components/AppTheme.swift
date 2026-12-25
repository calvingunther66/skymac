import SwiftUI
import AppKit
import CryptoKit
import RecorderShared

/// skymac design system
/// Provides consistent colors, typography, spacing, elevation and components across the recorder's windows.
public struct AppTheme {
    private init() {}
}

// MARK: - Video URL Symlink Resolver

/// Resolves extensionless video paths to stable, collision-safe `.mp4` symlink URLs.
/// Symlink file names are derived from the full normalized destination path to avoid
/// basename collisions across different sources.
enum MP4SymlinkResolver {
    static func resolveURL(for videoPath: String) -> URL? {
        if videoPath.hasSuffix(".mp4") {
            return URL(fileURLWithPath: videoPath)
        }

        let destinationPath = URL(fileURLWithPath: videoPath).standardizedFileURL.path
        let symlinkURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("skymac_video_\(pathDigest(destinationPath)).mp4")

        do {
            try ensureSymlink(at: symlinkURL, destinationPath: destinationPath)
            return symlinkURL
        } catch {
            return nil
        }
    }

    private static func ensureSymlink(at symlinkURL: URL, destinationPath: String) throws {
        let fileManager = FileManager.default
        var lastError: Error?

        // Retry a small number of times to tolerate concurrent resolvers racing to create/remove the same symlink.
        for _ in 0..<3 {
            do {
                try fileManager.createSymbolicLink(
                    atPath: symlinkURL.path,
                    withDestinationPath: destinationPath
                )
                return
            } catch {
                lastError = error

                if let existingDestination = try? fileManager.destinationOfSymbolicLink(atPath: symlinkURL.path),
                   normalizedSymlinkDestination(existingDestination, symlinkURL: symlinkURL) == destinationPath {
                    return
                }

                guard fileManager.fileExists(atPath: symlinkURL.path) else {
                    continue
                }

                do {
                    try fileManager.removeItem(at: symlinkURL)
                } catch {
                    lastError = error
                    if !fileManager.fileExists(atPath: symlinkURL.path) {
                        continue
                    }
                    break
                }
            }
        }

        if let lastError {
            throw lastError
        }
    }

    private static func normalizedSymlinkDestination(_ destination: String, symlinkURL: URL) -> String {
        if destination.hasPrefix("/") {
            return URL(fileURLWithPath: destination).standardizedFileURL.path
        }

        return URL(
            fileURLWithPath: destination,
            relativeTo: symlinkURL.deletingLastPathComponent()
        ).standardizedFileURL.path
    }

    private static func pathDigest(_ path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - App Icon Color Extraction

/// Storable color data for persistence
private struct StoredColor: Codable {
    let hue: Double
    let saturation: Double
    let brightness: Double

    var color: Color {
        Color(hue: hue, saturation: saturation, brightness: brightness)
    }

    init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
    }
}

/// Extracts and caches dominant colors from app icons (with disk persistence)
public class AppIconColorCache {
    public static let shared = AppIconColorCache()

    private var cache: [String: Color] = [:]
    private let lock = NSLock()
    private let cacheFileURL: URL
    private var diskCache: [String: StoredColor] = [:]
    private var isDirty = false
    private var pendingExtractions: Set<String> = []

    private init() {
        // Store in AppPaths.storageRoot (respects custom location)
        let recorderDir = URL(fileURLWithPath: AppPaths.expandedStorageRoot)

        // Create directory if needed
        try? FileManager.default.createDirectory(at: recorderDir, withIntermediateDirectories: true)

        cacheFileURL = recorderDir.appendingPathComponent("app_icon_colors.json")

        // Load existing cache from disk
        loadFromDisk()
    }

    /// Get the dominant color for an app's icon, with caching
    public func color(for bundleID: String) -> Color {
        lock.lock()
        if let cached = cache[bundleID] {
            lock.unlock()
            return cached
        }

        // Return from disk cache if available
        if let stored = diskCache[bundleID] {
            let color = stored.color
            cache[bundleID] = color
            lock.unlock()
            return color
        }

        // Cache miss: return deterministic fallback immediately and extract asynchronously.
        if !pendingExtractions.contains(bundleID) {
            pendingExtractions.insert(bundleID)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.extractAndCacheColor(for: bundleID)
            }
        }
        lock.unlock()
        return fallbackColor(for: bundleID)
    }

    private func extractAndCacheColor(for bundleID: String) {
        let color = extractDominantColor(for: bundleID)

        lock.lock()
        cache[bundleID] = color
        pendingExtractions.remove(bundleID)
        lock.unlock()

        // Persist asynchronously to keep extraction path non-blocking.
        saveToDiskAsync(bundleID: bundleID, color: color)
    }

    /// Extract the dominant color from an app's icon
    private func extractDominantColor(for bundleID: String) -> Color {
        // Get the app icon
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return fallbackColor(for: bundleID)
        }

        let icon = NSWorkspace.shared.icon(forFile: appURL.path)

        // Get a bitmap representation
        guard let tiffData = icon.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData) else {
            return fallbackColor(for: bundleID)
        }

        // Sample the icon at a smaller size for performance
        let sampleSize = 32
        var colorCounts: [String: (count: Int, r: CGFloat, g: CGFloat, b: CGFloat)] = [:]

        for x in 0..<min(sampleSize, bitmap.pixelsWide) {
            for y in 0..<min(sampleSize, bitmap.pixelsHigh) {
                // Scale coordinates to bitmap size
                let scaledX = x * bitmap.pixelsWide / sampleSize
                let scaledY = y * bitmap.pixelsHigh / sampleSize

                guard let pixelColor = bitmap.colorAt(x: scaledX, y: scaledY) else { continue }

                // Convert to RGB
                guard let rgbColor = pixelColor.usingColorSpace(.sRGB) else { continue }

                let r = rgbColor.redComponent
                let g = rgbColor.greenComponent
                let b = rgbColor.blueComponent
                let a = rgbColor.alphaComponent

                // Skip transparent pixels
                guard a > 0.5 else { continue }

                // Skip very dark pixels (likely background/shadow)
                let brightness = (r + g + b) / 3
                guard brightness > 0.1 else { continue }

                // Skip very light/white pixels
                guard brightness < 0.95 else { continue }

                // Skip grayish pixels (low saturation)
                let maxC = max(r, g, b)
                let minC = min(r, g, b)
                let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
                guard saturation > 0.2 else { continue }

                // Quantize colors to reduce noise (group similar colors)
                let qr = Int(r * 8) // 8 levels per channel
                let qg = Int(g * 8)
                let qb = Int(b * 8)
                let key = "\(qr),\(qg),\(qb)"

                if let existing = colorCounts[key] {
                    colorCounts[key] = (existing.count + 1, existing.r + r, existing.g + g, existing.b + b)
                } else {
                    colorCounts[key] = (1, r, g, b)
                }
            }
        }

        // Find the most common color
        guard let mostCommon = colorCounts.max(by: { $0.value.count < $1.value.count }) else {
            return fallbackColor(for: bundleID)
        }

        // Average the colors in this bucket
        let count = CGFloat(mostCommon.value.count)
        let avgR = mostCommon.value.r / count
        let avgG = mostCommon.value.g / count
        let avgB = mostCommon.value.b / count

        // Boost saturation slightly for better visibility on dark backgrounds
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        NSColor(red: avgR, green: avgG, blue: avgB, alpha: 1.0)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)

        // Ensure minimum saturation and brightness for visibility
        saturation = max(saturation, 0.5)
        brightness = max(brightness, 0.6)

        return Color(hue: Double(hue), saturation: Double(saturation), brightness: Double(brightness))
    }

    /// Fallback color when icon extraction fails (hash-based)
    private func fallbackColor(for bundleID: String) -> Color {
        let hash = bundleID.hashValue
        let hue = Double(abs(hash) % 360) / 360.0
        return Color(hue: hue, saturation: 0.7, brightness: 0.75)
    }

    // MARK: - Disk Persistence

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: cacheFileURL.path) else { return }

        do {
            let data = try Data(contentsOf: cacheFileURL)
            diskCache = try JSONDecoder().decode([String: StoredColor].self, from: data)
        } catch {
            // Silently fail - will re-extract colors as needed
        }
    }

    private func saveToDiskAsync(bundleID: String, color: Color) {
        // Convert Color to StoredColor by extracting HSB components
        let nsColor = NSColor(color)
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        nsColor.usingColorSpace(.sRGB)?.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)

        let stored = StoredColor(hue: Double(hue), saturation: Double(saturation), brightness: Double(brightness))

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }

            self.lock.lock()
            self.diskCache[bundleID] = stored
            self.isDirty = true
            self.lock.unlock()

            self.flushToDiskIfNeeded()
        }
    }

    private func flushToDiskIfNeeded() {
        lock.lock()
        guard isDirty else {
            lock.unlock()
            return
        }
        let cacheToSave = diskCache
        isDirty = false
        lock.unlock()

        do {
            let data = try JSONEncoder().encode(cacheToSave)
            try data.write(to: cacheFileURL, options: .atomic)
        } catch {
            // Silently fail - cache will be rebuilt next time
        }
    }
}

// MARK: - Tag Color Storage

/// Persists per-tag colors selected by users in Settings.
/// Colors are keyed by tag ID and fall back to a deterministic color when unset.
public enum TagColorStore {
    private static let defaults: UserDefaults = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard
    private static let storageKey = "tagColorsByID"
    private static let lock = NSLock()
    private static var cachedHexByTagID: [Int64: String] = [:]
    private static var didLoadCache = false

    public static func color(for tag: Tag) -> Color {
        color(forTagID: tag.id, tagName: tag.name)
    }

    public static func color(forTagID tagID: TagID, tagName: String? = nil) -> Color {
        lock.lock()
        loadCacheIfNeededLocked()
        let storedHex = cachedHexByTagID[tagID.value]
        lock.unlock()

        if let storedHex, let storedColor = colorFromHex(storedHex) {
            return storedColor
        }

        return fallbackColor(forTagID: tagID, tagName: tagName)
    }

    public static func setColor(_ color: Color, for tagID: TagID) {
        let hex = hexString(from: color)
        var didChange = false

        lock.lock()
        loadCacheIfNeededLocked()

        if cachedHexByTagID[tagID.value] != hex {
            cachedHexByTagID[tagID.value] = hex
            persistLocked()
            didChange = true
        }

        lock.unlock()

        if didChange {
            NotificationCenter.default.post(name: .tagColorsDidChange, object: tagID)
        }
    }

    public static func removeColor(for tagID: TagID) {
        var didChange = false

        lock.lock()
        loadCacheIfNeededLocked()

        if cachedHexByTagID.removeValue(forKey: tagID.value) != nil {
            persistLocked()
            didChange = true
        }

        lock.unlock()

        if didChange {
            NotificationCenter.default.post(name: .tagColorsDidChange, object: tagID)
        }
    }

    public static func pruneColors(keeping validTagIDs: Set<Int64>) {
        var didChange = false

        lock.lock()
        loadCacheIfNeededLocked()

        let initialCount = cachedHexByTagID.count
        cachedHexByTagID = cachedHexByTagID.filter { validTagIDs.contains($0.key) }
        didChange = cachedHexByTagID.count != initialCount

        if didChange {
            persistLocked()
        }

        lock.unlock()

        if didChange {
            NotificationCenter.default.post(name: .tagColorsDidChange, object: nil)
        }
    }

    public static func suggestedColor(for tagName: String) -> Color {
        fallbackColor(forTagID: TagID(value: 0), tagName: tagName)
    }

    private static func loadCacheIfNeededLocked() {
        guard !didLoadCache else { return }
        defer { didLoadCache = true }

        guard let raw = defaults.dictionary(forKey: storageKey) as? [String: String] else {
            cachedHexByTagID = [:]
            return
        }

        cachedHexByTagID = raw.reduce(into: [:]) { map, entry in
            guard let id = Int64(entry.key) else { return }
            map[id] = entry.value
        }
    }

    private static func persistLocked() {
        let serialized = cachedHexByTagID.reduce(into: [String: String]()) { map, entry in
            map[String(entry.key)] = entry.value
        }
        defaults.set(serialized, forKey: storageKey)
    }

    private static func fallbackColor(forTagID tagID: TagID, tagName: String?) -> Color {
        let normalizedName = (tagName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let hashSeed = normalizedName.isEmpty ? "tag-\(tagID.value)" : "tag-\(tagID.value)-\(normalizedName)"
        let hash = stableHash(for: hashSeed)
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.72, brightness: 0.88)
    }

    private static func stableHash(for input: String) -> UInt64 {
        // FNV-1a 64-bit hash for deterministic color assignment.
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    private static func colorFromHex(_ hex: String) -> Color? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6 else { return nil }
        return Color(hex: cleaned)
    }

    private static func hexString(from color: Color) -> String {
        let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.systemBlue

        let red = max(0, min(255, Int((nsColor.redComponent * 255).rounded())))
        let green = max(0, min(255, Int((nsColor.greenComponent * 255).rounded())))
        let blue = max(0, min(255, Int((nsColor.blueComponent * 255).rounded())))

        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}

// MARK: - Design tokens
//
// skymac's colours, from design/README.md: the first value is for light, the second for dark. History is
// cool, so the accent is violet. Orange means that something is live, and belongs to the cursor.
//
// Roles
//   page            – window / page background
//   surface         – cards, panels, inputs, menus, popovers
//   surfaceSunken   – sidebars, table headers, inset wells
//   surfaceHover    – row / nav / ghost-button hover wash
//   ink, ink2       – primary / secondary text
//   muted           – captions and tertiary text (page and surface only)
//   border          – decorative hairlines; borderStrong – control edges (3:1)
//   accent (violet) – the single voice: primary fills, links, focus ring, selection
//   accentWash      – quiet selected state (text on it is `ink`)
//   good / warning / critical (+ `…Bg`) – status text on its own tinted background

/// A light/dark pair of sRGB hex values.
public struct RecorderToken: Sendable {
    public let light: UInt32
    public let dark: UInt32

    public init(_ light: UInt32, _ dark: UInt32) {
        self.light = light
        self.dark = dark
    }
}

public enum RecorderTokens {
    public static let page = RecorderToken(0xF3F2FD, 0x100D26)
    public static let surface = RecorderToken(0xFFFFFF, 0x1B1640)
    public static let surfaceSunken = RecorderToken(0xEAE8FA, 0x0B0920)
    public static let surfaceHover = RecorderToken(0xEEECFC, 0x251F52)
    public static let ink = RecorderToken(0x1A1440, 0xF1EFFF)
    public static let ink2 = RecorderToken(0x544D80, 0xB4ADD9)
    public static let muted = RecorderToken(0x655E90, 0xA39BCD)
    public static let border = RecorderToken(0xDCD9F2, 0x2E2760)
    public static let borderStrong = RecorderToken(0x8B83C4, 0x6A5FB0)
    public static let accent = RecorderToken(0x5A3DE0, 0xA08CFF)
    public static let accentHover = RecorderToken(0x4A2FC8, 0xB5A5FF)
    public static let onAccent = RecorderToken(0xFFFFFF, 0x100D26)
    public static let accentWash = RecorderToken(0xE6E1FF, 0x2A2159)
    public static let good = RecorderToken(0x2A6B47, 0x8FD0A8)
    public static let goodBg = RecorderToken(0xDFF2E7, 0x15322A)
    public static let warning = RecorderToken(0x7A5C14, 0xE0C27A)
    public static let warningBg = RecorderToken(0xF7EDD0, 0x3A2F1A)
    public static let critical = RecorderToken(0xB0304A, 0xFF9CAB)
    public static let criticalBg = RecorderToken(0xFBE3E7, 0x3F1A2A)
    public static let series1 = RecorderToken(0x5A3DE0, 0xA08CFF)
    public static let series2 = RecorderToken(0x1F78B4, 0x6FC3F0)
    public static let series3 = RecorderToken(0x2A6B47, 0x8FD0A8)
    public static let termBg = RecorderToken(0x100D26, 0x0B0920)
    public static let termInk = RecorderToken(0xF1EFFF, 0xF1EFFF)
}

extension NSColor {
    convenience init(recorderHex hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// Appearance-adaptive color for a design token (use in AppKit menus, status items and windows).
    public static func token(_ token: RecorderToken, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(recorderHex: isDark ? token.dark : token.light, alpha: alpha)
        }
    }

    public static var recorderInk: NSColor { token(RecorderTokens.ink) }
    public static var recorderInk2: NSColor { token(RecorderTokens.ink2) }
    public static var recorderMuted: NSColor { token(RecorderTokens.muted) }
    public static var recorderPage: NSColor { token(RecorderTokens.page) }
    public static var recorderSurface: NSColor { token(RecorderTokens.surface) }
    public static var recorderAccent: NSColor { token(RecorderTokens.accent) }
}

extension Color {
    /// Appearance-adaptive color for a design token.
    public init(_ token: RecorderToken, opacity: Double = 1) {
        self = Color(nsColor: NSColor.token(token, alpha: CGFloat(opacity)))
    }

    /// Adaptive color from explicit light/dark hex values with optional alpha (shadows and scrims).
    public static func recorderDynamic(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(recorderHex: isDark ? dark : light, alpha: CGFloat(isDark ? darkAlpha : lightAlpha))
        })
    }

    // MARK: Surfaces
    public static let recorderPage = Color(RecorderTokens.page)
    public static let recorderSurface = Color(RecorderTokens.surface)
    public static let recorderSurfaceSunken = Color(RecorderTokens.surfaceSunken)
    public static let recorderSurfaceHover = Color(RecorderTokens.surfaceHover)

    // MARK: Text
    public static let recorderInk = Color(RecorderTokens.ink)
    public static let recorderInk2 = Color(RecorderTokens.ink2)
    public static let recorderMuted = Color(RecorderTokens.muted)

    // MARK: Lines
    public static let recorderHairline = Color(RecorderTokens.border)
    public static let recorderBorderStrong = Color(RecorderTokens.borderStrong)

    // MARK: Accent
    public static let recorderAccent = Color(RecorderTokens.accent)
    public static let recorderAccentHover = Color(RecorderTokens.accentHover)
    public static let recorderOnAccent = Color(RecorderTokens.onAccent)
    public static let recorderAccentWash = Color(RecorderTokens.accentWash)
    public static let recorderSubmitAccent = Color(RecorderTokens.accent)

    // MARK: Status
    public static let recorderGood = Color(RecorderTokens.good)
    public static let recorderGoodBg = Color(RecorderTokens.goodBg)
    public static let recorderWarningText = Color(RecorderTokens.warning)
    public static let recorderWarningBg = Color(RecorderTokens.warningBg)
    public static let recorderCritical = Color(RecorderTokens.critical)
    public static let recorderCriticalBg = Color(RecorderTokens.criticalBg)

    // MARK: Scrim (dims content behind modals; ink in light, black in dark, never a lightening wash)
    public static let recorderScrim = Color.recorderDynamic(light: 0x1A1440, dark: 0x000000, lightAlpha: 0.35, darkAlpha: 0.55)

    // MARK: Charts and terminal
    public static let recorderSeries1 = Color(RecorderTokens.series1)
    public static let recorderSeries2 = Color(RecorderTokens.series2)
    public static let recorderSeries3 = Color(RecorderTokens.series3)
    public static let recorderTermBg = Color(RecorderTokens.termBg)
    public static let recorderTermInk = Color(RecorderTokens.termInk)

    // MARK: Legacy names (kept so existing call sites restyle automatically)
    public static let recorderDeepBlue = Color.recorderPage
    public static let recorderBrandBlue = Color.recorderAccent
    public static let recorderCard = Color.recorderSurface
    public static let recorderSecondaryColor = Color.recorderSurfaceSunken
    public static let recorderForeground = Color.recorderInk
    public static let recorderMutedForeground = Color.recorderMuted

    public static let recorderDanger = Color.recorderCritical
    public static let recorderSuccess = Color.recorderGood
    public static let recorderWarning = Color.recorderWarningText

    // MARK: Segment Colors (extracted from app icon; data, not chrome)
    public static func segmentColor(for bundleID: String) -> Color {
        AppIconColorCache.shared.color(for: bundleID)
    }

    // MARK: Semantic Colors (adapt to light / dark)
    public static let recorderBackground = Color.recorderPage
    public static let recorderSecondaryBackground = Color.recorderSurface
    public static let recorderTertiaryBackground = Color.recorderSurfaceSunken

    public static let recorderPrimary = Color.recorderInk
    public static let recorderSecondary = Color.recorderInk2

    public static let recorderBorder = Color.recorderHairline
    public static let recorderHover = Color.recorderSurfaceHover

    // MARK: Search Highlight (drawn over captured screenshots; stays a functional honey)
    public static let recorderMatchHighlight = Color(red: 232 / 255, green: 190 / 255, blue: 80 / 255).opacity(0.45)
    public static let recorderBoundingBox = Color.recorderAccent
    public static let recorderBoundingBoxSecondary = Color.recorderSeries3
}

// MARK: - Appearance

/// Routes the Auto / Light / Dark preference to `NSApp.appearance`. The fullscreen
/// timeline is always dark because it floats over arbitrary screenshots.
public enum RecorderAppearance {
    private static let store = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard

    /// Applies the stored `theme` preference ("auto" | "light" | "dark"); defaults to following the system.
    @MainActor
    public static func applyStoredPreference() {
        // Persisted by Settings as ThemePreference raw values: "Auto" | "Light" | "Dark".
        switch store.string(forKey: "theme")?.lowercased() {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    /// Applies an explicit preference ("Auto" | "Light" | "Dark", case-insensitive).
    @MainActor
    public static func apply(_ rawValue: String) {
        switch rawValue.lowercased() {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    /// For windows that must stay dark regardless of the preference.
    public static var alwaysDark: NSAppearance? { NSAppearance(named: .darkAqua) }
}

// MARK: - Typography

/// Available font styles for the app
public enum RecorderFontStyle: String, CaseIterable, Identifiable, Sendable {
    case sans, rounded, serif

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sans: return "SF Pro"
        case .rounded: return "SF Pro Rounded"
        case .serif: return "New York"
        }
    }

    public var description: String {
        switch self {
        case .sans: return "The system's own"
        case .rounded: return "Softer"
        case .serif: return "Like a book"
        }
    }

    var design: Font.Design {
        switch self {
        case .sans: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        }
    }
}

/// Centralized font configuration for the entire app.
/// Font style can be changed in Settings.
public enum RecorderFont {
    /// UserDefaults key for font preference
    private static let fontStyleKey = "recorderFontStyle"

    /// Shared UserDefaults store (same as Settings uses)
    private static let settingsStore = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard

    /// The current font style (persisted in UserDefaults)
    public static var currentStyle: RecorderFontStyle {
        get {
            if let rawValue = settingsStore.string(forKey: fontStyleKey),
               let style = RecorderFontStyle(rawValue: rawValue) {
                return style
            }
            return .sans
        }
        set {
            settingsStore.set(newValue.rawValue, forKey: fontStyleKey)
            // Post notification so views can update
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .fontStyleDidChange, object: newValue)
            }
        }
    }

    /// The font design used throughout the app
    public static var design: Font.Design {
        currentStyle.design
    }

    /// Creates a font with the app's current design style.
    public static func font(size: CGFloat, weight: Font.Weight) -> Font {
        .system(size: size, weight: weight, design: design)
    }

    /// For captions and metadata.
    public static func italic(size: CGFloat) -> Font { font(size: size, weight: .regular) }

    /// Creates a monospaced font (ignores the design setting).
    public static func mono(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension NSFont {
    /// For AppKit text. Matches RecorderFont.font(size:weight:).
    public static func recorderFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign =
            switch RecorderFont.currentStyle {
            case .sans: .default
            case .rounded: .rounded
            case .serif: .serif
            }
        return font.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }

    /// For AppKit text. Matches RecorderFont.mono(size:weight:).
    public static func recorderMono(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }
}

extension Font {
    // Design-system type scale: page-title 28/600, section-title 20/600, body 15, body-sm 13.5,
    // caption 12.5 (italic for metadata), label 12/600, stat 28 mono, code 13 mono.

    // MARK: Display (Hero text, large numbers)
    public static var recorderDisplay: Font { RecorderFont.font(size: 48, weight: .semibold) }
    public static var recorderDisplay2: Font { RecorderFont.font(size: 36, weight: .semibold) }
    public static var recorderDisplay3: Font { RecorderFont.font(size: 32, weight: .semibold) }

    // MARK: Titles
    /// page-title: one per page.
    public static var recorderTitle: Font { RecorderFont.font(size: 28, weight: .semibold) }
    /// section-title: panel and modal headings.
    public static var recorderTitle2: Font { RecorderFont.font(size: 20, weight: .semibold) }
    public static var recorderTitle3: Font { RecorderFont.font(size: 17, weight: .semibold) }

    // MARK: Large Numbers (stat: mono, tabular)
    public static var recorderLargeNumber: Font { RecorderFont.mono(size: 28, weight: .medium) }
    public static var recorderMediumNumber: Font { RecorderFont.mono(size: 22, weight: .medium) }

    // MARK: Body Text
    public static var recorderHeadline: Font { RecorderFont.font(size: 17, weight: .semibold) }
    /// body: default copy.
    public static var recorderBody: Font { RecorderFont.font(size: 15, weight: .regular) }
    public static var recorderBodyMedium: Font { RecorderFont.font(size: 15, weight: .regular) }
    public static var recorderBodyBold: Font { RecorderFont.font(size: 15, weight: .semibold) }
    /// body-sm: tables, nav, buttons.
    public static var recorderCallout: Font { RecorderFont.font(size: 13.5, weight: .regular) }
    public static var recorderCalloutMedium: Font { RecorderFont.font(size: 13.5, weight: .regular) }
    public static var recorderCalloutBold: Font { RecorderFont.font(size: 13.5, weight: .semibold) }

    // MARK: Small Text
    /// caption size, upright. Use `recorderMeta` for subtitles and metadata.
    public static var recorderCaption: Font { RecorderFont.font(size: 12.5, weight: .regular) }
    public static var recorderCaptionMedium: Font { RecorderFont.font(size: 12.5, weight: .regular) }
    public static var recorderCaptionBold: Font { RecorderFont.font(size: 12.5, weight: .semibold) }
    /// caption: italic, for subtitles and metadata in `muted`.
    public static var recorderMeta: Font { RecorderFont.italic(size: 12.5) }
    /// label: form and tile labels. Pair with `.recorderLabelTracking()`.
    public static var recorderLabel: Font { RecorderFont.font(size: 12, weight: .semibold) }
    public static var recorderCaption2: Font { RecorderFont.font(size: 12, weight: .regular) }
    public static var recorderCaption2Medium: Font { RecorderFont.font(size: 12, weight: .regular) }
    public static var recorderCaption2Bold: Font { RecorderFont.font(size: 12, weight: .semibold) }

    // MARK: Tiny Text (for badges)
    public static var recorderTiny: Font { RecorderFont.font(size: 11, weight: .regular) }
    public static var recorderTinyMedium: Font { RecorderFont.font(size: 11, weight: .regular) }
    public static var recorderTinyBold: Font { RecorderFont.font(size: 11, weight: .semibold) }

    // MARK: Monospace (code: IDs, timestamps, bytes; always Plex Mono)
    public static var recorderMono: Font { RecorderFont.mono(size: 13) }
    public static var recorderMonoSmall: Font { RecorderFont.mono(size: 12) }
    public static var recorderMonoLarge: Font { RecorderFont.mono(size: 15) }
}

extension View {
    /// label tracking (0.03em at 12pt).
    public func recorderLabelTracking() -> some View {
        self.tracking(0.36)
    }
}

// MARK: - Spacing, radius, borders

extension CGFloat {
    // MARK: Spacing scale (space-1 … space-7)
    public static let space1: CGFloat = 4
    public static let space2: CGFloat = 8
    public static let space3: CGFloat = 12
    public static let space4: CGFloat = 16
    public static let space5: CGFloat = 20
    public static let space6: CGFloat = 28
    public static let space7: CGFloat = 40

    // Legacy names
    public static let spacingXS: CGFloat = 4
    public static let spacingS: CGFloat = 8
    public static let spacingM: CGFloat = 16
    public static let spacingL: CGFloat = 20
    public static let spacingXL: CGFloat = 28
    public static let spacingXXL: CGFloat = 40

    // MARK: Radius (radius-sm / md / lg / pill)
    public static let radiusSm: CGFloat = 8
    public static let radiusMd: CGFloat = 12
    public static let radiusLg: CGFloat = 18
    public static let radiusPill: CGFloat = 999

    public static let cornerRadiusS: CGFloat = 8
    public static let cornerRadiusM: CGFloat = 12
    public static let cornerRadiusL: CGFloat = 18

    public static let borderWidth: CGFloat = 1
    public static let borderWidthThick: CGFloat = 2

    public static let iconSizeS: CGFloat = 16
    public static let iconSizeM: CGFloat = 20
    public static let iconSizeL: CGFloat = 24
    public static let iconSizeXL: CGFloat = 32

    // MARK: Layout
    public static let sidebarWidth: CGFloat = 200
    public static let toolbarHeight: CGFloat = 44
    public static let timelineBarHeight: CGFloat = 80
    public static let thumbnailSize: CGFloat = 120

    // MARK: Utility
    /// Clamp value to a closed range
    public func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        return Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Shadow Styles (shadow-sm / md / lg: soft, diffuse, never hard-offset)

public enum RecorderElevation: Sendable {
    case sm, md, lg
}

private struct RecorderElevationModifier: ViewModifier {
    let elevation: RecorderElevation

    private static let tint: UInt32 = 0x1A1440

    /// Two stacked shadow layers for every elevation so the view tree keeps the same structure when a call site
    /// flips elevation on state changes (the unused layer is fully transparent).
    private var layers: (a: (l: Double, d: Double, r: CGFloat, y: CGFloat), b: (l: Double, d: Double, r: CGFloat, y: CGFloat)) {
        switch elevation {
        case .sm: return ((0.06, 0.30, 1, 1), (0, 0, 0, 0))
        case .md: return ((0.05, 0.30, 1, 1), (0.07, 0.32, 9, 6))
        case .lg: return ((0.05, 0.30, 2, 2), (0.12, 0.45, 20, 16))
        }
    }

    func body(content: Content) -> some View {
        let layers = layers
        return content
            .shadow(color: shade(light: layers.a.l, dark: layers.a.d), radius: layers.a.r, x: 0, y: layers.a.y)
            .shadow(color: shade(light: layers.b.l, dark: layers.b.d), radius: layers.b.r, x: 0, y: layers.b.y)
    }

    private func shade(light: Double, dark: Double) -> Color {
        Color.recorderDynamic(light: Self.tint, dark: 0x000000, lightAlpha: light, darkAlpha: dark)
    }
}

extension View {
    public func recorderElevation(_ elevation: RecorderElevation) -> some View {
        self.modifier(RecorderElevationModifier(elevation: elevation))
    }

    public func recorderShadowLight() -> some View { recorderElevation(.sm) }
    public func recorderShadowMedium() -> some View { recorderElevation(.md) }
    public func recorderShadowHeavy() -> some View { recorderElevation(.lg) }

    /// The design system has no glows; kept as a no-op so existing call sites compile.
    public func recorderGlow(color: Color = .recorderAccent, radius: CGFloat = 20) -> some View {
        self
    }

    /// 2px accent focus ring with 2px offset, shown when the control has keyboard focus.
    public func recorderFocusRing(cornerRadius: CGFloat = .radiusMd) -> some View {
        self.modifier(RecorderFocusRingModifier(cornerRadius: cornerRadius))
    }
}

private struct RecorderFocusRingModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content.overlay(
            RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
                .stroke(Color.recorderAccent, lineWidth: 2)
                .padding(-4)
                .opacity(isFocused ? 1 : 0)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - Matte surface (replaces glassmorphism: flat surface, hairline, soft shadow)

public struct GlassmorphismModifier: ViewModifier {
    var cornerRadius: CGFloat
    var opacity: Double

    public init(cornerRadius: CGFloat = .radiusLg, opacity: Double = 0.1) {
        self.cornerRadius = cornerRadius
        self.opacity = opacity
    }

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.recorderSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.recorderBorder, lineWidth: 1)
            )
            .recorderElevation(.sm)
    }
}

extension View {
    /// Formerly glassmorphism; now the design system's flat `surface` with a hairline.
    public func glassmorphism(cornerRadius: CGFloat = .radiusLg, opacity: Double = 0.1) -> some View {
        self.modifier(GlassmorphismModifier(cornerRadius: cornerRadius, opacity: opacity))
    }
}

// MARK: - Gradients
//
// The design system uses flat color only. These statics are kept (as two-stop gradients of one color) so
// existing call sites compile; replace them with a solid token when touching a call site.

extension LinearGradient {
    private static func flat(_ color: Color) -> LinearGradient {
        LinearGradient(colors: [color, color], startPoint: .top, endPoint: .bottom)
    }

    public static var recorderAccentGradient: LinearGradient { flat(.recorderAccent) }
    public static let recorderBrandGradient = flat(.recorderAccent)
    public static let recorderPurpleGradient = flat(.recorderAccent)
    public static let recorderGreenGradient = flat(.recorderGood)
    public static let recorderOrangeGradient = flat(.recorderWarningText)
    public static let recorderSubtleGradient = flat(.recorderSurfaceHover)
}

// MARK: - Button Styles

public enum RecorderButtonKind: Sendable {
    case primary, secondary, ghost, danger
}

public enum RecorderButtonSize: Sendable {
    case md, sm
}

/// Design-system button: `primary` (once per view), `secondary`, `ghost`, plus `danger` for destructive actions.
public struct RecorderButtonStyle: ButtonStyle {
    let kind: RecorderButtonKind
    let size: RecorderButtonSize

    public init(_ kind: RecorderButtonKind = .secondary, size: RecorderButtonSize = .md) {
        self.kind = kind
        self.size = size
    }

    public func makeBody(configuration: Configuration) -> some View {
        RecorderButtonBody(configuration: configuration, kind: kind, size: size)
    }
}

private struct RecorderButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: RecorderButtonKind
    let size: RecorderButtonSize

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    private var radius: CGFloat { size == .sm ? .radiusSm : .radiusMd }

    var body: some View {
        configuration.label
            .font(size == .sm ? .recorderCaption : .recorderCallout)
            .foregroundColor(foreground)
            .padding(.horizontal, size == .sm ? 12 : 16)
            .padding(.vertical, size == .sm ? 5 : 8)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(border, lineWidth: 1)
            )
            .shadow(color: showsShadow ? Color.recorderDynamic(light: 0x1A1440, dark: 0x000000, lightAlpha: 0.06, darkAlpha: 0.3) : .clear,
                    radius: 1, x: 0, y: 1)
            .recorderFocusRing(cornerRadius: radius)
            .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1) : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.18), value: isHovering)
    }

    private var showsShadow: Bool { isEnabled && isHovering && kind != .ghost && kind != .primary }

    private var foreground: Color {
        switch kind {
        case .primary: return .recorderOnAccent
        case .secondary: return .recorderInk
        case .ghost: return .recorderAccent
        case .danger: return .recorderCritical
        }
    }

    private var background: Color {
        let hovering = isEnabled && isHovering
        switch kind {
        case .primary: return hovering ? .recorderAccentHover : .recorderAccent
        case .secondary: return hovering ? .recorderSurfaceHover : .recorderSurface
        case .ghost: return Color.recorderSurfaceHover.opacity(hovering ? 1 : 0)
        case .danger: return hovering ? Color.recorderCriticalBg.opacity(0.7) : .recorderCriticalBg
        }
    }

    private var border: Color {
        let hovering = isEnabled && isHovering
        switch kind {
        case .primary: return hovering ? .recorderAccentHover : .recorderAccent
        case .secondary: return .recorderBorderStrong
        case .ghost: return .clear
        case .danger: return Color.recorderCritical
        }
    }
}

public struct RecorderPrimaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        RecorderButtonStyle(.primary).makeBody(configuration: configuration)
    }
}

public struct RecorderSecondaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        RecorderButtonStyle(.secondary).makeBody(configuration: configuration)
    }
}

public struct RecorderDangerButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        RecorderButtonStyle(.danger).makeBody(configuration: configuration)
    }
}

// MARK: - Card Style

public struct RecorderCardModifier: ViewModifier {
    public func body(content: Content) -> some View {
        content
            .padding(.horizontal, 20)
            .padding(.vertical, .space4)
            .background(
                RoundedRectangle(cornerRadius: .radiusMd, style: .continuous).fill(Color.recorderSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: .radiusMd, style: .continuous).stroke(Color.recorderBorder, lineWidth: 1)
            )
            .recorderElevation(.sm)
    }
}

extension View {
    /// Card: `surface` with a `border` hairline, `radius-md` and `shadow-sm`. Cards sit on `page`, never in cards.
    public func recorderCard() -> some View {
        self.modifier(RecorderCardModifier())
    }
}

// MARK: - Hover Effect

public struct RecorderHoverModifier: ViewModifier {
    @State private var isHovered = false

    public func body(content: Content) -> some View {
        content
            .background(isHovered ? Color.recorderHover : Color.clear)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

extension View {
    public func recorderHover() -> some View {
        self.modifier(RecorderHoverModifier())
    }
}

// MARK: - Timeline Scale Factor

/// Provides resolution-adaptive scaling for timeline UI elements
/// Baseline is 1080p (1920x1080) where scale = 1.0
/// Scales proportionally for larger/smaller screens
public struct TimelineScaleFactor {
    /// Reference height for scale factor 1.0 (1080p)
    private static let referenceHeight: CGFloat = 1080

    /// Minimum scale factor to prevent UI from becoming too small
    private static let minScale: CGFloat = 0.85

    /// Maximum scale factor to prevent UI from becoming too large
    private static let maxScale: CGFloat = 1.35

    /// Thread-safe cached scale factor to prevent size changes during window lifecycle
    private static var _cachedScaleFactor: CGFloat?
    private static let lock = NSLock()

    /// Calculate scale factor based on the screen where the timeline is displayed
    /// Returns cached value to prevent UI size changes during window lifecycle
    public static var current: CGFloat {
        lock.lock()
        defer { lock.unlock() }

        if let cached = _cachedScaleFactor {
            return cached
        }

        // Use the screen where the mouse is (where the timeline will open),
        // not NSScreen.main (which is always the primary display)
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return 1.0 }
        let screenHeight = screen.frame.height
        let rawScale = screenHeight / referenceHeight
        let scale = min(maxScale, max(minScale, rawScale))
        _cachedScaleFactor = scale
        return scale
    }

    /// Reset the cached scale factor (call when timeline window closes)
    public static func resetCache() {
        lock.lock()
        defer { lock.unlock() }
        _cachedScaleFactor = nil
    }

    /// Calculate scale factor for a specific screen
    public static func forScreen(_ screen: NSScreen?) -> CGFloat {
        guard let screen = screen else { return 1.0 }
        let screenHeight = screen.frame.height
        let rawScale = screenHeight / referenceHeight
        return min(maxScale, max(minScale, rawScale))
    }

    // MARK: - Timeline Tape Dimensions (scaled)

    /// Base tape height (42pt at 1080p)
    public static var tapeHeight: CGFloat { 42 * current }

    /// Block spacing between app segments
    public static var blockSpacing: CGFloat { 2 * current }

    /// App icon size within blocks
    public static var appIconSize: CGFloat { 30 * current }

    /// Minimum block width to show app icon
    public static var iconDisplayThreshold: CGFloat { 40 * current }

    /// Playhead width
    public static var playheadWidth: CGFloat { 6 * current }

    // MARK: - Control Positioning (scaled)

    /// Y offset for control buttons above tape.
    /// Raised by 10pt from baseline.
    public static var controlsYOffset: CGFloat { -65 * current }

    /// Y offset for floating search panel
    public static var searchPanelYOffset: CGFloat { -195 * current }

    /// Y offset for calendar picker
    public static var calendarPickerYOffset: CGFloat { -280 * current }

    /// X position for left controls
    public static var leftControlsX: CGFloat { 130 * current }

    /// X offset from right edge for right controls
    public static var rightControlsXOffset: CGFloat { 100 * current }

    // MARK: - Container Dimensions (scaled)

    /// Blur backdrop height
    public static var blurBackdropHeight: CGFloat { 350 * current }

    /// Bottom padding for tape
    public static var tapeBottomPadding: CGFloat { 40 * current }

    /// Offset when controls are hidden
    public static var hiddenControlsOffset: CGFloat { 150 * current }

    /// Close button Y offset when hidden
    public static var closeButtonHiddenYOffset: CGFloat { -100 * current }

    // MARK: - Button/Control Sizes (scaled)

    /// Control button size
    public static var controlButtonSize: CGFloat { 38 * current }

    /// Close button size (top-right X button)
    public static var closeButtonSize: CGFloat { 38 * current }

    /// Zoom slider width
    public static var zoomSliderWidth: CGFloat { 110 * current }

    /// Search button width
    public static var searchButtonWidth: CGFloat { 190 * current }

    // MARK: - Panel Dimensions (scaled)

    /// Floating date search panel width
    public static var searchPanelWidth: CGFloat { 420 * current }

    /// Calendar picker width
    public static var calendarPickerWidth: CGFloat { 280 * current }

    /// Calendar picker height
    public static var calendarPickerHeight: CGFloat { 340 * current }

    // MARK: - Font Sizes (scaled)

    /// Callout font size (16pt base)
    public static var fontCallout: CGFloat { 16 * current }

    /// Caption font size (14pt base)
    public static var fontCaption: CGFloat { 14 * current }

    /// Caption2 font size (12pt base)
    public static var fontCaption2: CGFloat { 12 * current }

    /// Tiny font size (11pt base)
    public static var fontTiny: CGFloat { 11 * current }

    /// Mono font size (15pt base)
    public static var fontMono: CGFloat { 15 * current }

    // MARK: - Padding/Spacing (scaled)

    /// Standard horizontal padding for buttons
    public static var buttonPaddingH: CGFloat { 12 * current }

    /// Standard vertical padding for buttons
    public static var buttonPaddingV: CGFloat { 8 * current }

    /// Larger horizontal padding
    public static var paddingH: CGFloat { 18 * current }

    /// Larger vertical padding
    public static var paddingV: CGFloat { 12 * current }

    /// Control spacing
    public static var controlSpacing: CGFloat { 14 * current }

    /// Icon spacing within buttons
    public static var iconSpacing: CGFloat { 8 * current }
}

// MARK: - Unified Menu & Popover Design System

/// Unified design system for all menus, popovers, and dialogs
/// Based on the right-click context menu design (optimal reference)
public struct RecorderMenuStyle {
    private init() {}

    // MARK: - Container Styling

    /// Background color for all menus, popovers, and dialogs
    public static let backgroundColor = Color.recorderSurface

    /// Corner radius for all containers
    public static let cornerRadius: CGFloat = 12

    /// Border color (hairline)
    public static let borderColor = Color.recorderBorder

    /// Border width
    public static let borderWidth: CGFloat = 1

    /// Shadow configuration
    public static let shadowColor = Color.recorderDynamic(light: 0x1A1440, dark: 0x000000, lightAlpha: 0.14, darkAlpha: 0.5)
    public static let shadowRadius: CGFloat = 18
    public static let shadowY: CGFloat = 8

    // MARK: - Interactive Item Styling

    /// Hover background color for menu items
    public static let itemHoverColor = Color.recorderSurfaceHover

    /// Corner radius for menu items
    public static let itemCornerRadius: CGFloat = 8

    /// Horizontal padding for menu items
    public static let itemPaddingH: CGFloat = 12

    /// Vertical padding for menu items
    public static let itemPaddingV: CGFloat = 6

    /// Spacing between items
    public static let itemSpacing: CGFloat = 0

    // MARK: - Typography

    /// Font for menu item text
    public static var font: Font { RecorderFont.font(size: 13.5, weight: .regular) }

    /// Font size value (for non-SwiftUI contexts)
    public static let fontSize: CGFloat = 13.5

    /// Font for keyboard shortcut hints shown on the right side of menu rows
    /// Use default system design so symbol glyphs like "⌫" and "⌘" render cleanly.
    public static var shortcutFont: Font { RecorderFont.mono(size: 12.5) }

    /// Reserved width for the right-aligned shortcut column
    public static let shortcutColumnMinWidth: CGFloat = 38

    /// Font weight
    public static let fontWeight: Font.Weight = .regular

    /// Icon size
    public static let iconSize: CGFloat = 13

    /// Icon frame width (for alignment)
    public static let iconFrameWidth: CGFloat = 18

    /// Spacing between icon and text
    public static let iconTextSpacing: CGFloat = 10

    // MARK: - Colors

    /// Primary text color
    public static let textColor = Color.recorderInk

    /// Secondary text color (muted)
    public static let textColorMuted = Color.recorderInk2

    /// Destructive action color
    public static let destructiveColor = Color.recorderCritical

    /// Chevron color (for submenus)
    public static let chevronColor = Color.recorderMuted

    /// Chevron size
    public static let chevronSize: CGFloat = 10

    /// Action button color (used for all primary action buttons like Submit, Apply, Include)
    public static var actionBlue: Color {
        Color.recorderAccent
    }

    /// UI blue - desaturated, calmer blue for focus rings and subtle accents
    /// Same hue as brand blue but lower saturation for less visual noise
    public static let uiBlue = Color.recorderAccent

    /// Base accent color for filter control strokes (buttons and fields).
    /// Uses the lighter skymac accent for consistent focus/hover/open outlines.
    public static var filterStrokeAccent: Color {
        Color.recorderAccent
    }

    /// Strong stroke color for hovered/focused/open filter controls.
    public static var filterStrokeStrong: Color {
        filterStrokeAccent
    }

    /// Medium stroke color for active/selected filter controls.
    public static var filterStrokeMedium: Color {
        filterStrokeAccent.opacity(0.6)
    }

    /// Subtle resting stroke color for filter controls.
    public static var filterStrokeSubtle: Color {
        Color.recorderBorderStrong
    }

    // MARK: - Search Field Styling (within menus)

    /// Search field background
    public static let searchFieldBackground = Color.recorderSurfaceSunken

    /// Search field corner radius
    public static let searchFieldCornerRadius: CGFloat = 8

    /// Search field padding
    public static let searchFieldPaddingH: CGFloat = 10
    public static let searchFieldPaddingV: CGFloat = 6

    // MARK: - Animation

    /// Standard animation duration for hover effects
    public static let hoverAnimationDuration: CGFloat = 0.1

    /// Animation for menu appearance
    public static let appearanceAnimation = Animation.easeOut(duration: 0.18)
}

// MARK: - Timeline Overlay Surface Families

/// Fullscreen timeline overlays must use one of two families:
/// glass black for transient HUD chrome, or matte dark gray for owned editors/dialogs.
public enum RecorderTimelineGlassVariant {
    case chip
    case banner
    case panel

    /// Flat `surface` (dark, since the timeline window is forced dark); no blur, no glass.
    var fillColor: Color { Color.recorderSurface }

    var materialOpacity: Double { 0 }

    var borderColor: Color { Color.recorderBorder }

    var shadowColor: Color {
        Color.recorderDynamic(light: 0x1A1440, dark: 0x000000, lightAlpha: 0.14, darkAlpha: 0.45)
    }

    var shadowRadius: CGFloat {
        switch self {
        case .chip:
            return 8
        case .banner, .panel:
            return 16
        }
    }

    var shadowY: CGFloat {
        switch self {
        case .chip:
            return 3
        case .banner, .panel:
            return 8
        }
    }
}

public struct RecorderTimelineGlassSurface: ViewModifier {
    let variant: RecorderTimelineGlassVariant
    let cornerRadius: CGFloat
    let borderColorOverride: Color?

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(variant.fillColor)
                    .shadow(
                        color: variant.shadowColor,
                        radius: variant.shadowRadius,
                        y: variant.shadowY
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(borderColorOverride ?? variant.borderColor, lineWidth: 1)
            )
    }
}

public struct RecorderMattePanelSurface: ViewModifier {
    let cornerRadius: CGFloat
    let addPadding: Bool

    public func body(content: Content) -> some View {
        content.recorderMenuContainer(addPadding: addPadding, cornerRadius: cornerRadius)
    }
}

// MARK: - Reusable Menu Components

/// Standardized menu button component
/// Used in context menus, popovers, and dialogs for consistent appearance
public struct RecorderMenuButton: View {
    let icon: String
    let title: String
    var shortcut: String? = nil
    var showChevron: Bool = false
    var isDestructive: Bool = false
    var isDisabled: Bool = false
    var onHoverChanged: ((Bool) -> Void)? = nil
    let action: () -> Void

    @State private var isHovering = false

    public init(
        icon: String,
        title: String,
        shortcut: String? = nil,
        showChevron: Bool = false,
        isDestructive: Bool = false,
        isDisabled: Bool = false,
        onHoverChanged: ((Bool) -> Void)? = nil,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.title = title
        self.shortcut = shortcut
        self.showChevron = showChevron
        self.isDestructive = isDestructive
        self.isDisabled = isDisabled
        self.onHoverChanged = onHoverChanged
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: RecorderMenuStyle.iconTextSpacing) {
                RecorderSymbol(icon, size: RecorderMenuStyle.iconSize, weight: RecorderMenuStyle.fontWeight)
                    .foregroundColor(foregroundColor)
                    .frame(width: RecorderMenuStyle.iconFrameWidth)

                Text(title)
                    .font(RecorderMenuStyle.font)
                    .foregroundColor(foregroundColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                Spacer(minLength: 0)

                if let shortcut {
                    Text(shortcut)
                        .font(RecorderMenuStyle.shortcutFont)
                        .foregroundColor(shortcutColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: RecorderMenuStyle.shortcutColumnMinWidth, alignment: .trailing)
                        .layoutPriority(1)
                }

                if showChevron {
                    RecorderSymbol("chevron.right", size: RecorderMenuStyle.chevronSize, weight: .semibold)
                        .foregroundColor(RecorderMenuStyle.chevronColor)
                }
            }
            .padding(.horizontal, RecorderMenuStyle.itemPaddingH)
            .padding(.vertical, RecorderMenuStyle.itemPaddingV)
            .background(
                RoundedRectangle(cornerRadius: RecorderMenuStyle.itemCornerRadius)
                    .fill(isHovering && !isDisabled ? RecorderMenuStyle.itemHoverColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: RecorderMenuStyle.hoverAnimationDuration)) {
                isHovering = hovering
            }
            if hovering && !isDisabled { NSCursor.pointingHand.push() }
            else { NSCursor.pop() }
            onHoverChanged?(hovering)
        }
    }

    private var foregroundColor: Color {
        if isDisabled {
            return RecorderMenuStyle.textColorMuted.opacity(0.5)
        } else if isDestructive {
            return RecorderMenuStyle.destructiveColor
        } else {
            return isHovering ? RecorderMenuStyle.textColor : RecorderMenuStyle.textColorMuted
        }
    }

    private var shortcutColor: Color {
        if isDisabled {
            return Color.recorderMuted.opacity(0.7)
        }
        return isHovering ? RecorderMenuStyle.textColor : RecorderMenuStyle.textColorMuted
    }
}

/// Shared UserDefaults store for accessing settings
private let menuContainerSettingsStore = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard

/// Standardized menu container modifier
/// Applies consistent background, border, and shadow to any menu/popover content
/// Border color adapts based on user's color theme preference
public struct RecorderMenuContainer: ViewModifier {
    var addPadding: Bool = true
    var cornerRadius: CGFloat = RecorderMenuStyle.cornerRadius

    private var showColoredBorders: Bool {
        menuContainerSettingsStore.bool(forKey: "timelineColoredBorders")
    }

    private var borderColor: Color {
        guard showColoredBorders else {
            return Color.recorderBorder
        }
        return Color.recorderAccent.opacity(0.5)
    }

    public func body(content: Content) -> some View {
        Group {
            if addPadding {
                content.padding(.spacingS)
            } else {
                content
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(RecorderMenuStyle.backgroundColor)
                .shadow(
                    color: RecorderMenuStyle.shadowColor,
                    radius: RecorderMenuStyle.shadowRadius,
                    y: RecorderMenuStyle.shadowY
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(borderColor, lineWidth: RecorderMenuStyle.borderWidth)
        )
    }
}

extension View {
    /// Apply standardized menu/popover container styling
    public func recorderMenuContainer(
        addPadding: Bool = true,
        cornerRadius: CGFloat = RecorderMenuStyle.cornerRadius
    ) -> some View {
        self.modifier(RecorderMenuContainer(addPadding: addPadding, cornerRadius: cornerRadius))
    }

    public func timelineGlassSurface(
        _ variant: RecorderTimelineGlassVariant,
        cornerRadius: CGFloat,
        borderColor: Color? = nil
    ) -> some View {
        self.modifier(
            RecorderTimelineGlassSurface(
                variant: variant,
                cornerRadius: cornerRadius,
                borderColorOverride: borderColor
            )
        )
    }

    public func recorderMattePanel(
        addPadding: Bool = true,
        cornerRadius: CGFloat = RecorderMenuStyle.cornerRadius
    ) -> some View {
        self.modifier(RecorderMattePanelSurface(cornerRadius: cornerRadius, addPadding: addPadding))
    }
}

/// Standardized search field for menus/popovers
public struct RecorderMenuSearchField: View {
    @Binding var text: String
    var placeholder: String
    var onSubmit: (() -> Void)? = nil
    @FocusState private var isFocused: Bool

    public init(text: Binding<String>, placeholder: String = "Search...", onSubmit: (() -> Void)? = nil) {
        self._text = text
        self.placeholder = placeholder
        self.onSubmit = onSubmit
    }

    public var body: some View {
        HStack(spacing: 8) {
            RecorderSymbol("magnifyingglass", size: 12, weight: .medium)
                .foregroundColor(.recorderMuted)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(RecorderMenuStyle.font)
                .foregroundColor(.recorderInk)
                .focused($isFocused)
                .onSubmit {
                    onSubmit?()
                }

            if !text.isEmpty {
                Button(action: { text = "" }) {
                    RecorderSymbol("xmark.circle.fill", size: 12, weight: .medium)
                        .foregroundColor(.recorderMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, RecorderMenuStyle.searchFieldPaddingH)
        .padding(.vertical, RecorderMenuStyle.searchFieldPaddingV)
        .background(
            RoundedRectangle(cornerRadius: RecorderMenuStyle.searchFieldCornerRadius)
                .fill(RecorderMenuStyle.searchFieldBackground)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            isFocused = true
        }
    }
}

// MARK: - Color Extension for Hex Support
extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

// MARK: - Ping Dot View

/// A pulsating dot indicator for status display
/// Use for showing active/connected states (green) or warning/disconnected states (orange)
public struct PingDotView: View {
    let color: Color
    let size: CGFloat
    let isAnimating: Bool

    @State private var isPulsing = false

    public init(color: Color, size: CGFloat = 8, isAnimating: Bool = true) {
        self.color = color
        self.size = size
        self.isAnimating = isAnimating
    }

    public var body: some View {
        ZStack {
            if isAnimating {
                Circle()
                    .fill(color)
                    .frame(width: size, height: size)
                    .scaleEffect(isPulsing ? 2.0 : 1.0)
                    .opacity(isPulsing ? 0.0 : 0.6)
            }

            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .onAppear {
            if isAnimating {
                withAnimation(
                    Animation.easeOut(duration: 3.0)
                        .repeatForever(autoreverses: false)
                ) {
                    isPulsing = true
                }
            }
        }
    }
}

// MARK: - Notifications

extension Notification.Name {
    /// Posted when the font style preference changes
    public static let fontStyleDidChange = Notification.Name("fontStyleDidChange")
    /// Posted when user-defined tag colors are updated
    public static let tagColorsDidChange = Notification.Name("tagColorsDidChange")
    /// Posted to request a force restart of the AI Visual Semantic Indexer
    public static let forceRestartSemanticIndexing = Notification.Name("forceRestartSemanticIndexing")
}

