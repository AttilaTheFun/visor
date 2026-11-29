import Foundation
import VisorProtocol
import VisorSystem

/// What a line of Claude Code's output says, as far as the server cares:
/// read off the main actor, so a long line (a tool's whole result) costs
/// it nothing.
enum ClaudeOutput: Sendable, Equatable {
    struct Tool: Sendable, Equatable {
        let id: String?
        let name: String
        let label: String
        let tasks: [TaskItem]?
    }

    case commands([SlashCommand])
    /// The run began: its session id, the model it runs, where its key
    /// came from ("none": a subscription's login) and the permission mode
    /// it started in.
    case began(session: String?, model: String?, keySource: String?, mode: String?)
    /// A new assistant message is starting to stream.
    case messageStarted(id: String?)
    case text(String)
    /// A block of the message began: thinking, or something else.
    case blockStarted(thinking: Bool)
    /// A whole assistant message: its model, the tokens its request
    /// carried, the tools it calls.
    case assistant(model: String?, tokens: Int, tools: [Tool])
    case toolResults([String])
    /// The turn ended; with what went wrong, if it failed, and the run's
    /// usage so far.
    case result(failure: String?, spent: SessionUsage?)
    /// The account's windows and budgets: a subscription's rate limits,
    /// or the openrouter CLI's key and credits.
    case limits([UsageLimit])
    /// What runs in the background, whole, whenever it changes: a command
    /// run in the background, a monitor, an agent — each by its id, kind
    /// and description — until the list is empty again.
    case background([StatusItem])
    /// The answer to a control request of ours, by its id: what it said
    /// (a side question's answer), or why it would not.
    case controlResponse(id: String, answer: String?, error: String?)
    /// A subagent said something (a message of its own, by the Agent call
    /// it works for): not the session's thread, its status or its context.
    case subagentWork(toolUseID: String)
    /// A compaction finished (`compact_boundary`): the context it began
    /// from, and what it holds now when the line says (`post_tokens`), in
    /// tokens.
    case compacted(before: Int, after: Int?)

    static func parse(_ line: String) -> [ClaudeOutput] {
        guard let object = JSON.object(line), let type = object["type"] as? String else { return [] }
        // A subagent's messages carry the Agent call they belong to; its
        // conversation is its own file (ClaudeSubagent).
        if ["assistant", "user", "stream_event"].contains(type), let parent = object["parent_tool_use_id"] as? String, !parent.isEmpty {
            return [.subagentWork(toolUseID: parent)]
        }
        switch type {
        case "system":
            var outputs: [ClaudeOutput] = []
            // The commands it takes, with what each does: at the start of
            // a run, and again whenever they change (a skill installed).
            if object["subtype"] as? String == "commands_changed", let list = object["commands"] as? [[String: Any]] {
                outputs.append(.commands(list.compactMap { item in
                    guard let name = item["name"] as? String, !name.isEmpty else { return nil }
                    return SlashCommand(name: name, description: item["description"] as? String ?? "", argumentHint: item["argumentHint"] as? String ?? "")
                }))
            }
            if object["subtype"] as? String == "init" {
                outputs.append(.began(session: object["session_id"] as? String, model: object["model"] as? String,
                                      keySource: object["apiKeySource"] as? String, mode: object["permissionMode"] as? String))
            }
            // {"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"manual"|"auto","pre_tokens":N,"post_tokens"?:M,…}}
            if object["subtype"] as? String == "compact_boundary" {
                let metadata = object["compact_metadata"] as? [String: Any] ?? [:]
                outputs.append(.compacted(before: metadata["pre_tokens"] as? Int ?? 0, after: metadata["post_tokens"] as? Int))
            }
            if object["subtype"] as? String == "usage_limits" { outputs.append(.limits(Self.keyLimits(object))) }
            if object["subtype"] as? String == "background_tasks_changed", let tasks = object["tasks"] as? [[String: Any]] {
                outputs.append(.background(tasks.compactMap { task in
                    guard let id = task["task_id"] as? String else { return nil }
                    let type = task["task_type"] as? String ?? ""
                    let label = (task["description"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? type
                    return StatusItem(id: id, kind: TurnStatus.kind(ofTask: type), label: label, running: true)
                }))
            }
            return outputs
        case "rate_limit_event":
            guard let info = object["rate_limit_info"] as? [String: Any] else { return [] }
            return [.limits(Self.windows(info))]
        case "stream_event":
            guard let event = object["event"] as? [String: Any], let kind = event["type"] as? String else { return [] }
            if kind == "message_start", let message = event["message"] as? [String: Any] {
                return [.messageStarted(id: message["id"] as? String)]
            } else if kind == "content_block_delta", let delta = event["delta"] as? [String: Any],
                      delta["type"] as? String == "text_delta", let text = delta["text"] as? String {
                return [.text(text)]
            } else if kind == "content_block_start", let block = event["content_block"] as? [String: Any] {
                return [.blockStarted(thinking: block["type"] as? String == "thinking")]
            }
            return []
        case "assistant":
            guard let message = object["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { return [] }
            // The request's own tokens: what the context holds right now.
            let usage = message["usage"] as? [String: Any] ?? [:]
            let tokens = (usage["input_tokens"] as? Int ?? 0)
                + (usage["cache_creation_input_tokens"] as? Int ?? 0)
                + (usage["cache_read_input_tokens"] as? Int ?? 0)
            let tools = content.filter { $0["type"] as? String == "tool_use" }.map { block in
                let name = block["name"] as? String ?? "tool"
                return Tool(id: block["id"] as? String, name: name, label: Self.label(name: name, input: block["input"]),
                            tasks: TurnStatus.tasks(named: name, input: block["input"] as? [String: Any]))
            }
            return [.assistant(model: message["model"] as? String, tokens: tokens, tools: tools)]
        case "user":
            // A tool result: the tool finished. (Its row comes from the log.)
            guard let message = object["message"] as? [String: Any], let content = message["content"] as? [[String: Any]] else { return [] }
            return [.toolResults(content.filter { $0["type"] as? String == "tool_result" }.compactMap { $0["tool_use_id"] as? String })]
        case "control_response":
            guard let response = object["response"] as? [String: Any], let id = response["request_id"] as? String else { return [] }
            guard response["subtype"] as? String == "success" else {
                return [.controlResponse(id: id, answer: nil, error: response["error"] as? String ?? "Claude would not answer")]
            }
            let answer = (response["response"] as? [String: Any])?["response"] as? String
            return [.controlResponse(id: id, answer: answer, error: answer == nil ? "Claude had no answer" : nil)]
        case "result":
            let failed = object["is_error"] as? Bool == true
            return [.result(failure: failed ? (object["result"] as? String) ?? "The turn failed" : nil, spent: Self.spent(object))]
        default:
            return []
        }
    }
}

extension ClaudeOutput {
    /// What a tool call's status line says: the agent waiting on a
    /// subagent it sent off says so, by what the subagent is doing
    /// ("Waiting: Add two numbers"); any other call is its name and input.
    static func label(name: String, input: Any?) -> String {
        if TurnStatus.kind(of: name) == .subagent,
           let description = (input as? [String: Any])?["description"] as? String, !description.isEmpty {
            return "Waiting: " + description
        }
        // A proxied MCP server's tool, by its server and its own name.
        if name.hasPrefix("mcp__visor__"), let shown = VisorMCP.shownName(name) {
            let summary = JSON.summary(input)
            return summary.isEmpty ? shown : shown + " — " + summary
        }
        return "\(name): \(JSON.summary(input))"
    }

    /// The run's usage so far, from a result: every model's tokens (a
    /// subagent's too) and the cost Claude Code reckons. Its running total
    /// is the process's, and carries on across a resume only when Claude
    /// Code restores it.
    static func spent(_ result: [String: Any]) -> SessionUsage? {
        guard let models = result["modelUsage"] as? [String: [String: Any]], !models.isEmpty else { return nil }
        var usage = SessionUsage(cost: result["total_cost_usd"] as? Double)
        for model in models.values {
            let cached = Int64(model["cacheReadInputTokens"] as? Int ?? 0)
            usage.input += Int64(model["inputTokens"] as? Int ?? 0) + cached + Int64(model["cacheCreationInputTokens"] as? Int ?? 0)
            usage.cached += cached
            usage.output += Int64(model["outputTokens"] as? Int ?? 0)
        }
        return usage
    }

    /// A subscription's rolling windows, from a rate-limit event: each
    /// window's share used and when it resets — the five-hour and the
    /// weekly first, then any others (a model's own week).
    static func windows(_ info: [String: Any]) -> [UsageLimit] {
        var windows = info["unifiedWindows"] as? [String: [String: Any]] ?? [:]
        // An older event names only the window it is about.
        if windows.isEmpty, let type = info["rateLimitType"] as? String {
            windows[type] = ["utilization": info["utilization"] as Any, "resetsAt": info["resetsAt"] as Any]
        }
        let order = ["five_hour", "seven_day"]
        let keys = windows.keys.sorted { (order.firstIndex(of: $0) ?? order.count, $0) < (order.firstIndex(of: $1) ?? order.count, $1) }
        return keys.compactMap { key in
            guard let window = windows[key], let used = window["utilization"] as? Double else { return nil }
            return UsageLimit(name: windowName(key), used: used, resets: window["resetsAt"] as? Double)
        }
    }

    /// "five_hour" → "5-hour", "seven_day" → "Weekly", "seven_day_opus" →
    /// "Weekly (Opus)".
    static func windowName(_ key: String) -> String {
        for (prefix, name) in [("five_hour", "5-hour"), ("seven_day", "Weekly")] where key.hasPrefix(prefix) {
            let rest = key.dropFirst(prefix.count).split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            return rest.isEmpty ? name : "\(name) (\(rest))"
        }
        let words = key.split(separator: "_").joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The openrouter CLI's key and credits (its `usage_limits` line,
    /// OpenRouter's own figures, in dollars): the key's limit if it has
    /// one, and what is left of the credits bought.
    static func keyLimits(_ line: [String: Any]) -> [UsageLimit] {
        var limits: [UsageLimit] = []
        if let key = line["key"] as? [String: Any], let limit = key["limit"] as? Double, limit > 0 {
            let left = key["limit_remaining"] as? Double ?? max(0, limit - (key["usage"] as? Double ?? 0))
            limits.append(UsageLimit(name: "Key limit", used: min(1, max(0, (limit - left) / limit)),
                                     resets: (key["limit_reset"] as? String).flatMap { nextReset($0, after: Date()) },
                                     left: left, total: limit, unit: .dollars))
        }
        if let credits = line["credits"] as? [String: Any], let total = credits["total_credits"] as? Double, total > 0 {
            let spent = credits["total_usage"] as? Double ?? 0
            limits.append(UsageLimit(name: "Credits", used: min(1, max(0, spent / total)), left: max(0, total - spent), total: total, unit: .dollars))
        }
        return limits
    }

    /// When an OpenRouter key's limit next starts over: at midnight UTC,
    /// the week's on a Monday, the month's on the first.
    static func nextReset(_ period: String, after now: Date) -> Double? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let next: Date?
        switch period {
        case "daily": next = calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime)
        case "weekly": next = calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0, weekday: 2), matchingPolicy: .nextTime)
        case "monthly": next = calendar.nextDate(after: now, matching: DateComponents(day: 1, hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime)
        default: next = nil
        }
        return next?.timeIntervalSince1970
    }
}
