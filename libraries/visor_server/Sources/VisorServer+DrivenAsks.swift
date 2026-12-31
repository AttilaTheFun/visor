// What a driven session's agent asks of the other sessions, through its
// wrapper's MCP relay and this server's driver (VisorDriver's DrivenMCP):
// the asks a session's own MCP server makes here (VisorServer+AgentAsks),
// as that session. Its driver has already told it by its token (Job.token)
// which session it is, so it presents none of its own: the ask goes
// straight to the caller-based path (answerAgent(_:caller:reply:)). A
// runner's agent is never given a session token, which would be a REST
// credential (VisorServer+Access.swift).

import Foundation
import VisorProtocol

extension VisorServer {
    /// `fields` (an `agent` request's: `mode`, `session`, `server`, `text`,
    /// …) asked as the agent of the driven session `session`, `agent` (both
    /// as its token said, to the driver): the reply's text, or why there is
    /// none (`ok` false). Admin moves, mac_app and make_box go by
    /// `agent` too (answerAdminMove, answerAdminApp, answerMakeBox).
    package func answerDrivenAgent(_ session: String, agent: String? = nil, fields: [String: JSONValue]) async -> (ok: Bool, text: String) {
        guard let record = self.session(session), record.driven else {
            return (false, "This session's agent isn't one this server drives.")
        }
        if let mode = fields["mode"]?.string, Self.adminMoveModes.contains(mode) {
            return await answerAdminMove(mode, fields: fields, session: record.info.id, agent: agent)
        }
        if fields["mode"]?.string == "makeBox" { return await answerMakeBox(fields: fields, session: record.info.id, agent: agent) }
        if fields["mode"]?.string == "macApp" { return await answerAdminApp(fields: fields, session: record.info.id, agent: agent) }
        // A session that may administer Visor restarts more than the others do.
        if fields["mode"]?.string == "restartAgent", let asker = administrator(session: record.info.id, agent: agent) {
            return await answerAdminRestart(fields: fields, asker: asker)
        }
        if fields["mode"]?.string == "restartAgent", fields["allIdle"]?.bool == true { return (false, Self.notAnAdministrator) }
        if let mode = fields["mode"]?.string, ["manageSession", "toolServers", "visorSettings", "visorLogs"].contains(mode) {
            guard let asker = administrator(session: record.info.id, agent: agent) else {
                Self.log("admin: \(mode) asked by \(record.info.id)'s agent, which may not administer Visor: refused")
                return (false, Self.notAnAdministrator)
            }
            switch mode {
            case "manageSession": return answerManageSession(fields: fields, asker: asker)
            case "visorLogs": return await answerVisorLogs(fields: fields, asker: asker, agent: agent)
            case "toolServers": return await answerToolServers(fields: fields, asker: asker)
            default: return answerVisorSettings(fields: fields, asker: asker)
            }
        }
        // A message with a file, and taking one (VisorServer+MailFiles).
        if fields["mode"]?.string == "send", let file = fields["file"], !file.isNull {
            return await answerSendFile(fields: fields, caller: record)
        }
        if fields["mode"]?.string == "takeFile" { return await answerTakeFile(fields: fields, caller: record) }
        var message = fields
        message["type"] = .string("agent")
        message.removeValue(forKey: "token")
        message["client"] = .string(record.info.id)
        message["id"] = .string(UUID().uuidString.lowercased())
        guard let envelope = Envelope.decode(JSONValue.object(message).encoded()) else { return (false, "The ask couldn't be read.") }
        let once = DrivenAskReply()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            answerAgent(envelope, caller: record) { reply in
                if let error = reply.error, !error.isEmpty {
                    once.give((false, error))
                } else {
                    once.give((true, reply.text ?? ""))
                }
            }
        }
    }
}

/// An ask's reply, given once however often its answer comes.
@MainActor
private final class DrivenAskReply {
    var continuation: CheckedContinuation<(ok: Bool, text: String), Never>?

    func give(_ reply: (ok: Bool, text: String)) {
        continuation?.resume(returning: reply)
        continuation = nil
    }
}
