// "May administer Visor" (docs/containers.md, "Sessions that administer
// Visor"): a switch on a session's placement in the admin container, off for
// every one until the owner turns it on, and gone with the placement. With
// it the session's agent restarts idle agents and changes other sessions'
// names, models and archived state (VisorServer+AdminTools). The owner's
// alone: no tool sets it, and the admin token, which an agent on this
// computer may hold, doesn't either.
//
// Agents in one container run as the same user, and one can read another's
// files and its token: the switch keeps an agent from doing by mistake what
// it wasn't given, and is no wall between them.

import Foundation
import VisorProtocol

extension VisorServer {
    /// The session `agent` is, if it may administer Visor now: an admin
    /// session (adminMover) whose placement has the switch on. Asked at
    /// every call.
    func administrator(session: String, agent: String?) -> SessionRecord? {
        guard let agent, let record = adminMover(session: session, agent: agent),
              adminPlacements.active(for: session)?.mayAdminister == true else { return nil }
        return record
    }

    /// What any other agent is told.
    static let notAnAdministrator = "Only a session in Visor's admin container that the computer's owner lets administer Visor can do this: "
        + "the owner turns that on in Visor, under Admin Sessions."

    /// Whether `agent` of `session` is offered the tools.
    package func mayAdminister(session: String, agent: String) -> Bool { administrator(session: session, agent: agent) != nil }

    /// The switch on `id`'s placement set by `who`, the owner; refused for
    /// a session that isn't in the admin container.
    func setMayAdminister(_ on: Bool, session id: String, by who: String) -> Result<AdminPlacement, AgentJobRefusal> {
        guard var placement = adminPlacements.active(for: id) else {
            return .failure(AgentJobRefusal("That session isn't in the admin container: only one that is may administer Visor."))
        }
        guard (placement.mayAdminister == true) != on else { return .success(placement) }
        placement.mayAdminister = on ? true : nil
        adminPlacements.keep(placement)
        auditAdmin(.administers, placement, by: who, detail: on ? "on" : "off")
        Self.log("admin: \(placement.title) (\(id)) \(on ? "may administer Visor now" : "may no longer administer Visor"), by \(who)")
        adminPlacementChanged(id)
        if let record = session(id) {
            tellAdmin(record, on ? "The owner lets this session administer Visor now: restart_agent for any idle agent, "
                + "manage_session, tool_servers, visor_settings and visor_logs. "
                + "You see the tools once your agent has started again. Each change is in the admin trail."
                : "The owner no longer lets this session administer Visor.")
        }
        return .success(placement)
    }

    /// `POST /api/sessions/<id>/mayAdminister {"on": true}`: the placement.
    func restMayAdminister(_ call: RESTCall) -> HTTPResponse {
        guard isOwner(call.request) else {
            return HTTPResponse(403, Envelope.error("Only the computer's owner lets a session administer Visor, in Visor signed in with the "
                + "password or on the computer itself: not the admin token, an agent or a tool.").encoded())
        }
        guard let on = parseJSON(call.request.body)?["on"].bool else { return HTTPResponse(400, Envelope.error("`on` is true or false.").encoded()) }
        switch setMayAdminister(on, session: call.parts[1], by: adminCaller(call.request)) {
        case .success(let placement): return .json(placement.json.encoded())
        case .failure(let refusal): return HTTPResponse(400, Envelope.error(refusal.reason).encoded())
        }
    }

    /// Whether a call that is let in is the owner's own: this computer's
    /// Visor, a client signed in with the password or with a `hello` token
    /// the owner's own sign-in led to, or one the front vouches for. Never
    /// the admin token's, another program at the socket file, nor one let in
    /// for nothing, whatever token it was given.
    func isOwner(_ request: HTTPRequest) -> Bool {
        if isOwnApp(request) { return true }
        guard !isAgentToken(request.authorization), !isAdminBearer(request.authorization) else { return false }
        // The password shows it as well at the socket file, where it isn't asked for.
        if request.trusted || takesPassword(from: request.headers), let bearer = request.authorization, !bearer.isEmpty,
           SecretToken.same(bearer, password) || SecretToken.any(ownerHelloTokens, is: bearer) { return true }
        return !request.trusted && front?.admits(request.headers) == true
    }
}
