// What a session tells the person of, by push from its server or by a
// client's own notification: the same rules on both sides.

extension SessionInfo {
    /// Whether this kind is told: the session's notifications on, this
    /// kind not switched off, and, for a turn's end (finished, failed, a
    /// goal achieved), not a turn of mail (`TurnOrigin.mail`), its agent's
    /// reply in it included. An approval, a question or the agent's own
    /// notification is told whatever the turn came from.
    public func tells(_ kind: PushKind) -> Bool {
        guard notifications, !(notificationsOff ?? []).contains(kind.rawValue) else { return false }
        switch kind {
        case .turn, .goal, .failed: return turnOrigin != .mail
        case .permission, .question, .custom: return true
        }
    }

    /// Whether its server switches kinds off one by one (0.82 and later):
    /// a session from an older one has no `notificationsOff`.
    public var switchesNotificationKinds: Bool { notificationsOff != nil }
}

/// What the agent last asked to tell the person (Visor's MCP tool
/// `notify`): a new id is a new notification.
public struct SessionNotification: Codable, Hashable, Sendable {
    public var id: String
    public var text: String
    /// When it was asked for, seconds since 1970.
    public var at: Double

    public init(id: String, text: String, at: Double) {
        self.id = id
        self.text = text
        self.at = at
    }
}
