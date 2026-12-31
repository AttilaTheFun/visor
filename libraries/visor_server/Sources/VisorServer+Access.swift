// Who is let in: the password, and the tokens `hello` hands out, each
// compared whole (SecretToken); how many wrong ones an address may show
// (PasswordThrottle); and where the password is kept.

import ClaudeTranscript
import MessageCache
import Foundation
import VisorProtocol

extension VisorServer {
    /// The password as kept: the system's place for secrets; empty when
    /// none is, or when it can't be read, which is said (`unreadable`).
    static func keptPassword() -> (password: String, unreadable: String?) {
        switch secrets.lookup("password") {
        case .found(let password): (password, nil)
        case .absent: ("", nil)
        case .unreadable(let why): ("", why)
        }
    }

    /// Whether a request may be answered: it came on a trusted connection
    /// (the socket file, through SSH as this user); the server asks nothing
    /// and the front it sits behind (if it was told of one) vouches for it;
    /// or the bearer is the password, a token `hello` issued, or the admin
    /// token (AdminToken). Not while the address it came from is locked
    /// out for wrong passwords (PasswordThrottle): then nothing it shows is
    /// looked at.
    ///
    /// Never an agent's token, a session's or a runner's agent's: those act
    /// as their own session over the socket's `agent` and
    /// `approval_request` (and a runner's agent over its driver stream),
    /// never over REST, whose every route is an admin's (VisorServer+REST:
    /// none is a session's own). The tools an agent runs that need the
    /// admin side (a deploy, a restart, a backup: docs/DEVELOPMENT.md) take
    /// the admin token from $VISOR_ADMIN_TOKEN, which Visor never gives an
    /// agent.
    func authorized(_ request: HTTPRequest) -> Bool {
        if trusts(socketFile: request.trusted, headers: request.headers) { return true }
        // An agent's token is refused even where nothing is asked.
        if isAgentToken(request.authorization) { return false }
        if asksNothing(of: request.headers, peer: request.peer) { return true }
        guard takesPassword(from: request.headers) else { return false }
        guard let bearer = request.authorization, !bearer.isEmpty else { return false }
        guard passwordThrottle.retryAfter(request.clientAddress) == nil, admits(bearer) else { return false }
        passwordThrottle.succeeded(request.clientAddress)
        return true
    }

    /// Whether a request or an upgrade (its headers, names in lower case;
    /// `peer`, where it came from) is let in for nothing: the server asks
    /// nothing, and the front vouches for it, or, with none, it was made to a
    /// name of this computer's (AskedHost). One made to another name is
    /// asked for the password, as if the server asked; so is one from the
    /// published web client's site, front or none (BrowserOrigin.webClient).
    func asksNothing(of headers: [String: String], peer: String?) -> Bool {
        guard settings.asksNothing, !BrowserOrigin.isWebClient(headers) else { return false }
        if let front { return front.admits(headers) }
        return AskedHost.isOwn(headers, peer: peer, own: [settings.publicAddress] + settings.frontPaths)
    }

    /// Whether a password is looked at in a request with these headers that
    /// isn't let in for nothing: always, but behind a front that vouches for
    /// its own, whose word alone counts there; and there too from the
    /// published web client's site, which no front's word lets in.
    func takesPassword(from headers: [String: String]) -> Bool {
        !settings.asksNothing || front == nil || BrowserOrigin.isWebClient(headers)
    }

    /// What a request made to a name the server doesn't know is told.
    static let unknownName = "This computer asks for no password only at its own addresses, and doesn't know this name. "
        + "Use its IP address, or set the name in its settings (visor-server address <url>)."

    /// Whether `secret` is the password, a token `hello` issued, or the
    /// admin token: each compared in a time that doesn't say how much of
    /// it matched.
    func admits(_ secret: String?) -> Bool {
        SecretToken.same(secret, password) || SecretToken.any(tokens, is: secret) || adminToken.admits(secret)
    }

    /// A wrong password (or token) from `address`, counted: the one that
    /// locks the address out is logged, by the address alone.
    func wrongPassword(from address: String?) {
        guard passwordThrottle.failed(address), let address else { return }
        Self.log("\(address) is locked out for \(Int(PasswordThrottle.lockout / 60)) minutes: "
            + "\(PasswordThrottle.allowed) wrong passwords within \(Int(PasswordThrottle.window)) seconds")
    }

    /// What an address locked out for wrong passwords is told, with the
    /// seconds until it may try again.
    static func lockedOut(retryAfter seconds: Int) -> String {
        "Too many wrong passwords from this address: try again in \(seconds) seconds."
    }

    /// Whether a connection on the socket file is let in as this user,
    /// without a password: while SSH clients are (`sshEnabled`), and always
    /// for Visor.app on this computer (`isOwnApp`). One on the port never is.
    func trusts(socketFile: Bool, headers: [String: String]) -> Bool {
        socketFile && (settings.sshEnabled || isOwnApp(socketFile: socketFile, headers: headers))
    }

    /// Whether a connection is Visor.app's own, on this computer: on the
    /// socket file, showing the app key (`appKey`), which the keychain
    /// gives Visor's processes alone. Its menu's calls are taken from it
    /// alone: the admin token reset without it, an emergency rotation of
    /// the signing keys; and, with SSH clients off, every call of its own.
    ///
    /// A call there that doesn't show it has the key asked again
    /// (`appKeyAskedAgain`, at most every `appKeyAskInterval`): a key
    /// another process of Visor's kept since is taken, and with none kept
    /// this one is kept again, for the app's next call (AppKeyKeeper).
    func isOwnApp(socketFile: Bool, headers: [String: String]) -> Bool {
        guard socketFile, appKey != nil else { return false }
        if SecretToken.same(headers[Self.appKeyHeader], appKey) { return true }
        guard let askAgain = appKeyAskedAgain,
              appKeyLastAsked.map({ Date().timeIntervalSince($0) >= Self.appKeyAskInterval }) ?? true else { return false }
        appKeyLastAsked = Date()
        guard let kept = askAgain(appKey) else { return false }
        appKey = kept
        return SecretToken.same(headers[Self.appKeyHeader], appKey)
    }

    /// How often, at most, the app key is asked again: seconds.
    nonisolated static let appKeyAskInterval: TimeInterval = 5

    func isOwnApp(_ request: HTTPRequest) -> Bool { isOwnApp(socketFile: request.trusted, headers: request.headers) }

    /// The header the app key is shown in (lower-cased, as headers are read).
    nonisolated public static let appKeyHeader = "x-visor-app-key"

    /// The answer to a request that is not let in: it wants the password.
    /// It says whose computer this is (its id, as `hello` does), so a
    /// client that reached it at another computer's path knows the path
    /// is wrong rather than taking it for that computer asking. An agent's
    /// token is told it is not a REST credential. A wrong bearer is counted
    /// against its address; one locked out is answered 429, with
    /// `Retry-After`.
    func refusal(_ request: HTTPRequest) -> HTTPResponse {
        if !request.trusted, isAgentToken(request.authorization) {
            return HTTPResponse(401, Envelope.error(Self.agentTokenRefusedOverREST).encoded())
        }
        if let wait = passwordThrottle.retryAfter(request.clientAddress) {
            var response = HTTPResponse(429, Envelope.error(Self.lockedOut(retryAfter: wait)).encoded())
            response.headers["Retry-After"] = "\(wait)"
            return response
        }
        if takesPassword(from: request.headers), let bearer = request.authorization, !bearer.isEmpty { wrongPassword(from: request.clientAddress) }
        if settings.asksNothing, front == nil, !BrowserOrigin.isWebClient(request.headers) { return HTTPResponse(403, Envelope.error(Self.unknownName).encoded()) }
        return HTTPResponse(401, "{\"error\":\"wrong password\",\"id\":\"\(id)\"}")
    }

    /// What an agent's token shown to the REST side is told.
    static let agentTokenRefusedOverREST = "A session's token acts as its own session over Visor's socket, never over REST: "
        + "the REST side takes the password, or the admin token ($VISOR_ADMIN_TOKEN)."

    /// A token for the socket's login, for a client that `hello` let in;
    /// `byAdmin`, for one the admin token let in (or a token of these),
    /// which goes when the admin token is rotated or reset; `byOwner`, for
    /// one that counts as the owner (isOwner), and so does this token.
    func issueToken(byAdmin: Bool = false, byOwner: Bool = false) -> String {
        let token = UUID().uuidString.lowercased()
        tokens.append(token)
        if byAdmin { adminHelloTokens.insert(token) }
        if byOwner { ownerHelloTokens.insert(token) }
        if tokens.count > 512 {
            for old in tokens.prefix(tokens.count - 512) {
                adminHelloTokens.remove(old)
                ownerHelloTokens.remove(old)
            }
            tokens.removeFirst(tokens.count - 512)
        }
        return token
    }

    /// Whether `bearer` is the admin token, or a `hello` token handed out
    /// to it.
    func isAdminBearer(_ bearer: String?) -> Bool {
        adminToken.admits(bearer) || SecretToken.any(adminHelloTokens, is: bearer)
    }

    /// The `hello` tokens the admin token led to, gone (the admin token
    /// was rotated or reset): the old admin token's holder keeps nothing.
    func forgetAdminHelloTokens() {
        guard !adminHelloTokens.isEmpty else { return }
        tokens.removeAll { adminHelloTokens.contains($0) }
        Self.log("admin token replaced: the \(adminHelloTokens.count) hello token(s) handed out to it are gone")
        adminHelloTokens = []
    }

    /// The password was changed: whoever signed in with the one before is
    /// signed out, now. Every `hello` token goes (the admin token's holder
    /// asks for another), and the live channels opened with the password or
    /// such a token are closed; their clients ask for the new password. Kept:
    /// clients on the socket file, those a front vouches for, and one that
    /// showed the admin token itself. No agent signs in here, so sessions go
    /// on as they are.
    func endPasswordSignIns() {
        passwordChanges += 1
        tokens = []
        adminHelloTokens = []
        ownerHelloTokens = []
        let ended = connections.values.filter(\.signedInByPassword)
        for client in ended {
            // What it said just before isn't taken either.
            client.authenticated = false
            client.onMessage = nil
            client.close()
        }
        Self.log("the password changed: \(ended.count) client\(ended.count == 1 ? "" : "s") signed out")
    }

    /// `respond`, for a request that may be held (a poll): when the password
    /// has changed since it came, it's answered only if its bearer still
    /// lets it in.
    func answeringOnlyIfStillIn(_ request: HTTPRequest, _ respond: @escaping (HTTPResponse) -> Void) -> (HTTPResponse) -> Void {
        guard request.method == "GET" else { return respond }
        let changes = passwordChanges
        return { [weak self] response in
            guard let self, self.passwordChanges != changes, !self.authorized(request) else { return respond(response) }
            respond(HTTPResponse(401, "{\"error\":\"wrong password\",\"id\":\"\(self.id)\"}"))
        }
    }

    /// Four short words, easy to type on a phone.
    public static func generatePassword() -> String {
        let words = ["amber", "birch", "cedar", "delta", "ember", "fjord", "grove", "heron", "iris", "jade", "kelp", "lumen", "maple", "north", "ocean", "pearl", "quill", "river", "stone", "tidal", "umber", "vale", "wren", "zephyr"]
        return (0..<4).map { _ in words.randomElement()! }.joined(separator: "-")
    }
}
