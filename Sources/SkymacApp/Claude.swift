// From DeskDive (macos/DeskDive/Claude.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AppKit

/// Where spoken or typed text goes.
enum Destination: Sendable {
    /// Claude Code in the background, with skymac's tools.
    case agent
    /// A new Claude Code session in the Claude app, for work on code. The text waits there
    /// until the person presses Return.
    case code

    /// The route the Claude app's own Services and Dock menu use.
    static func codeLink(_ text: String) -> URL {
        var link = URLComponents()
        link.scheme = "claude"
        link.host = "code"
        link.path = "/new"
        if !text.isEmpty { link.queryItems = [URLQueryItem(name: "q", value: text)] }
        // A plus sign is legal in a query, but the app would read it as a space.
        link.percentEncodedQuery = link.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return link.url!
    }
}
