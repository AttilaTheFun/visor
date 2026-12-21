// The Claude credentials of the Sessions container's agents (docs/containers.md,
// "Claude's credential"): `claude setup-token` tokens, pasted into Settings ›
// Sessions Container and kept as agent-proxy's secrets, each under a name
// (ClaudeAccounts: `agent-proxy/claude/oauth-token/<name>`; `default`'s is the
// legacy `agent-proxy/claude/oauth-token`), which the Anthropic interceptor
// attaches to each request to api.anthropic.com (within a minute of its
// being set, without a restart): the active one, or the next when it's at
// its limit. The containers never see one: their agents have a placeholder
// (`CLAUDE_CODE_OAUTH_TOKEN=visor-agent-proxy`) the proxy replaces.
//
// - `POST /api/container/claude {name, token}` (or `{text}`, the token, for
//   `default`, as before 0.73): kept, once the name is one (ClaudeAccounts.isName)
//   and the token's shape a setup-token's (`sk-ant-oat…`), else refused,
//   saying so;
// - `DELETE /api/container/claude/<name>` (or `{name}`; none: `default`):
//   removed;
// - `POST /api/container/claude/settings {active, failover}`: the account
//   preferred (one kept), and whether agent-proxy goes on with the next at a
//   limit (on by default).
//
// Each an admin's, as every REST route is, and each answered with how the
// container stands: `claudeCredential` (whether any is kept),
// `claudeAccounts` (each one's name, whether it's active and in use, and how
// it stands, as agent-proxy reports: ClaudeAccountsReport) and
// `claudeFailover`. A token is never answered, logged, or kept anywhere but
// the server's secrets.

import Foundation
import VisorProtocol

extension VisorServer {
    /// Where the legacy (`default`) credential is kept with the server's secrets.
    nonisolated static var claudeCredentialKey: String { AgentProxySettings.secretKey(AgentProxySettings.claudeTokenName) }

    /// Where `name`'s token is kept with the server's secrets.
    nonisolated static func claudeCredentialKey(_ name: String) -> String {
        AgentProxySettings.secretKey(ClaudeAccounts.tokenName(name))
    }

    /// Where agent-proxy says how the accounts stand.
    static var claudeReportURL: URL { ClaudeAccountsReport.file(in: settingsURL.deletingLastPathComponent()) }

    /// Whether `name`'s token is kept.
    func hasClaudeToken(_ name: String) -> Bool {
        if case .found(let value) = Self.secrets.lookup(Self.claudeCredentialKey(name)) {
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    /// The accounts kept, in their order (each with its token kept).
    var claudeAccountNames: [String] {
        ClaudeAccounts.kept(in: Self.secrets).listed(hasDefault: hasClaudeToken(ClaudeAccounts.defaultName)).filter(hasClaudeToken)
    }

    /// Whether agent-proxy keeps a Claude credential now.
    var hasClaudeCredential: Bool { !claudeAccountNames.isEmpty }

    /// Each account as `GET /api/container` says, and the failover setting.
    var claudeAccountStatuses: (accounts: [ClaudeAccountStatus], failover: Bool) {
        let accounts = ClaudeAccounts.kept(in: Self.secrets)
        let names = claudeAccountNames
        let active = accounts.active.flatMap { names.contains($0) ? $0 : nil } ?? names.first
        let report = ClaudeAccountsReport.read(at: Self.claudeReportURL)
        let statuses = names.map { name in
            let mark = report.mark(name)
            let state: ClaudeAccountStatus.State = switch mark?.state {
            case .limited: .limited
            case .failing: .failing
            case nil: .ok
            }
            return ClaudeAccountStatus(name: name, active: name == active, inUse: report.using == name, state: state, until: mark?.until)
        }
        return (statuses, accounts.failover != false)
    }

    /// `/api/container/claude…`: `rest`, what follows it.
    func routeClaudeCredential(_ request: HTTPRequest, rest: [String], respond: @escaping (HTTPResponse) -> Void) {
        let body = parseJSON(request.body) ?? .null
        let problem: (status: Int, message: String)? = switch (request.method, rest.count) {
        case ("POST", 0): keepClaudeToken(body)
        case ("DELETE", 0): removeClaudeAccount(body["name"].string ?? ClaudeAccounts.defaultName)
        case ("DELETE", 1): removeClaudeAccount(rest[0])
        case ("POST", 1) where rest[0] == "settings": chooseClaudeAccount(body)
        default: (404, "not found")
        }
        if let problem { return respond(HTTPResponse(problem.status, Envelope.error(problem.message).encoded())) }
        Task {
            let status = await containerStatus { await $0.status() }
            respond(.json(status.json.encoded()))
        }
    }

    /// `{name, token}` (or `{text}`) kept; why not, else.
    private func keepClaudeToken(_ body: JSONValue) -> (status: Int, message: String)? {
        let name = (body["name"].string ?? ClaudeAccounts.defaultName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClaudeAccounts.isName(name) else {
            return (400, ClaudeCredential.nameProblem)
        }
        let token = (body["token"].string ?? body["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = ClaudeCredential.problem(token) { return (400, problem) }
        Self.secrets.set(Self.claudeCredentialKey(name), token)
        guard hasClaudeToken(name) else { return (500, "The Claude credential couldn't be kept with this computer's secrets.") }
        var accounts = ClaudeAccounts.kept(in: Self.secrets)
        if name != ClaudeAccounts.defaultName, !accounts.names.contains(name) {
            accounts.names.append(name)
            accounts.keep(in: Self.secrets)
        }
        forgetClaudeMark(name)
        Self.log("the Sessions container's Claude account \(name) set: agent-proxy takes it within a minute")
        return nil
    }

    /// `name` removed; why not, else.
    private func removeClaudeAccount(_ name: String) -> (status: Int, message: String)? {
        guard ClaudeAccounts.isName(name) else { return (400, "No Claude account is named that.") }
        Self.secrets.set(Self.claudeCredentialKey(name), nil)
        var accounts = ClaudeAccounts.kept(in: Self.secrets)
        let before = accounts
        accounts.names.removeAll { $0 == name }
        if accounts.active == name { accounts.active = nil }
        if accounts != before { accounts.keep(in: Self.secrets) }
        forgetClaudeMark(name)
        Self.log("the Sessions container's Claude account \(name) removed")
        return nil
    }

    /// `{active, failover}` kept; why not, else.
    private func chooseClaudeAccount(_ body: JSONValue) -> (status: Int, message: String)? {
        var accounts = ClaudeAccounts.kept(in: Self.secrets)
        if let active = body["active"].string {
            guard claudeAccountNames.contains(active) else { return (400, "No Claude account is named \(active).") }
            accounts.active = active
        }
        if let failover = body["failover"].bool { accounts.failover = failover }
        accounts.keep(in: Self.secrets)
        Self.log("the Sessions container's Claude accounts: \(accounts.active.map { "\($0) active" } ?? "the first active"), "
            + "failover \(accounts.failover == false ? "off" : "on"): agent-proxy takes it within a minute")
        return nil
    }

    /// `name`'s mark dropped from agent-proxy's report: a new token starts
    /// clear (agent-proxy drops its own when the token it's for changes).
    private func forgetClaudeMark(_ name: String) {
        var report = ClaudeAccountsReport.read(at: Self.claudeReportURL)
        guard report.marks[name] != nil else { return }
        report.marks[name] = nil
        report.write(to: Self.claudeReportURL)
    }

    /// The environment of Claude Code in the container, its agents' and the
    /// server's own `claude -p` there: its Claude folder on Sessions
    /// (`<sessions>/.claude`); until the container is `signedIn` by itself
    /// (VisorServer+ContainerSignedIn), the credential's placeholder, which
    /// agent-proxy replaces (signed in, Claude Code sends its own bearer,
    /// which agent-proxy passes on as it came); gh's placeholder token, which agent-proxy's
    /// GitHub gate takes off (and sends its own token in its place, or none
    /// for a read when none is configured), and agent-proxy's authorities
    /// for Node's TLS (the engine's ContainerEngine.authoritiesInGuest; the
    /// system's trust has them too). With `git`, git's author and committer
    /// (VisorServer+ContainerGitIdentity): the agents' alone.
    nonisolated static func containerClaudeEnvironment(sessions: String, git: ContainerGitIdentity? = nil,
                                                       signedIn: Bool = false) -> [String: String] {
        var environment = ["CLAUDE_CONFIG_DIR": sessions + "/.claude",
                           "GH_TOKEN": containerGitHubPlaceholder,
                           "NODE_EXTRA_CA_CERTS": containerAuthoritiesInGuest]
        if !signedIn { environment["CLAUDE_CODE_OAUTH_TOKEN"] = ClaudeCredential.placeholder }
        return environment.merging(git?.environment ?? [:]) { kept, _ in kept }
    }

    /// gh's token in the container: a placeholder, never a credential, so
    /// that gh sends its requests at all (without one it asks to log in).
    /// agent-proxy's GitHub gate takes off whatever authorization comes.
    nonisolated static let containerGitHubPlaceholder = "visor-agent-proxy"

    /// agent-proxy's authorities' certificates in the container, one file
    /// (ContainerEngine.authoritiesInGuest, which carries them in).
    nonisolated static let containerAuthoritiesInGuest = "/opt/visor/trust/agent-proxy-ca.pem"

    /// What `/login` in a session placed in the admin container is told:
    /// it has no sign-in of its own yet.
    nonisolated static let adminSignIn = "This session runs in the admin container, which has no sign-in of its own yet: "
        + "/login works in sessions on this computer and in the Sessions container."
}
