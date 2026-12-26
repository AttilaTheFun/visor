// Push notifications, sent by this server to the devices whose apps gave
// it their tokens: a turn finished, a goal achieved (and how long it took),
// an agent waiting for approval or stopped by an error — so a phone hears
// of it with the app closed. APNs is reached directly, signed with the
// owner's APNs key (Settings → Push Notifications), kept in the keychain.
//
// What a push says is the session's name and a fixed phrase; its data
// names the computer and the session, and carries the session's state in
// a word (working, waiting, goal, idle) and when, so the device can bring
// its widget up to date without opening the app. A change of state that
// is not worth a notification — a turn beginning — goes as a silent push
// with the same data, as does one a session doesn't tell (its
// notifications switched off, or a turn of mail ending: SessionInfo+
// Notifications). Nothing the agent or the user said goes to Apple.
//
// A computer with no key of its own (a Linux server, one in a container)
// sends its pushes through a push proxy that holds the key and signs them
// (VisorServer+PushProxy.swift): the same requests, unsigned.

import Foundation
import VisorProtocol

extension VisorServer {
    // MARK: Devices

    static var pushDevicesURL: URL { storeURL.deletingLastPathComponent().appendingPathComponent("push.json", isDirectory: false) }

    static func keptPushDevices() -> [PushDevice] {
        guard let data = try? Data(contentsOf: pushDevicesURL) else { return [] }
        return (try? JSONDecoder().decode([PushDevice].self, from: data)) ?? []
    }

    private func keepPushDevices() {
        if let data = try? JSONEncoder().encode(pushDevices) { try? data.write(to: Self.pushDevicesURL, options: .atomic) }
    }

    /// A device's token, kept (again, when it registers again). Any
    /// platform may register; an Apple device's token is hex and names its
    /// app, which APNs needs. Only Apple devices are sent pushes so far.
    func registerPush(_ envelope: Envelope) -> Bool {
        guard let token = envelope.deviceToken, !token.isEmpty else { return false }
        let platform = envelope.platform ?? ""
        let topic = envelope.pushTopic ?? ""
        if Self.apnsPlatforms.contains(platform), !token.allSatisfy(\.isHexDigit) || topic.isEmpty { return false }
        let device = PushDevice(token: token, platform: platform, environment: envelope.pushEnvironment ?? "",
                                topic: topic, registered: Date().timeIntervalSince1970, muted: envelope.pushMuted)
        pushDevices.removeAll { $0.token == token }
        pushDevices.append(device)
        keepPushDevices()
        return true
    }

    // MARK: The key

    /// The APNs key as set in Settings, if all of it is.
    public var apnsKey: (keyID: String, teamID: String, configured: Bool) {
        // Read, so a view showing this is drawn again when it is set.
        _ = apnsKeyChanges
        let key = Self.secrets.get("apns.key") ?? ""
        return (Self.secrets.get("apns.keyID") ?? "", Self.secrets.get("apns.teamID") ?? "", !key.isEmpty)
    }

    /// Keeps the APNs key: the .p8's contents, its id and the team's. Nil
    /// when it is usable; otherwise why not.
    public func setAPNsKey(pem: String, keyID: String, teamID: String) -> String? {
        let pem = pem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signing = ServerPlatform.current.pushSigning else { return "This computer does not send pushes." }
        guard signing.accepts(pem) else { return "That is not an APNs key (.p8)." }
        guard keyID.count == 10, teamID.count == 10 else { return "The key id and the team id are ten characters each." }
        Self.secrets.set("apns.key", pem)
        Self.secrets.set("apns.keyID", keyID)
        Self.secrets.set("apns.teamID", teamID)
        apnsKeyChanges += 1
        return nil
    }

    /// Whether pushes go out from here: signed with this computer's key,
    /// or through the push proxy.
    var sendsPushes: Bool { (storedAPNsKey != nil && ServerPlatform.current.pushSigning != nil) || pushProxy != nil }

    private var storedAPNsKey: APNsKey? {
        guard let pem = Self.secrets.get("apns.key"), !pem.isEmpty,
              let keyID = Self.secrets.get("apns.keyID"), let teamID = Self.secrets.get("apns.teamID") else { return nil }
        return APNsKey(pem: pem, keyID: keyID, teamID: teamID)
    }

    // MARK: What is said

    /// The address clients know this computer by, which a push's data names.
    var pushComputer: String { reachableAddress ?? hostName }

    /// How long an approval waits unanswered before it's said again.
    nonisolated static let approvalReminder: TimeInterval = 10 * 60

    /// Pushes looked for every minute too, so an approval left waiting is
    /// said again even when nothing else about its session changes.
    func keepRemindingApprovals() {
        approvalReminders?.cancel()
        approvalReminders = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.notifyPushes()
            }
        }
    }

    /// Pushes for what changed since the sessions were last looked at.
    func notifyPushes(now date: Date = Date()) {
        var next: [String: PushState] = [:]
        for record in sessions where !record.info.archived && !record.info.ended {
            let info = record.info
            var state = PushState(busy: info.busy, waiting: info.pendingApproval != nil, failed: record.error != nil, goal: info.goal,
                                  notification: info.notification?.id)
            let old = pushStates[info.id]
            let now = date.timeIntervalSince1970
            state.goalSince = info.goal == nil ? nil : (old?.goal == info.goal ? old?.goalSince : now)
            state.approval = info.pendingApproval?.id
            let sameApproval = state.approval != nil && state.approval == old?.approval
            state.approvalSince = state.approval == nil ? nil : (sameApproval ? old?.approvalSince : now)
            state.reminded = sameApproval && old?.reminded == true
            next[info.id] = state
            guard let old else { continue }
            let name = Self.pushName(for: info)
            var said = false
            // Each kind as the session tells it (SessionInfo+Notifications):
            // an approval, a question or the agent's own notification
            // whatever the turn came from; a turn's end (finished, failed,
            // a goal met) never for a turn of mail; nothing of a kind, or
            // a session, switched off.
            // Each approval asked, not only the first of a run of them: one
            // that timed out unanswered is followed by the next at once.
            if state.waiting, state.approval != old.approval, let approval = info.pendingApproval {
                if let question = approval.questions?.first {
                    if info.tells(.question) {
                        push(name, "Asks: " + question.question, session: info.id, kind: PushKind.question.rawValue, status: state.status)
                        said = true
                    }
                } else if info.tells(.permission) {
                    push(name, "Waiting for approval", session: info.id, kind: PushKind.permission.rawValue, status: state.status)
                    said = true
                }
            }
            // Still unanswered after a while: said once more, so a session
            // that asks before acting isn't left blocked unseen.
            if state.waiting, let approval = info.pendingApproval, approval.questions == nil, !state.reminded,
               let since = state.approvalSince, now - since >= Self.approvalReminder, info.tells(.permission) {
                push(name, "Still waiting for approval (\(Int(Self.approvalReminder / 60)) min): \(approval.summary)", session: info.id,
                     kind: PushKind.permission.rawValue, status: state.status)
                state.reminded = true
                next[info.id] = state
                said = true
            }
            if let notification = info.notification, notification.id != old.notification, info.tells(.custom) {
                push(name, notification.text, session: info.id, kind: PushKind.custom.rawValue, status: state.status)
                said = true
            }
            if state.failed, !old.failed {
                if info.tells(.failed) {
                    push(name, "Stopped with an error", session: info.id, kind: PushKind.failed.rawValue, status: state.status)
                    said = true
                }
            } else if let goal = old.goal, state.goal == nil {
                // Met, not cleared by the user: the latest goal row is a met one.
                if record.goalWasMet(goal), info.tells(.goal) {
                    let taken = old.goalSince.map { Date().timeIntervalSince1970 - $0 }
                    push(name, "Goal achieved" + (taken.map { " in " + Self.duration($0) } ?? ""), session: info.id,
                         kind: PushKind.goal.rawValue, status: state.status)
                    said = true
                }
            } else if old.busy, !state.busy, !state.waiting {
                if info.tells(.turn) {
                    push(name, "Turn finished", session: info.id, kind: PushKind.turn.rawValue, status: state.status)
                    said = true
                }
            }
            // A change nothing was said about (a turn beginning, a goal
            // set): the state alone, silently, for the widget.
            if !said, state.status != old.status { pushStatus(name, session: info.id, status: state.status) }
        }
        pushStates = next
    }

    /// What a push calls a session.
    static func pushName(for info: SessionInfo) -> String {
        info.title.isEmpty ? info.agent.title : info.title
    }

    /// "1h45m", "12m", "40s".
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total)s" }
        let hours = total / 3600, minutes = (total % 3600) / 60
        return hours > 0 ? "\(hours)h\(String(format: "%02d", minutes))m" : "\(minutes)m"
    }

    /// The platforms APNs reaches.
    static let apnsPlatforms: Set<String> = ["ios", "macos"]

    /// What a push's data says of a session: where it is, and its state
    /// in a word with the session's name and the time, for the widget.
    func pushData(session: String, title: String, status: String?) -> [String: String] {
        var data = ["computer": pushComputer, "session": session]
        guard let status else { return data }
        data["state"] = status
        data["title"] = title
        data["name"] = hostName
        data["updated"] = String(Int(Date().timeIntervalSince1970))
        return data
    }

    /// The session's state alone, to every device that asked: a silent
    /// push, which shows nothing and lets the device update its widget.
    func pushStatus(_ title: String, session: String, status: String) {
        onStatusPush?(session, status)
        deliver(collapse: session + "/status", kind: nil, data: pushData(session: session, title: title, status: status)) { device, jwt, collapse, data in
            APNsSender.statusRequest(to: device, jwt: jwt, collapse: collapse, data: data)
        }
    }

    /// Says one thing to every device that asked, as a push.
    func push(_ title: String, _ body: String, session: String, kind: String, status: String? = nil) {
        onPush?(title, body, session, kind)
        deliver(collapse: session + "/" + kind, kind: kind, data: pushData(session: session, title: title, status: status)) { device, jwt, collapse, data in
            APNsSender.request(to: device, jwt: jwt, title: title, body: body, collapse: collapse, data: data)
        }
    }

    /// The devices a push of this kind goes to (nil: a silent one): those
    /// APNs reaches that haven't muted it.
    func pushTargets(kind: String?) -> [PushDevice] {
        pushDevices.filter { Self.apnsPlatforms.contains($0.platform) && $0.wants(kind) }
    }

    /// Sends one request per device that wants it, forgetting a device APNs
    /// says is gone: signed here with this computer's key, or else unsigned
    /// through the push proxy.
    private func deliver(collapse: String, kind: String?, data: [String: String],
                         request make: @escaping @Sendable (PushDevice, String, String, [String: String]) -> OutgoingRequest?) {
        let devices = pushTargets(kind: kind)
        guard !devices.isEmpty else { return }
        let jwt: String
        let proxy: (url: String, token: String)?
        if let key = storedAPNsKey, let signing = ServerPlatform.current.pushSigning {
            guard let made = try? apnsSender.jwt(for: key, signing: signing) else { return }
            jwt = made
            proxy = nil
        } else if let through = pushProxy {
            jwt = ""
            proxy = through
        } else {
            return
        }
        Task {
            for device in devices {
                guard var request = make(device, jwt, collapse, data) else { continue }
                if let proxy {
                    guard let through = APNsSender.proxied(request, through: proxy.url, token: proxy.token) else { continue }
                    request = through
                }
                let answer = await apnsSender.send(request)
                if APNsSender.forgets(status: answer.status, reason: answer.reason) {
                    pushDevices.removeAll { $0.token == device.token }
                    keepPushDevices()
                }
            }
        }
    }

    /// Something of this computer's own for its owner, no session's: to
    /// every device, and in the log.
    public func tellOwner(_ words: String) {
        Self.log(words)
        push(hostName, words, session: "", kind: "computer")
    }

    /// A test, from Settings: to every device, now.
    public func sendTestPush() -> String? {
        guard sendsPushes else { return "Set the APNs key (or a push proxy) first." }
        guard pushDevices.contains(where: { Self.apnsPlatforms.contains($0.platform) }) else {
            return "No device has asked for notifications yet: open Visor on the phone."
        }
        push(hostName, "Notifications from this computer work", session: "", kind: "test")
        return nil
    }

    public var pushDeviceCount: Int { pushDevices.count }
}
