/// How long a session moved into the admin container stays there: back by
/// itself after some hours, or until it's moved out. Never a default:
/// chosen each time.
public enum AdminStay: String, CaseIterable, Hashable, Sendable {
    case hour, eightHours, day, untilMovedOut

    /// What a move into it sends; nil: no end.
    public var hours: Int? {
        switch self {
        case .hour: 1
        case .eightHours: 8
        case .day: 24
        case .untilMovedOut: nil
        }
    }

    public var title: String {
        switch self {
        case .hour: "For 1 Hour"
        case .eightHours: "For 8 Hours"
        case .day: "For 24 Hours"
        case .untilMovedOut: "Until Moved Out"
        }
    }
}
