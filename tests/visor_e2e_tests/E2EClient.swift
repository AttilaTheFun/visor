import Foundation
import VisorProtocol
import VisorServer
import VisorServerPOSIX
import VisorSocketFile

/// A client of the server as Visor.app is one: at its socket file, showing
/// the app's key, the live channel (SocketFileSocketService) logged in and
/// heard throughout, and the REST side (SocketFileHTTPService) for moves.
/// What it hears is kept: each session's turn states in order, and its
/// rows by id.
@MainActor
final class E2EClient {
    private let sockets: SocketFileSocketService
    private let http: SocketFileHTTPService
    private let address: String
    private var id: Int32 = -1
    private var listening: Task<Void, Never>?
    /// Each session's turn states, in words (TurnStateTests' `said`), as told.
    private(set) var turns: [String: [String]] = [:]
    /// The same, each with when it came: a turn's `turn` envelopes, and the
    /// state a subscription begins with (its `ephemeral`).
    private(set) var timeline: [String: [(at: ContinuousClock.Instant, said: String)]] = [:]
    /// Each session's rows, the latest of each id.
    private(set) var rows: [String: [String: TranscriptEntry]] = [:]
    /// The sessions as the server last listed them (`welcome`, `sessions`).
    private(set) var listed: [SessionInfo] = []
    /// Each session's failures (`failure`), in order.
    private(set) var failures: [String: [String]] = [:]
    /// Each session's sign-in page while a sign-in waits for its code
    /// (`ephemeral`'s `signIn`), nil once none waits.
    private(set) var signIns: [String: String?] = [:]
    /// Every envelope's type, in order: for a failure's message.
    private(set) var heard: [String] = []
    private(set) var closed: String?

    init(socket path: String, key: String) {
        address = SocketFileURL.address(socket: path)
        let headers: @Sendable () -> [String: String] = { [VisorServer.appKeyHeader: key] }
        sockets = SocketFileSocketService(connect: { await POSIXUnixSocket.connect($0) }, headers: headers)
        http = SocketFileHTTPService(connect: { await POSIXUnixSocket.connect($0) }, headers: headers)
    }

    /// Opens the channel and logs in (no password: the app's key).
    func connect() async throws {
        guard let url = ServerAddress(address)?.socket else { throw E2EFailure("no socket URL for \(address)") }
        id = sockets.open(url: url, headers: [:])
        guard try await sockets.next(id: id) == "open" else { throw E2EFailure("the channel didn't open") }
        sockets.send(id: id, text: Envelope.login(password: "", client: "visor-e2e").encoded())
        let welcome = try await sockets.next(id: id)
        guard welcome.hasPrefix("message "), let welcomed = Envelope.decode(String(welcome.dropFirst(8))), welcomed.type == "welcome" else {
            throw E2EFailure("not welcomed: \(welcome)")
        }
        listed = welcomed.sessions ?? []
        let socketID = id
        listening = Task { [weak self] in
            while let self {
                guard let event = try? await self.sockets.next(id: socketID) else { return }
                self.take(event)
            }
        }
    }

    func send(_ envelope: Envelope) { sockets.send(id: id, text: envelope.encoded()) }

    /// A REST call, as the app's client makes it: the answer's body.
    @discardableResult
    func post(_ path: String, _ body: Envelope) async throws -> String {
        do {
            return try await http.request(method: "POST", url: address + "/api" + path, body: body.encoded(), headers: [:])
        } catch {
            throw E2EFailure("POST \(path): \(http.status(of: error) ?? 0) \(http.body(of: error) ?? "\(error)")")
        }
    }

    func close() {
        listening?.cancel()
        sockets.disconnect(id: id)
    }

    private func take(_ event: String) {
        guard event.hasPrefix("message ") else {
            closed = event
            return
        }
        guard let envelope = Envelope.decode(String(event.dropFirst(8))) else { return }
        heard.append(envelope.type + (["failure", "error"].contains(envelope.type) ? ": " + (envelope.message ?? envelope.error ?? "") : ""))
        if envelope.type == "sessions", let sessions = envelope.sessions { listed = sessions }
        guard let session = envelope.session else { return }
        if envelope.type == "turn", let turn = envelope.turn { turns[session, default: []].append(Self.said(turn)) }
        if envelope.type == "failure", let message = envelope.message { failures[session, default: []].append(message) }
        if envelope.type == "ephemeral" { signIns[session] = .some(envelope.signIn) }
        if ["turn", "ephemeral"].contains(envelope.type), let turn = envelope.turn {
            timeline[session, default: []].append((ContinuousClock.now, Self.said(turn)))
        }
        for entry in (envelope.entries ?? []) + [envelope.entry].compactMap({ $0 }) { rows[session, default: [:]][entry.id] = entry }
    }

    /// The assistant's rows of `session` that say `text`.
    func replies(_ session: String, containing text: String) -> [TranscriptEntry] {
        (rows[session] ?? [:]).values.filter { $0.role == .assistant && $0.text.contains(text) }
    }

    /// A turn state in a few words: "thinking", "waiting tool:Bash: ls".
    static func said(_ turn: TurnState) -> String {
        if turn.compacting != nil { return "compacting" }
        guard turn.phase == .waiting else { return turn.phase.rawValue }
        return "waiting " + turn.waits.map { "\($0.kind.rawValue):\($0.label)" }.joined(separator: ", ")
    }
}
