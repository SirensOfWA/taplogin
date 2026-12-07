import Foundation

/// The only thing written to an NFC tag: a universal link that names a
/// computer. It holds no secret. Copying a tag lets someone start the flow on
/// a phone that is already paired with that computer, nothing more; access
/// still needs the phone's hardware key, biometrics, and the Mac's signed
/// challenge.
///
/// Format: `https://<host>/t/<computerID>`   e.g.
/// `https://taplogin.example.com/t/q0uQf7gJQ3mE0uJH2b8c1A`
/// The URL is 52–70 bytes as an NDEF URI record, which fits easily on an
/// NTAG213 (144 bytes of user memory).
public struct TagPayload: Equatable {
    public let host: String
    public let computerID: String

    public init(host: String, computerID: String) {
        self.host = host
        self.computerID = computerID
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/t/\(computerID)"
        return components.url!
    }

    /// Parses a URL read from a tag or delivered as a universal link.
    /// `allowedHosts` must contain the universal-link domain(s) you own.
    public static func parse(_ url: URL, allowedHosts: Set<String>) -> TagPayload? {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), allowedHosts.contains(host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "t" else { return nil }
        let id = String(parts[1])
        guard TapLoginID.isValid(id) else { return nil }
        return TagPayload(host: host, computerID: id)
    }

    /// Approximate NDEF message size in bytes for a URI record with the
    /// "https://" abbreviation (prefix code 0x04).
    public var ndefMessageSize: Int {
        let uriBody = url.absoluteString.dropFirst("https://".count).utf8.count
        // TNF/flags (1) + type length (1) + payload length (1) + type "U" (1) + prefix code (1) + body
        return 5 + uriBody
    }
}
