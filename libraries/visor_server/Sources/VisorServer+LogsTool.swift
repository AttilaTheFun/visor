// visor_logs, for a session that may administer Visor
// (VisorServer+Administering): Visor's own logs (ServerLogs), read here and
// given as text, cleared of secrets (LogFilter) before anything is looked for
// in them. It changes nothing. Each call is in the trail: which log and which
// times, never what was looked for.

import Foundation
import VisorProtocol
import VisorSystem

extension VisorServer {
    nonisolated static let logsArePrivate = "Visor's logs hold private names, hosts and folders: nothing from them goes into a public place."

    func answerVisorLogs(fields: [String: JSONValue], asker: SessionRecord, agent: String?) async -> (ok: Bool, text: String) {
        let name = fields["log"]?.string ?? ""
        let given = Self.logAsk(fields)
        let times: String = {
            guard case .success(let ask) = given else { return "" }
            return (ask.since.map { ", since \($0)Z" } ?? "") + (ask.until.map { ", until \($0)Z" } ?? "")
        }()
        var answer = await visorLogs(name, given)
        // The switch may have been turned off, or the session moved out, while it read.
        if answer.ok, administrator(session: asker.info.id, agent: agent) == nil { answer = (false, Self.notAnAdministrator) }
        // A name no log has is the agent's own text: not kept.
        let known = name.isEmpty ? "which there are" : answer.ok ? name : "a log"
        auditTool("visor_logs", (answer.ok, known + times), by: asker)
        return answer
    }

    private func visorLogs(_ name: String, _ given: Result<LogReader.Ask, AgentJobRefusal>) async -> (ok: Bool, text: String) {
        guard let logs = ServerPlatform.current.logs else { return (false, "This server keeps no logs that Visor can read here.") }
        let ask: LogReader.Ask
        switch given {
        case .success(let read): ask = read
        case .failure(let refused): return (false, refused.reason)
        }
        let settings = settings, store = Self.secrets, inUse = secretsInUse, ids = Set(sessions.flatMap { [$0.info.id] + $0.info.subagents.map(\.id) })
        // Off the main actor: the keychain and the files may take a while.
        return await Task.detached {
            let present = logs.present
            guard !name.isEmpty else {
                return (true, present.isEmpty ? "There are no logs yet." : "Give one as `log`: " + present.map(\.name).joined(separator: ", ") + ".")
            }
            guard let log = present.first(where: { $0.name == name }) else { return (false, "There is no such log: without `log`, the answer lists them.") }
            do {
                let filter = LogFilter(secrets: try LogSecrets.values(settings: settings, store: store, logs: logs, inUse: inUse), ids: ids)
                return (true, Self.logText(name, try LogReader(filter: filter).read(log.files, ask), ask))
            } catch let error as LogSecrets.Unreadable {
                return (false, "No log can be given now: it couldn't be cleared of Visor's secrets, as one of them (\(error.name)) can't be read. Try again later.")
            } catch {
                return (false, "That log can't be read now.")
            }
        }.value
    }

    /// What was asked, or why it can't be.
    nonisolated static func logAsk(_ fields: [String: JSONValue]) -> Result<LogReader.Ask, AgentJobRefusal> {
        var ask = LogReader.Ask()
        for (field, path) in [("since", \LogReader.Ask.since), ("until", \.until)] {
            guard let given = fields[field], !given.isNull else { continue }
            guard let date = given.string.flatMap(wakeDate) else {
                return .failure(AgentJobRefusal("`\(field)` is a time in ISO 8601 with its zone, as 2026-12-31T08:00:00Z."))
            }
            ask[keyPath: path] = LogTime.text(date)
        }
        if let search = fields["search"], !search.isNull {
            guard let text = search.string, !text.isEmpty, text.utf8.count <= 200 else { return .failure(AgentJobRefusal("`search` is a text of at most 200 characters.")) }
            ask.search = text
        }
        if let lines = fields["lines"], !lines.isNull {
            guard let count = lines.double, count >= 1, count <= Double(LogReader.mostLines) else {
                return .failure(AgentJobRefusal("`lines` is 1 to \(LogReader.mostLines)."))
            }
            ask.lines = Int(count)
        }
        return .success(ask)
    }

    nonisolated static func logText(_ name: String, _ found: LogReader.Found, _ ask: LogReader.Ask) -> String {
        var head = found.lines.isEmpty ? "\(name): no line" : "\(name): \(found.lines.count) line\(found.lines.count == 1 ? "" : "s")"
        if let first = found.first, let last = found.last { head += ", \(first)Z to \(last)Z" }
        head += "."
        if found.untimed { head += " Its lines don't say when they were written, so `since` and `until` weren't used." }
        if found.more { head += " There may be older ones" + (found.back.map { ": give `until` \($0)Z to look further back." } ?? ".") }
        return ([head, "\(LogFilter.taken) stands for a secret, or what may be one. " + logsArePrivate, ""] + found.lines).joined(separator: "\n")
    }
}
