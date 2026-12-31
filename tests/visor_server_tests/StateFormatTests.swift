// The format of what the server keeps (StateFormat): what is kept, field by
// field, as the format's number was last decided on. A change to any of it
// fails here until somebody has: whether an older build still reads it. The
// types within them (a Mailbox, a WakeUp) are named, not looked into: a
// change inside one is for its author to think of.

import Foundation
import VisorProtocol
@testable import VisorServer
import Testing

@MainActor @Suite struct StateFormatTests {
    /// The stored properties of `value`, nil ones too, each with its type.
    private func fields(_ value: Any) -> [String] {
        Mirror(reflecting: value).children.compactMap { child in child.label.map { "\($0): \(type(of: child.value))" } }
    }

    @Test func whatIsKeptIsAsTheFormatWasDecidedOn() {
        let info = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "T", created: 0)
        let kept = ["store's schema \(SessionStore.schemaVersion)"]
            + fields(StoredSession(info: info, entries: [], resumeID: nil, shape: nil)).map { "session " + $0 }
            + fields(info).map { "info " + $0 }
            + fields(ServerSettings()).map { "settings " + $0 }
        let recorded = Self.recorded.split(separator: "\n").map(String.init)
        let added = kept.filter { !recorded.contains($0) }, gone = recorded.filter { !kept.contains($0) }
        #expect(added.isEmpty && gone.isEmpty, """
        What the server keeps has changed. Would an older build misread or refuse it (StateFormat.current's rule)? \
        Then raise StateFormat.current. Either way, bring the list here up to date.
        New: \(added)
        Gone: \(gone)
        """)
        #expect(StateFormat.current == 1)
    }

    /// Format 1, from 0.118.
    private static let recorded = """
    store's schema 1
    session info: SessionInfo
    session entries: Array<TranscriptEntry>
    session resumeID: Optional<String>
    session shape: Optional<Int>
    session interrupted: Optional<Bool>
    session agentPID: Optional<Int32>
    session shownPrompts: Optional<Array<String>>
    session notice: Optional<String>
    session queuedImages: Optional<Array<Array<String>>>
    session queuedOrigins: Optional<Array<TurnOrigin>>
    session reportedUsage: Optional<SessionUsage>
    session host: Optional<HostPathAgent>
    session head: Optional<String>
    session leaf: Optional<String>
    session otherBranch: Optional<String>
    session branchKept: Optional<Bool>
    session fork: Optional<PendingFork>
    session watchedSubagents: Optional<Array<String>>
    session closedSubagents: Optional<Array<String>>
    session mcpSwitched: Optional<Dictionary<String, Bool>>
    session mailbox: Optional<Mailbox>
    session driven: Optional<Bool>
    session move: Optional<AgentJobMove>
    session heldByContainer: Optional<Bool>
    session toldOfDisk: Optional<String>
    session moreBefore: Optional<Bool>
    session follows: Optional<String>
    session wakeUps: Optional<Array<WakeUp>>
    info id: String
    info agent: AgentKind
    info route: Optional<AgentRoute>
    info cwd: String
    info title: String
    info busy: Bool
    info pendingApproval: Optional<ApprovalRequest>
    info ended: Bool
    info skipPermissions: Bool
    info archived: Bool
    info resumeCommand: Optional<String>
    info model: Optional<String>
    info reportedModel: Optional<String>
    info modelAsked: Optional<Bool>
    info modelRefused: Optional<String>
    info wrapperVersion: Optional<String>
    info effort: Optional<String>
    info contextUsed: Optional<Int>
    info contextLimit: Optional<Int>
    info contextCompacted: Optional<Int>
    info usage: Optional<SessionUsage>
    info queued: Array<String>
    info delivered: Array<String>
    info created: Double
    info preview: Optional<String>
    info updated: Optional<Double>
    info goal: Optional<String>
    info loopWake: Optional<Double>
    info loopCron: Optional<String>
    info background: Array<StatusItem>
    info turn: Optional<TurnState>
    info memory: Optional<Int64>
    info otherBranch: Optional<String>
    info agentState: Optional<AgentState>
    info container: Optional<SessionContainer>
    info system: Optional<String>
    info inContainer: Optional<Bool>
    info parent: Optional<String>
    info origin: Optional<SessionOrigin>
    info side: Array<SideQuestion>
    info subagents: Array<SubagentInfo>
    info mcp: Array<MCPSwitch>
    info unreadMail: Int
    info mailChanged: Optional<Double>
    info notifications: Bool
    info notificationsOff: Optional<Array<String>>
    info notification: Optional<SessionNotification>
    info turnOrigin: Optional<TurnOrigin>
    info continuedAs: Optional<String>
    info continuedFrom: Optional<String>
    info placement: Optional<SessionPlacement>
    info adminContainer: Optional<Bool>
    info adminPlacement: Optional<AdminPlacement>
    info boxBytes: Optional<Double>
    info actsAsOwner: Optional<Bool>
    info pin: Optional<Bool>
    settings lan: Bool
    settings vpn: Bool
    settings sshEnabled: Bool
    settings tlsIdentityPath: String
    settings proxyEnabled: Bool
    settings publicAddress: String
    settings frontPaths: Array<String>
    settings serverID: String
    settings authentication: String
    settings standalone: Bool
    settings clientsKeepMessages: Bool
    settings mcpEndpoints: Array<MCPEndpoint>
    settings pushProxy: String
    settings runnerTokensRequired: Bool
    settings agentProxy: Optional<AgentProxySettings>
    settings superCompact: Optional<SuperCompactSettings>
    settings container: Optional<ContainerSettings>
    settings adminContainer: Optional<ContainerSettings>
    """
}
