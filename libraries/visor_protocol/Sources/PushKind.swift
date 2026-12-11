/// What a push, or a device's own notification, says happened in a
/// session: the kinds a session may switch off one by one
/// (`SessionInfo.notificationsOff`). A state change pushed silently, for
/// the widget, is none of them and always goes.
public enum PushKind: String, CaseIterable, Sendable {
    /// A turn finished.
    case turn
    /// A goal achieved.
    case goal
    /// An agent stopped by an error.
    case failed
    /// An agent waiting for approval of a tool call.
    case permission
    /// An agent asking the person a question.
    case question
    /// The agent's own words for the person (Visor's MCP tool `notify`).
    case custom

    /// What the inspector calls it.
    public var title: String {
        switch self {
        case .turn: "Completed a turn"
        case .goal: "Goal achieved"
        case .failed: "Stopped with an error"
        case .permission: "Blocked on permissions"
        case .question: "Has a question"
        case .custom: "Custom"
        }
    }

    /// The one kind a server before 0.82 had for both `permission` and
    /// `question`: what a device that wants none says too, for such a
    /// server (PushDevice.wants).
    public static let waiting = "waiting"

    /// The kinds a device that wants no notifications says it has muted,
    /// for any server, old or new.
    public static var everyKind: [String] { allCases.map(\.rawValue) + [waiting] }
}
