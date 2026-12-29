// A session's agent token is a JWT for its own session (`sub`), minted
// with the server's signing keys: one session's can't ask, or reach the
// passed-on MCP servers, as another's; a wrong, expired or archived
// session's token is refused; no agent's token is ever a REST credential.
// The tokens agents on the old host path held before JWTs are forgotten.

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

extension ServerTests {
@Suite @MainActor final class AgentTokenTests {
    private var server: VisorServer!

    init() async throws {
        TestPlatform.install()
        // Never the real archive: loading it ends the agents it lists.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-agent-token-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        // Never the real keychain. A build before 0.60 kept the shared
        // token, and 0.60 and 0.61 the sessions' random ones.
        VisorServer.secrets = MemorySecrets()
        VisorServer.secrets.set("agentToken", "shared-token-of-0.59")
        VisorServer.secrets.set("sessionAgentTokens", #"{"A":"random-a"}"#)
        server = VisorServer(port: ServerTestCase.freePort())
        server.password = "pw"
        server.sessions = [record("A", "One"), record("B", "Two")]
    }

    isolated deinit {
        server.stop()
    }

    private func record(_ id: String, _ title: String) -> SessionRecord {
        SessionRecord(info: SessionInfo(id: id, agent: .claude, cwd: "/tmp", title: title, created: 0),
                      process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: nil), entries: [])
    }

    private func ask(from caller: String, token: String, mode: String = "sessions") -> Envelope {
        var e = Envelope(type: "agent")
        e.token = token
        e.client = caller
        e.mode = mode
        e.id = "r1"
        return server.agentReply(e)
    }

    private func rest(_ bearer: String?, _ method: String = "GET", _ path: String = "/api/sessions", body: String = "") -> Int {
        let headers = bearer.map { ["authorization": "Bearer " + $0] } ?? [:]
        return server.route(HTTPRequest(method: method, path: path, headers: headers, body: body)).status
    }

    private func claims(_ token: String) throws -> AgentTokenClaims {
        try server.agentTokens.verify(token, as: .session).get()
    }

    @Test func aSessionsTokenIsAJWTForItsOwnSession() throws {
        let token = server.agentToken(for: "A")
        #expect(JWT.isShaped(token))
        let parts = try #require(JWT.parts(of: token))
        #expect(parts.header.alg == "HS256" && parts.header.typ == "JWT" && parts.header.kid == server.agentTokens.keys.currentKID)
        let said = try claims(token)
        #expect(said.iss == server.id && said.aud == "visor.session" && said.sub == "A" && said.agent == nil)
        #expect(said.scope == ["messages", "approvals", "mcp"])
        #expect(said.exp - said.iat == 24 * 3600, "a day")
        #expect(!said.jti.isEmpty)
        #expect(try claims(server.agentToken(for: "B")).sub == "B")
    }

    @Test func aSessionsTokenActsOnlyAsItsOwnSession() throws {
        let a = server.agentToken(for: "A")
        #expect(ask(from: "A", token: a).error == nil)
        #expect(ask(from: "B", token: a).error != nil, "A's token, asking as B")
        #expect(server.agentSession("B", presenting: a, for: .mcp) == nil, "nor B's passed-on MCP servers")
        #expect(server.agentSession("A", presenting: a, for: .mcp) != nil)
    }

    @Test func theOldHostPathsTokensAreForgottenAndTakenFromNoOne() {
        #expect(VisorServer.secrets.get("agentToken") == nil, "the shared token of 0.59 and earlier")
        #expect(VisorServer.secrets.get("sessionAgentTokens") == nil, "the random ones of 0.60 and 0.61")
        #expect(ask(from: "A", token: "shared-token-of-0.59").error != nil)
        #expect(ask(from: "A", token: "random-a").error != nil)
        #expect(rest("random-a") == 401)
    }

    @Test func aWrongTokenIsRefused() throws {
        let a = server.agentToken(for: "A")
        let pieces = a.split(separator: ".").map(String.init)
        // Its payload changed to B's, its signature kept: a forgery.
        let payload = try #require(JWT.data(base64URL: pieces[1]))
        var forged = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        forged["sub"] = "B"
        let forgedPayload = JWT.base64URL(try JSONSerialization.data(withJSONObject: forged))
        let wrong = [
            pieces[0] + "." + forgedPayload + "." + pieces[2],
            pieces[0] + "." + pieces[1] + "." + String(pieces[2].dropLast(2)),
            String(a.dropLast()), a + "x", "", "random-not-a-jwt",
            // Signed with a key of another server's, under this one's kid.
            try JWT.sign(try claims(a), key: Data(repeating: 7, count: 32), kid: server.agentTokens.keys.currentKID),
            // A kid this server never had.
            try JWT.sign(try claims(a), key: Data(repeating: 7, count: 32), kid: "0000000000000000"),
        ]
        for token in wrong {
            #expect(server.agentSession("A", presenting: token, for: .messages) == nil, Comment(rawValue: token))
            #expect(server.agentSession("B", presenting: token, for: .messages) == nil, Comment(rawValue: token))
        }
        #expect(server.agentTokens.verify(wrong[0], as: .session) == .failure(.badSignature))
        #expect(server.agentTokens.verify(wrong[7], as: .session) == .failure(.unknownKey))
        // Another issuer, with the same keys: refused.
        let elsewhere = AgentTokens(secrets: VisorServer.secrets, issuer: "another-server")
        #expect(server.agentSession("A", presenting: elsewhere.mint(.session, session: "A"), for: .messages) == nil)
        #expect(server.agentTokens.verify(elsewhere.mint(.session, session: "A"), as: .session) == .failure(.wrongIssuer))
        // A runner's agent's token for the same session: another audience.
        let runner = server.agentTokens.mint(.runnerAgent, session: "A", agent: "agent-1")
        #expect(server.agentSession("A", presenting: runner, for: .messages) == nil)
        #expect(server.agentTokens.verify(runner, as: .session) == .failure(.wrongAudience))
        // Expired.
        let old = server.agentTokens.mint(.session, session: "A", now: Date().addingTimeInterval(-25 * 3600))
        #expect(server.agentSession("A", presenting: old, for: .messages) == nil)
        #expect(server.agentTokens.verify(old, as: .session) == .failure(.expired))
        // Its scope, as minted, has no `job`.
        #expect(server.agentTokens.verify(a, as: .session, scope: .job) == .failure(.outOfScope))
    }

    @Test func anArchivedOrEndedSessionsTokenIsRefused() throws {
        let a = server.agentToken(for: "A")
        try #require(server.session("A")).info.archived = true
        #expect(server.agentSession("A", presenting: a, for: .messages) == nil)
        #expect(ask(from: "A", token: a).error != nil)

        let b = server.agentToken(for: "B")
        var end = Envelope(type: "end")
        end.session = "B"
        server.handle(end, from: authenticatedClient())
        #expect(server.session("B") == nil)
        #expect(server.agentSession("B", presenting: b, for: .messages) == nil)
    }

    /// Every REST route is an admin's: no agent's token is let in to any,
    /// a session's or a runner's agent's, live or expired, even where the
    /// server asks nothing.
    @Test func noAgentsTokenIsARESTCredential() throws {
        let routes: [(String, String, String)] = [
            ("GET", "/api/hello", ""), ("GET", "/api/search?q=x", ""), ("GET", "/api/sessions", ""), ("GET", "/api/folders", ""),
            ("POST", "/api/folders", #"{"path":"/tmp/x"}"#), ("GET", "/api/resumable?agent=claude", ""), ("GET", "/api/file?path=/tmp/x", ""),
            ("POST", "/api/file", "{}"), ("POST", "/api/relocate", "{}"), ("GET", "/api/code", ""), ("GET", "/api/codes", ""),
            ("GET", "/api/versions", ""), ("POST", "/api/relay", "{}"), ("POST", "/api/relay/deliver", "{}"),
            ("POST", "/api/relay/receipt", "{}"), ("POST", "/api/push/key", "{}"), ("POST", "/api/push/test", "{}"),
            ("POST", "/api/push", "{}"), ("POST", "/api/ssh/keys", "{}"), ("POST", "/api/restart", "{}"), ("GET", "/api/push-proxy", ""),
            ("PUT", "/api/push-proxy", #"{"url":""}"#), ("GET", "/api/mcp", ""), ("PUT", "/api/mcp", #"{"endpoints":[]}"#),
            ("POST", "/api/quit", ""), ("POST", "/api/sessions", "{}"), ("POST", "/api/jobs", "{}"), ("GET", "/api/runners/tokens", ""),
            ("POST", "/api/runners/tokens", #"{"runner":"r"}"#), ("DELETE", "/api/runners/tokens/r", ""), ("GET", "/api/admin-token", ""),
            ("POST", "/api/admin-token", ""), ("POST", "/api/admin-token/rotate", ""), ("GET", "/api/keys", ""),
            ("POST", "/api/keys/rotate", "{}"), ("DELETE", "/api/sessions/B", ""), ("POST", "/api/sessions/B/archive", "{}"),
            ("GET", "/api/sessions/B/state", ""), ("GET", "/api/sessions/B/commands", ""), ("GET", "/api/sessions/B/mail", ""),
            ("GET", "/api/backups", ""), ("POST", "/api/backups", "{}"), ("GET", "/api/account?agent=claude", ""),
            ("GET", "/api/container/programs", ""), ("POST", "/api/container/programs/claude/install", "{}"),
            ("POST", "/api/container/programs/claude/restart", ""),
        ]
        let keysBefore = server.agentTokens.keys.kids
        let agentTokens = [server.agentToken(for: "A"), server.agentToken(for: "B"),
                           server.agentTokens.mint(.runnerAgent, session: "A", agent: "agent-1"),
                           server.agentTokens.mint(.session, session: "A", now: Date().addingTimeInterval(-25 * 3600))]
        for asksNothing in [false, true] {
            server.settings.authentication = asksNothing ? "none" : "password"
            for (method, path, body) in routes {
                for token in agentTokens {
                    #expect(rest(token, method, path, body: body) == 401, "\(method) \(path)")
                }
            }
        }
        server.settings.authentication = "password"
        #expect(server.sessions.count == 2 && server.agentTokens.keys.kids == keysBefore && !server.hasAdminToken, "nothing done")
        let refused = server.route(HTTPRequest(method: "GET", path: "/api/sessions",
                                               headers: ["authorization": "Bearer " + agentTokens[0]], body: ""))
        #expect(refused.body.contains("never over REST"), Comment(rawValue: refused.body))
        #expect(rest("pw") == 200, "the password is")
    }

    @Test func rotatingTheKeysKeepsTheOldOnesTokensAndAnEmergencyRefusesThem() throws {
        let before = server.agentToken(for: "A")
        let oldKID = server.agentTokens.keys.currentKID
        server.rotateSigningKeys(dropPrevious: false)
        let newKID = server.agentTokens.keys.currentKID
        #expect(newKID != oldKID && server.agentTokens.keys.kids.sorted() == [oldKID, newKID].sorted())
        let rotated = server.agentToken(for: "A")
        #expect(JWT.parts(of: rotated)?.header.kid == newKID, "minted with the new key")
        #expect(server.agentSession("A", presenting: before, for: .messages) != nil, "the old key's tokens still good")

        server.rotateSigningKeys(dropPrevious: true)
        #expect(server.agentTokens.keys.kids == [server.agentTokens.keys.currentKID], "every other key dropped")
        #expect(server.agentSession("A", presenting: before, for: .messages) == nil)
        #expect(server.agentSession("A", presenting: rotated, for: .messages) == nil)
        #expect(server.agentSession("A", presenting: server.agentToken(for: "A"), for: .messages) != nil, "a fresh one's good")
    }

    /// agent-proxy's check of a container agent's token, made off the main
    /// actor before it waits on the server (AgentTokens.passThroughCheck,
    /// NCH's check of #536), follows the keys as they change: a rotation's
    /// previous key still verifies, an emergency's dropped one at once
    /// doesn't, and a new key's tokens pass the check made before it.
    @Test func thePassThroughsCheckFollowsTheKeys() async {
        let tokens = server.agentTokens
        let before = tokens.mint(.runnerAgent, session: "A", agent: "agent-1", scope: [.mcp])
        let check = server.passThroughTokenCheck
        #expect(await Task.detached { check(before) }.value)
        server.rotateSigningKeys(dropPrevious: false)
        #expect(await Task.detached { check(before) }.value, "the previous key still verifies")
        server.rotateSigningKeys(dropPrevious: true)
        #expect(await Task.detached { check(before) }.value == false, "dropped at once")
        let after = tokens.mint(.runnerAgent, session: "A", agent: "agent-1", scope: [.mcp])
        #expect(await Task.detached { check(after) }.value, "a new key's")
    }

    @Test func theKeysAreKeptAcrossALaunch() {
        let a = server.agentToken(for: "A")
        let next = VisorServer(port: ServerTestCase.freePort())
        defer { next.stop() }
        next.sessions = [record("A", "One")]
        #expect(next.agentSession("A", presenting: a, for: .messages) != nil, "a token outlives the server that minted it")
    }

    private func authenticatedClient() -> ClientConnection {
        let client = ClientConnection(stream: QuietStream())
        client.authenticated = true
        return client
    }
}
}

/// A client's connection that says nothing.
@MainActor
private final class QuietStream: ByteStream {
    func receive(_ chunk: @escaping @MainActor (Data?) -> Void) {}
    func send(_ data: Data, sent: (@MainActor () -> Void)?) { sent?() }
    func close() {}
}
