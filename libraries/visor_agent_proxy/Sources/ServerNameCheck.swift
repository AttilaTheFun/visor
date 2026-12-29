// The one way agent-proxy opens TLS to a server: its certificate must be for
// the server's name (or, given by an IP address, for that address, which
// NIOSSL checks when it's told no name). Checked before anything is sent.

import NIOCore
import NIOSSL

enum ServerNameCheck {
    /// TLS to `host` (a name, or an IP address, in brackets or not).
    static func handler(context: NIOSSLContext, host: String) throws -> NIOSSLClientHandler {
        let address = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        if (try? SocketAddress(ipAddress: address, port: 0)) != nil { return try NIOSSLClientHandler(context: context, serverHostname: nil) }
        // After NIOSSL's own checks, and before what was written meanwhile goes out.
        return try NIOSSLClientHandler._makeSSLClientHandler(context: context, serverHostname: host) { certificate, channel in
            let names = certificate._subjectAlternativeNames().filter { $0.nameType == .dnsName }.map { String(decoding: $0.contents, as: UTF8.self) }
            guard isFor(host, names: names) else { return channel.eventLoop.makeFailedFuture(ServerNameError(host: host)) }
            return channel.eventLoop.makeSucceededVoidFuture()
        }
    }

    /// Whether one of a certificate's names is `host`: the same, or with `*`
    /// as its whole first label, for any one label there.
    static func isFor(_ host: String, names: [String]) -> Bool {
        let host = plain(host)
        guard !host.isEmpty else { return false }
        let rest = host.firstIndex(of: ".").map { host[$0...] }
        return names.contains { name in
            let name = plain(name)
            if name == host { return true }
            guard let rest, rest.startIndex > host.startIndex, name.hasPrefix("*.") else { return false }
            return name.dropFirst() == rest
        }
    }

    private static func plain(_ name: String) -> String {
        (name.hasSuffix(".") ? String(name.dropLast()) : name).lowercased()
    }
}
