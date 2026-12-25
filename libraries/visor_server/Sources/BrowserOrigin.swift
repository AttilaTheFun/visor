// Which websites a browser may reach the server from. A browser says in
// `Origin` which site's page is asking; a page of any site but the server's own and the web client's is refused,
// the REST side's requests (their preflight too) and the live channel's
// upgrade alike, before any credential is looked at. The apps and tools send
// no `Origin`, and are asked for the password alone, as ever.

import Foundation
import VisorSystem

enum BrowserOrigin {
    /// The site Visor's web client is published on. Its other pages are of
    /// the same origin, and a browser can't tell them apart, so a request
    /// from it is let in for its password alone, never for nothing
    /// (`isWebClient`, VisorServer.asksNothing).
    static let webClient = "https://attilathefun.github.io"

    /// Whether a request, or an upgrade, with these headers (names in lower
    /// case) may be answered: one that names no origin, the
    /// server's own (a web client served beside it by a front), or the
    /// published web client's.
    /// `peer`: the address the connection came from.
    static func admits(_ headers: [String: String], peer: String?) -> Bool {
        guard let origin = headers["origin"]?.lowercased() else { return true }
        return origin == webClient || isOwn(origin, headers: headers, peer: peer)
    }

    /// Whether it comes from the published web client's site.
    static func isWebClient(_ headers: [String: String]) -> Bool { headers["origin"]?.lowercased() == webClient }

    /// Whether `origin` is the address the request itself was made to:
    /// `Host`, or, from a front on this computer, the `X-Forwarded-Host` it
    /// was asked at. The scheme isn't compared: a front takes TLS off.
    private static func isOwn(_ origin: String, headers: [String: String], peer: String?) -> Bool {
        guard let asked = authority(ofOrigin: origin) else { return false }
        var own = [headers["host"]]
        if ForwardedFor.isLoopback(peer) { own.append(headers["x-forwarded-host"]) }
        return own.contains { $0.map { withoutDefaultPort($0.lowercased()) } == asked }
    }

    /// An `http(s)://host[:port]` origin's host and port; nil for anything
    /// else (`null`, a file's or a sandboxed frame's).
    private static func authority(ofOrigin origin: String) -> String? {
        for scheme in ["https://", "http://"] where origin.hasPrefix(scheme) {
            let rest = String(origin.dropFirst(scheme.count))
            return rest.isEmpty || rest.contains("/") ? nil : withoutDefaultPort(rest)
        }
        return nil
    }

    private static func withoutDefaultPort(_ authority: String) -> String {
        for port in [":443", ":80"] where authority.hasSuffix(port) { return String(authority.dropLast(port.count)) }
        return authority
    }

    /// The origins refused and logged, each once, and no more than 32: a
    /// page can't fill the log.
    @MainActor private static var logged: Set<String> = []

    @MainActor static func noteRefused(_ headers: [String: String]) {
        let origin = String((headers["origin"] ?? "").prefix(100))
        guard logged.count < 32, logged.insert(origin).inserted else { return }
        VisorServer.log("a web page of \(origin) was refused: not this server's address")
    }
}
