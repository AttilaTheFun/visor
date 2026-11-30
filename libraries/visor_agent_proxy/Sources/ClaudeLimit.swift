// Anthropic's refusal of a request for a subscription's limit (docs/
// containers.md, "Claude's credential"): a 429 whose unified rate-limit
// status is `rejected` (`anthropic-ratelimit-unified-status`, with the time
// it resets in `anthropic-ratelimit-unified-reset`, seconds since 1970, or a
// window's own `anthropic-ratelimit-unified-<window>-reset`), or whose error
// says the usage limit was reached (Claude Code shows it as "Claude AI usage
// limit reached|<reset>", the reset after the bar). Any other 429 (a burst
// of requests, overload) is no limit of the account's: it goes back as it
// came, for Claude Code to wait and try again. The refusal means the request
// wasn't taken, so it may be sent once more with another account.

import Foundation
import NIOHTTP1

enum ClaudeLimit {
    static let statusHeader = "anthropic-ratelimit-unified-status"
    static let resetHeader = "anthropic-ratelimit-unified-reset"
    /// How long one is passed over when the answer gives no time.
    static let fallback: TimeInterval = 3600
    /// The longest one is passed over for: a week's window, and a day.
    static let longest: TimeInterval = 8 * 24 * 3600

    /// Until when the account is at its limit, by this answer; nil when the
    /// answer isn't a limit's refusal.
    static func until(status: HTTPResponseStatus, headers: HTTPHeaders, body: [UInt8], now: Date) -> Date? {
        guard status.code == 429 else { return nil }
        let rejected = headers[statusHeader].contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "rejected" }
        let said = message(body)
        let usage = said?.lowercased().contains("usage limit") == true
        guard rejected || usage else { return nil }
        var resets: [Double] = []
        if let reset = headers[resetHeader].first.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }) { resets.append(reset) }
        if resets.isEmpty { resets = windowResets(headers) }
        if resets.isEmpty, let said, let bar = said.lastIndex(of: "|"),
           let reset = Double(said[said.index(after: bar)...].trimmingCharacters(in: .whitespaces)) {
            resets.append(reset)
        }
        if resets.isEmpty, let after = headers["retry-after"].first.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }) {
            resets.append(now.timeIntervalSince1970 + after)
        }
        guard let reset = resets.max() else { return now.addingTimeInterval(fallback) }
        let at = Date(timeIntervalSince1970: reset)
        if at <= now { return now.addingTimeInterval(60) }
        return min(at, now.addingTimeInterval(longest))
    }

    /// The resets of the windows rejected (`anthropic-ratelimit-unified-5h-reset`
    /// beside its `-5h-status: rejected`, and the like).
    private static func windowResets(_ headers: HTTPHeaders) -> [Double] {
        let prefix = "anthropic-ratelimit-unified-"
        return headers.compactMap { header -> Double? in
            let name = header.name.lowercased()
            guard name.hasPrefix(prefix), name.hasSuffix("-reset"), name != resetHeader else { return nil }
            let window = name.dropLast("-reset".count)
            guard headers[window + "-status"].contains(where: { $0.lowercased() == "rejected" }) else { return nil }
            return Double(header.value.trimmingCharacters(in: .whitespaces))
        }
    }

    /// The error's message in Anthropic's form (`{"error":{"message":…}}`),
    /// else the body as text.
    private static func message(_ body: [UInt8]) -> String? {
        guard !body.isEmpty else { return nil }
        if let object = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let message = object["message"] as? String { return message }
        }
        return String(decoding: body, as: UTF8.self)
    }
}
