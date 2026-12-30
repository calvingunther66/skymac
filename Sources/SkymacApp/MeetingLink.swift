import Foundation

/// The one kind of link the notch offers: a call on a host from a short list. An event's text is written by others,
/// so only the host decides, and it is read as a browser reads it.
enum MeetingLink {
    static let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com"]

    /// The first such link in an event's url, location and notes.
    static func find(in texts: [String]) -> URL? {
        for text in texts {
            for word in text.prefix(20_000).split(whereSeparator: { $0.isWhitespace || "<>\"'`(){}[]|".contains($0) }) {
                var word = word
                // The end of a sentence.
                while let last = word.last, ".,;:!".contains(last) { word = word.dropLast() }
                if let url = url(String(word)) { return url }
            }
        }
        return nil
    }

    /// Nil unless it is https, plain ASCII as written, without a user or password, and on one of the hosts or a subdomain.
    static func url(_ text: String) -> URL? {
        let scheme = "https://"
        // A letter that only looks like one, and a backslash that a browser takes for a slash, are not read.
        guard text.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) }), !text.contains("\\"), text.lowercased().hasPrefix(scheme) else { return nil }
        let authority = text.dropFirst(scheme.count).prefix { !"/?#".contains($0) }
        // No "@", "%" or brackets: what stands here is the host, and at most a port.
        guard authority.wholeMatch(of: /[A-Za-z0-9.\-]+(:[0-9]{1,5})?/) != nil else { return nil }
        let host = String(authority.prefix { $0 != ":" }).lowercased()
        guard !host.split(separator: ".", omittingEmptySubsequences: false).contains(""), hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
            let url = URL(string: text), url.host()?.lowercased() == host, url.user() == nil, url.password() == nil
        else { return nil }
        return url
    }
}
