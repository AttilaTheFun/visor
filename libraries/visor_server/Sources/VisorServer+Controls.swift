// The server as its owner's menu and Settings show it and change it, over
// REST (docs/protocol.md, "The server's own settings"): what Visor.app asks
// of its own server, in the app's process or the server agent's, the same
// way it asks of any other.
//
//   GET /api/settings        ServerControls: how it is reached and signed
//                            in to, what it is doing, its settings
//   PUT /api/settings        ServerControlsChange: the fields given set, the
//                            rest left; the same answer, as it is now (the
//                            container's CPUs and memory taken at its next
//                            start: VisorServer+ContainerResources)
//   GET /api/session-table   {text}: every session as a markdown table
//
// Each is an admin route, as every REST route is (authorized).

import Foundation
import VisorProtocol

extension VisorServer {
    /// `/api/settings`, by method.
    func restSettings(_ call: RESTCall) -> HTTPResponse {
        switch call.request.method {
        case "GET":
            lookAtBoxes()
            return .json(controlsShown(to: call.request).json.encoded())
        case "PUT":
            guard let fields = parseJSON(call.request.body) else { return HTTPResponse(400, Envelope.error("A JSON object is required").encoded()) }
            // Asked before the change: a new password is no longer the one the call came with.
            let owner = isOwner(call.request)
            // What decides who the owner is, is the owner's: with one of these in it, nothing of a change is taken.
            if let field = ["password", "authentication"].first(where: { fields.object?[$0] != nil }), !owner {
                return HTTPResponse(403, Envelope.error("`\(field)` is the owner's to change, in Visor on that computer or signed in with its "
                    + "password. Nothing was changed.").encoded())
            }
            if let problem = apply(ServerControlsChange(json: fields)) { return HTTPResponse(400, Envelope.error(problem).encoded()) }
            return .json(controlsShown(toOwner: owner).json.encoded())
        default:
            return HTTPResponse(404, "{\"error\":\"not found\"}")
        }
    }

    /// `GET /api/session-table`: the menu's Copy Session Table.
    func restSessionTable(_ call: RESTCall) -> HTTPResponse {
        .json(JSONValue.object(["type": .string("sessionTable"), "text": .string(sessionTable())]).encoded())
    }

    /// The controls as `request`'s caller is told them: the password, and the
    /// connection codes that hold it, to the owner alone; anyone else, only
    /// that one is set.
    func controlsShown(to request: HTTPRequest) -> ServerControls { controlsShown(toOwner: isOwner(request)) }

    private func controlsShown(toOwner owner: Bool) -> ServerControls {
        var shown = controls
        guard !owner else { return shown }
        shown.password = ""
        shown.codes = nil
        return shown
    }

    /// What one who isn't the owner is told where a connection code would be.
    static let codesAreTheOwners = "The password and the connection codes are shown in Visor on that computer, and to a device signed in "
        + "with its password."

    /// The server as its owner's menu and Settings show it.
    public var controls: ServerControls {
        var controls = ServerControls()
        controls.host = hostName
        controls.id = id
        controls.version = Self.version
        controls.port = Int(port)
        controls.password = password
        controls.passwordSet = !password.isEmpty
        controls.listening = listening
        controls.lastError = lastError
        controls.updateNotice = updateNotice
        controls.turnsAtRisk = turnsAtRisk
        controls.backgroundAtRisk = backgroundAtRisk
        controls.passwordUnreadable = passwordUnreadable != nil
        controls.reachableAddress = reachableAddress
        controls.codes = connectionCodes
        controls.clientCount = clientCount
        controls.servesTLS = servesTLS
        controls.sshPaths = sshPaths
        controls.settings = ServerControls.Settings(authentication: settings.authentication, lan: settings.lan, vpn: settings.vpn,
                                                    sshEnabled: settings.sshEnabled, proxyEnabled: settings.proxyEnabled,
                                                    publicAddress: settings.publicAddress, tlsIdentityPath: settings.tlsIdentityPath,
                                                    detachAgents: true, clientsKeepMessages: settings.clientsKeepMessages,
                                                    containerEnabled: settings.container?.enabled ?? false,
                                                    containerImageDigest: settings.container?.imageDigest ?? "",
                                                    containerCPUs: settings.container?.cpus, containerMemoryGiB: settings.container?.memoryGiB,
                                                    containerIdleMinutes: settings.container?.idleMinutes ?? ContainerSettings.defaultIdleMinutes)
        let admin = settings.adminContainer ?? ContainerSettings()
        controls.settings.adminContainerEnabled = admin.enabled
        controls.settings.adminContainerCPUs = admin.cpus
        controls.settings.adminContainerMemoryGiB = admin.memoryGiB
        controls.settings.containerImage = settings.container?.image ?? ContainerImageSetting()
        controls.settings.adminContainerImage = admin.image ?? ContainerImageSetting()
        controls.settings.adminContainerImageDigest = admin.imageDigest ?? ""
        controls.settings.containerRosetta = settings.container?.rosetta ?? false
        controls.settings.adminContainerRosetta = admin.rosetta
        controls.settings.containerBoxes = settings.container?.boxes
        controls.settings.containerSessionMemoryGiB = settings.container?.sessionMemoryGiB
        controls.settings.adminContainerSessionMemoryGiB = admin.sessionMemoryGiB
        controls.settings.containerDiskGiB = settings.container?.diskGiB
        controls.settings.adminContainerDiskGiB = admin.diskGiB
        controls.settings.adminContainerIdleMinutes = admin.idleMinutes
        controls.settings.adminContainerGitEmail = admin.gitEmail ?? ""
        controls.settings.containerReadOnlyDisks = settings.container?.disks ?? []
        // Constants for clients that still show "Run agents apart from the
        // server": on, and not theirs to change.
        controls.detachingSet = true
        let key = apnsKey
        controls.apnsKeyID = key.keyID
        controls.apnsTeamID = key.teamID
        controls.apnsConfigured = key.configured
        controls.pushDevices = pushDeviceCount
        controls.hasAdminToken = hasAdminToken
        controls.containerLimits = containerLimits
        return controls
    }

    /// A change of the owner's: the TLS identity's password, then the settings
    /// given set at once (one save, one listening again where how it listens
    /// changed), then the password. Nil when it was taken;
    /// otherwise why not, and nothing changed.
    public func apply(_ change: ServerControlsChange) -> String? {
        if let authentication = change.authentication, !["password", "none"].contains(authentication) {
            return "Clients show the password, or nothing"
        }
        let password = change.password?.trimmingCharacters(in: .whitespaces)
        if password?.isEmpty == true { return "A password is required." }
        var next = settings
        if let authentication = change.authentication { next.authentication = authentication }
        if let lan = change.lan { next.lan = lan }
        if let vpn = change.vpn { next.vpn = vpn }
        if let sshEnabled = change.sshEnabled { next.sshEnabled = sshEnabled }
        if let proxyEnabled = change.proxyEnabled { next.proxyEnabled = proxyEnabled }
        if let publicAddress = change.publicAddress { next.publicAddress = publicAddress }
        if let tlsIdentityPath = change.tlsIdentityPath { next.tlsIdentityPath = tlsIdentityPath }
        if let clientsKeepMessages = change.clientsKeepMessages { next.clientsKeepMessages = clientsKeepMessages }
        if change.containerEnabled != nil || change.containerCPUs != nil || change.containerMemoryGiB != nil
            || change.containerDiskGiB != nil || change.containerIdleMinutes != nil || change.containerImage != nil
            || change.containerRosetta != nil || change.containerSessionMemoryGiB != nil || change.containerBoxes != nil
            || change.containerBoxesShown != nil {
            var container = next.container ?? ContainerSettings()
            if let containerEnabled = change.containerEnabled { container.enabled = containerEnabled }
            if let problem = applyContainerResources(change, to: &container) { return problem }
            if let rosetta = change.containerRosetta { container.rosetta = rosetta }
            if let boxes = change.containerBoxes {
                // What there is, known of once they're off: a session's files too.
                if !boxes, container.boxes != nil { Task { await refreshBoxes(measured: true) } }
                container.boxes = boxes ? container.boxes ?? ContainerBoxes() : nil
            }
            if let shown = change.containerBoxesShown {
                guard var boxes = container.boxes else { return "Boxes are off in this container's settings." }
                boxes.shown = shown
                if let problem = boxes.refusal { return problem }
                container.boxes = boxes
            }
            if let image = change.containerImage, let problem = container.set(image: image) { return problem }
            next.container = container
        }
        if change.adminContainerEnabled != nil || change.adminContainerCPUs != nil || change.adminContainerMemoryGiB != nil
            || change.adminContainerDiskGiB != nil || change.adminContainerIdleMinutes != nil || change.adminContainerGitEmail != nil
            || change.adminContainerRosetta != nil || change.adminContainerSessionMemoryGiB != nil || change.adminContainerImage != nil {
            var admin = next.adminContainer ?? ContainerSettings()
            if let enabled = change.adminContainerEnabled { admin.enabled = enabled }
            if let problem = applyAdminContainerResources(change, to: &admin) { return problem }
            if let rosetta = change.adminContainerRosetta { admin.rosetta = rosetta }
            if let image = change.adminContainerImage, let problem = admin.set(image: image) { return problem }
            if let email = change.adminContainerGitEmail?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if !email.isEmpty, let problem = ContainerSettings.refusal(gitEmail: email) { return problem }
                admin.gitEmail = email.isEmpty ? nil : email
            }
            next.adminContainer = admin
        }
        // The identity's password first: setting its file listens with both.
        let newTLSPassword = change.tlsPassword.map { !$0.isEmpty } ?? false
        if let tlsPassword = change.tlsPassword, newTLSPassword { Self.secrets.set("tlsPassword", tlsPassword) }
        let sameIdentity = next.tlsIdentityPath == settings.tlsIdentityPath
        let memory = PlacedContainer.allCases.map { ($0, sessionMemoryBytes(in: $0)) }
        if next != settings { settings = next }
        for (container, bytes) in memory where sessionMemoryBytes(in: container) != bytes { holdSessionsToTheirMemory(in: container) }
        if newTLSPassword, sameIdentity { listenAgain() }
        if let password, password != self.password {
            self.password = password
            Self.log("the password was changed")
        }
        return nil
    }

    /// The sessions whose turn a relaunch would cut now, by title
    /// (ServerControls.turnsAtRisk): mid-turn in a container, or not driven
    /// (a session still moving off the old host path). Dial-in and runners'
    /// agents go on across a relaunch, and redial.
    var turnsAtRisk: [String] {
        sessions.filter { record in
            guard record.info.busy, !record.info.archived else { return false }
            if container(of: record) != nil { return true }
            return !record.driven
        }.map(\.displayName)
    }

    /// The sessions between turns with something in the background that a
    /// relaunch would end, by title (ServerControls.backgroundAtRisk): in a
    /// container, or with an agent of the server's own.
    var backgroundAtRisk: [String] {
        sessions.filter { record in
            guard !record.info.busy, !record.info.archived, record.info.agentState == .running, hasBackground(record) else { return false }
            return container(of: record) != nil || !record.driven
        }.map(\.displayName) + sessionsWithBoxes().filter { !$0.info.busy && !hasBackground($0) }.map(\.displayName)
    }
}
