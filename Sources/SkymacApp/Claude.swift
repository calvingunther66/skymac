// From DeskDive (macos/DeskDive/Claude.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AppKit

/// Where spoken or typed text goes. Both open in the Claude app, with the text
/// waiting in the message field. Nothing is sent until the person presses Return there.
enum Destination: Sendable {
    case chat, code

    /// What Claude reads. A bare "open my email" does not say that it is about this Mac,
    /// so a chat gets that after the request. Claude Code gets the words as they are.
    func message(_ request: String) -> String {
        guard self == .chat, !request.isEmpty else { return request }
        return """
            \(request)

            (Sent from skymac on my Mac. If this asks you to do, open, find or look at \
            something, do it on this Mac's screen with the skymac tools. If you do not have \
            those, say so, and do not use a connector instead. If it is only a question, just \
            answer it. It may be transcribed speech, so allow for misheard words.)
            """
    }

    /// The routes the Claude app's own Services and Dock menu use.
    func link(_ text: String) -> URL {
        var link = URLComponents()
        link.scheme = "claude"
        link.host = self == .chat ? "claude.ai" : "code"
        link.path = "/new"
        var items = [URLQueryItem]()
        if self == .chat { items.append(URLQueryItem(name: "surface", value: "chat")) }
        if !text.isEmpty { items.append(URLQueryItem(name: "q", value: text)) }
        link.queryItems = items.isEmpty ? nil : items
        // A plus sign is legal in a query, but the app would read it as a space.
        link.percentEncodedQuery = link.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return link.url!
    }

    /// False if no app handles the link, which means Claude is not installed.
    @MainActor
    @discardableResult
    func open(_ text: String) -> Bool {
        NSWorkspace.shared.open(
            link(message(text.trimmingCharacters(in: .whitespacesAndNewlines))))
    }
}
