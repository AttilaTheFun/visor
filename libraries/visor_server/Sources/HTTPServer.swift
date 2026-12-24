// A small HTTP/1.1 server for the REST side of the protocol: one request
// per connection is all the clients need. JSON in and out, a bearer
// password, CORS for a page of the server's own address alone (BrowserOrigin; including
// Chrome's private-network preflight). Connections come to it from the one listener (FrontDoor)
// with the bytes that have arrived. Read and written here over the
// system's bytes.

import Foundation
import VisorSystem

@MainActor
public final class HTTPServer {
    /// Answers a request, now or later: a long poll holds its answer
    /// until there is something to say.
    private let handler: (HTTPRequest, @escaping @MainActor (HTTPResponse) -> Void) -> Void

    public init(handler: @escaping (HTTPRequest, @escaping @MainActor (HTTPResponse) -> Void) -> Void) {
        self.handler = handler
    }

    /// Serves one connection: the request, once whole, is answered and the
    /// connection closed.
    func serve(_ stream: any ByteStream, received: Data, trusted: Bool = false) {
        let exchange = Exchange()
        exchange.received = received
        let take: @MainActor (Data?) -> Void = { [weak self] chunk in
            guard let self, !exchange.answered else { return }
            if let chunk { exchange.received.append(chunk) } else if exchange.received.isEmpty { return stream.close() }
            guard var request = Self.parse(exchange.received) else {
                if chunk == nil { stream.close() }
                return
            }
            request.trusted = trusted
            request.peer = trusted ? nil : stream.remoteAddress
            exchange.answered = true
            // A page of another site: refused before anything is looked at
            // (never on the socket file, which no browser reaches).
            guard trusted || BrowserOrigin.admits(request.headers, peer: request.peer) else {
                BrowserOrigin.noteRefused(request.headers)
                return self.write(HTTPResponse(403, "{\"error\":\"this web page isn't Visor's\"}"), to: stream, origin: nil)
            }
            let origin = request.headers["origin"]
            if request.method == "OPTIONS" {
                self.write(HTTPResponse(204), to: stream, origin: origin)
            } else {
                self.handler(request) { [weak self] response in self?.write(response, to: stream, origin: origin) }
            }
        }
        // What has arrived may already be the whole request.
        take(Data())
        if !exchange.answered { stream.receive(take) }
    }

    /// Where the head of a request ends (the blank line's first byte), or
    /// nil while it is still arriving.
    nonisolated static func headerEnd(_ bytes: some Collection<UInt8>) -> Int? {
        let bytes = Array(bytes)
        guard bytes.count >= 4 else { return nil }
        for index in 0...(bytes.count - 4) where bytes[index] == 13 && bytes[index + 1] == 10 && bytes[index + 2] == 13 && bytes[index + 3] == 10 {
            return index
        }
        return nil
    }

    /// The header lines of a request's head (its first line skipped), by
    /// lower-cased name.
    nonisolated static func headers(_ head: String) -> [String: String] {
        var headers: [String: String] = [:]
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return headers
    }

    /// A complete request from the bytes so far, or nil while more is needed.
    /// Asked again as each piece arrives: nothing but the head is read
    /// until the body is all there (a large one — an app sent to a leased
    /// machine — arrives in thousands of pieces).
    nonisolated static func parse(_ data: Data) -> HTTPRequest? {
        guard let blank = data.range(of: Data([13, 10, 13, 10])) else { return nil }
        let head = String(decoding: data[data.startIndex..<blank.lowerBound], as: UTF8.self)
        let requestLine = (head.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        let headers = headers(head)
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard data.endIndex - blank.upperBound >= length else { return nil }
        let body = String(decoding: data[blank.upperBound..<(blank.upperBound + length)], as: UTF8.self)
        return HTTPRequest(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, body: body)
    }

    /// `origin`: the web page's address the answer is for, let in; nil for
    /// no browser, or one refused, whose page can't read the answer.
    private func write(_ response: HTTPResponse, to stream: any ByteStream, origin: String?) {
        let reason = [200: "OK", 202: "Accepted", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 409: "Conflict", 410: "Gone", 413: "Content Too Large", 429: "Too Many Requests",
                      500: "Internal Server Error", 503: "Service Unavailable"][response.status] ?? "OK"
        let body = Data(response.body.utf8)
        var head = "HTTP/1.1 \(response.status) \(reason)\r\n"
        head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (name, value) in response.headers.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        head += "Vary: Origin\r\n"
        if let origin {
            head += "Access-Control-Allow-Origin: \(origin)\r\nAccess-Control-Allow-Methods: GET, POST, DELETE, OPTIONS\r\n"
            head += "Access-Control-Allow-Headers: Authorization, Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\n"
            head += "Access-Control-Max-Age: 600\r\n"
        }
        head += "\r\n"
        stream.send(Data(head.utf8) + body) { stream.close() }
    }
}

/// One request's bytes as they arrive, and whether it has been answered.
@MainActor
private final class Exchange {
    var received = Data()
    var answered = false
}
