import Foundation
import VisorAgentProxy
import VisorServer
import VisorSystem

/// Servers that are never this computer itself, by agent-proxy's own code
/// (ElsewhereRequest): what a check is told is what a call then meets.
public enum POSIXElsewhere {
    public static func place(of host: String) -> HostPlace {
        guard let addresses = ElsewhereRequest.addresses(of: host) else { return .unknown }
        return addresses.isEmpty ? .here : .elsewhere(addresses)
    }

    public static func fetch(_ request: OutgoingRequest) async throws -> OutgoingRequest.Answer {
        let answer = try await ElsewhereRequest(url: request.url, method: request.method, headers: request.headers, body: request.body,
                                                timeout: request.timeout).answer()
        return OutgoingRequest.Answer(status: answer.status, body: answer.body, headers: answer.headers)
    }
}
