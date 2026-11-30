// Whether a call for an agent Visor started itself (in its Sessions
// container: ContainerRunner; on this computer under agent-wrapper:
// NativeWrappers) shows that agent's own token: a JWT of this server's for
// `visor.runner-agent`, naming the agent and its session, unexpired, and
// the session live.

import Foundation

extension AgentTokens {
    /// What a call for `agent`, which carries on `session`, showing
    /// `bearers` may do; `live` says whether a session is live (true),
    /// archived (false) or gone (nil).
    func access(ofAgent agent: String, session: String, bearers: [String], live: (String) -> Bool?, now: Date) -> DrivenAgentAccess {
        let shown = bearers.filter { !$0.isEmpty }
        guard !shown.isEmpty else { return .refused("The call shows no token (authorization: Bearer <AGENT_TOKEN>).") }
        var why = "That token isn't this agent's."
        var expired = false
        for bearer in shown where JWT.isShaped(bearer) {
            switch verify(bearer, as: .runnerAgent, agent: agent, scope: .job, now: now) {
            case .success(let claims):
                guard claims.sub == session else {
                    why = "That token is another session's."
                    continue
                }
                if live(claims.sub) != true { return .refused(AgentTokenRefusal.archived.message) }
                return .granted
            case .failure(.wrongAgent):
                why = "That token is another agent's."
            case .failure(.expired):
                expired = true
            case .failure(.malformed), .failure(.badSignature):
                break
            case .failure(let refusal):
                why = refusal.message
            }
        }
        return expired ? .expired : .refused(why)
    }
}
