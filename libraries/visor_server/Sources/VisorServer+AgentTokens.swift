// What a native session's agent presents instead of the password: a JWT
// for `visor.session` whose `sub` is its session (AgentTokens), so one
// session's agent can't ask, or answer an approval, as another. The
// envelope's own `client` or `session` must be the token's `sub`, and the
// session must exist and not be archived. Never a REST credential: the
// REST side refuses every agent's token (VisorServer+Access).

import Foundation
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// A new token for the session's native agent: a JWT for
    /// `visor.session`, acting as `session` alone, for a day.
    func agentToken(for session: String) -> String {
        agentTokens.mint(.session, session: session)
    }

    /// What an agent's ask needs its token to allow: the passed-on MCP
    /// servers, or the sessions' messages.
    static func scope(of envelope: Envelope) -> AgentTokenScope {
        switch envelope.mode {
        case "mcp_tools", "mcp_call": .mcp
        default: .messages
        }
    }

    /// The session `id` names, when `token` is its agent's and allows
    /// `scope`: a JWT whose `sub` is `id`. Never an archived session.
    func agentSession(_ id: String?, presenting token: String?, for scope: AgentTokenScope) -> SessionRecord? {
        guard let id, let token, !token.isEmpty, let record = session(id), !record.info.archived else { return nil }
        guard JWT.isShaped(token), case .success(let claims) = agentTokens.verify(token, as: .session, scope: scope), claims.sub == id else {
            return nil
        }
        return record
    }

    /// Whether `token` is an agent's: a JWT of this server's (a session's
    /// or a runner's agent's, expired or not). What the REST side refuses
    /// as such.
    func isAgentToken(_ token: String?) -> Bool {
        guard let token, !token.isEmpty, JWT.isShaped(token) else { return false }
        return agentTokens.isAgentToken(token)
    }
}
