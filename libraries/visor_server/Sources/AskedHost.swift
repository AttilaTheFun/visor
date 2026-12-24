// The name a request was made to, looked at only where the server asks
// nothing. A website can point a name of its own at this computer's address
// once its page is open (DNS rebinding): the browser then takes the server
// for that site, and sends it whatever the page likes, with that name in
// `Host`. So the name must be one no website can hold: an address, a name
// only a local network, a VPN or this computer gives, or one the owner set.
// Every request counts, with an `Origin` or without: such a page's own
// reads carry none.

import Foundation

enum AskedHost {
    /// Whether a request, or an upgrade, with these headers (names in lower
    /// case) was made to a name of this computer's. `own`: the addresses the
    /// owner set (URLs). One with no `Host` is no browser's. A front on this
    /// computer (`peer`) says the name it was asked at in `X-Forwarded-Host`:
    /// that one counts too.
    static func isOwn(_ headers: [String: String], peer: String?, own: [String]) -> Bool {
        var asked = [headers["host"] ?? ""]
        if ForwardedFor.isLoopback(peer), let forwarded = headers["x-forwarded-host"] {
            asked += forwarded.split(separator: ",").map(String.init)
        }
        let names = Set(own.compactMap { URLComponents(string: $0)?.host.map(name(of:)) })
        return asked.map(name(of:)).allSatisfy { $0.isEmpty || isAddress($0) || isLocal($0) || names.contains($0) }
    }

    /// The host of a `host[:port]`, in lower case, with no port, brackets or
    /// final dot.
    private static func name(of authority: String) -> String {
        var name = authority.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasPrefix("[") {
            name = String(name.dropFirst().prefix { $0 != "]" })
        } else if let colon = name.firstIndex(of: ":"), colon == name.lastIndex(of: ":") {
            name = String(name[..<colon])
        }
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }

    /// Whether it is an IP address: nothing is looked up for one.
    private static func isAddress(_ name: String) -> Bool {
        if name.contains(":") { return name.prefix { $0 != "%" }.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." } }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Whether no website can hold it: a name of one word, or one under a
    /// domain the public DNS never gives away.
    private static func isLocal(_ name: String) -> Bool {
        !name.contains(".") || localDomains.contains { name.hasSuffix($0) }
    }

    private static let localDomains = [".localhost", ".local", ".lan", ".internal", ".home.arpa", ".ts.net"]
}
