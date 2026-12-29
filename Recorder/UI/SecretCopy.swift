import AppKit

extension NSPasteboard {
    /// For a recovery phrase: it stays on this Mac, and clipboard histories that follow nspasteboard.org skip it.
    func copySecret(_ secret: String) {
        prepareForNewContents(with: .currentHostOnly)
        setString(secret, forType: .string)
        setString("", forType: PasteboardType("org.nspasteboard.ConcealedType"))
    }
}
