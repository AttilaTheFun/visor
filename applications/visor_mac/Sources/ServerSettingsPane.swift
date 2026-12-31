// Settings: one split-view window (docs/menu-bar-app.md, section 3), its
// panes in the sidebar: General (Hide Dock Icon, Open at Login: this app's
// own), then this Mac's server's: Server (the password, the admin token, the
// network paths and TLS), Pairing (the connection codes and the QR code),
// Containers, Proxy & MCP Servers, and Notifications (devices, push). The
// server's are read and changed over its API at its socket file
// (`/api/settings`, LocalServer), whichever process runs it. A change is
// sent as it is made; what the server answers is what shows.

import AppKit
import Network
import SwiftUI
import Synchronization
import VisorClient
import VisorLaunchAgent
import VisorProtocol
import VisorServer
import VisorServerApple
import VisorSystem

struct ServerSettingsPane: View {
    var local: LocalServer
    @State private var draft = ""
    @State private var message: String?
    /// Hide Dock Icon, as kept (AppDelegate).
    @State private var hidesDockIcon = AppDelegate.hidesDockIcon
    /// Why Open at Login wasn't changed.
    @State private var loginProblem: String?
    /// Whether this Mac's sshd answers on port 22 (Remote Login), as last
    /// checked; nil before the check.
    @State private var remoteLogin: Bool?
    @State private var choosingKey = false
    @State private var keyPEM = ""
    @State private var publicAddress = ""
    @State private var tlsPath = ""
    @State private var tlsPassword = ""
    /// The field being edited, so leaving it applies what was typed: an
    /// address that only Return applied was easy to leave unapplied.
    @FocusState private var editing: EditedField?
    enum EditedField: Hashable {
        case publicAddress, tlsPath, tlsPassword
    }
    @State private var keyID = ""
    @State private var teamID = ""
    @State private var pushMessage: String?
    /// The fields filled from the server once, when it first answers.
    @State private var filled = false

    /// The pane shown (SettingsNavigation: the menu's Set Up Containers… picks Containers).
    private var navigation: SettingsNavigation { .shared }

    var body: some View {
        NavigationSplitView {
            List(SettingsNavigation.Pane.allCases, selection: Binding(get: { navigation.pane }, set: { if let pane = $0 { navigation.pane = pane } })) { pane in
                Label(pane.title, systemImage: pane.symbol).tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            // A Settings window's sidebar stays: no button to hide it.
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .navigationTitle(navigation.pane.title)
        }
        .frame(minWidth: 760, idealWidth: 820, minHeight: 560, idealHeight: 680)
        .task { await local.refresh() }
        .task { remoteLogin = await Self.sshdAnswers() }
        .task(id: local.controls == nil) { if let controls = local.controls { fill(controls) } }
        // Leaving a field applies it, as Return does; so does closing the
        // window with one still being edited.
        .onChange(of: editing) { left, _ in if let left { apply(left) } }
        .onDisappear {
            apply(.publicAddress)
            apply(.tlsPath)
        }
    }

    /// The chosen pane's sections. General is this app's own, and shows
    /// whether or not the server answers; the rest are the server's.
    @ViewBuilder
    private var detail: some View {
        Form {
            // An update waiting for sessions to finish their turns: said
            // first, with whom it waits for.
            if let wait = UpdateWait.shared.said {
                Section("Update") {
                    Text(wait).accessibilityIdentifier("update-wait")
                    Button("Don't Install Now") { UpdateWait.shared.callOff() }
                        .help("Visor stays as it is. Install the update again from the app it came from when it suits.")
                        .accessibilityIdentifier("update-call-off")
                }
            }
            if navigation.pane == .general {
                generalSection
                VoiceShortcutSection()
                HomeLeftoversSection()
            } else if let controls = local.controls {
                switch navigation.pane {
                case .general: EmptyView()
                case .server:
                    passwordSection(controls)
                    adminTokenSection(controls)
                    pathsSection(controls)
                case .pairing:
                    connectSection(controls)
                case .containers:
                    ContainerSettingsSection(settings: controls.settings, limits: controls.containerLimits, client: local.client, send: send)
                    ContainerSettingsSection(settings: controls.settings, admin: true, limits: controls.containerLimits, client: local.client,
                                             send: send)
                case .proxy:
                    AgentProxySettingsSection(client: local.client)
                case .notifications:
                    devicesSection(controls)
                    pushSection(controls)
                }
            } else {
                Section {
                    Text(local.mode == .handingBack ? "This Mac's server is starting."
                                                    : "This Mac's server isn't answering\(local.unreachable.map { ": \($0)" } ?? ".")")
                    if let message { Text(message).font(.caption).foregroundColor(.red) }
                }
            }
        }
        .formStyle(.grouped)
        // A grouped form draws its fields as plain text, which nothing says can be typed in.
        .textFieldStyle(.roundedBorder)
    }

    /// A password is set, and the server doesn't take this for its own app.
    private static let notTold = "A password is set, but Visor's server doesn't recognize this copy of Visor as its own, so it doesn't show it. "
        + "Quitting Visor and opening it again puts that right, but stops its containers and the agents at work in them: let those finish first."

    /// The fields as the server has them, the first time it answers.
    private func fill(_ controls: ServerControls) {
        guard !filled else { return }
        filled = true
        publicAddress = controls.settings.publicAddress
        tlsPath = controls.settings.tlsIdentityPath
        keyID = controls.apnsKeyID
        teamID = controls.apnsTeamID
        draft = controls.password.isEmpty && !controls.passwordSet ? VisorServer.generatePassword() : controls.password
    }

    private func connectSection(_ controls: ServerControls) -> some View {
        Section {
            if let codes = controls.codes {
                HStack(alignment: .top, spacing: 16) {
                    if let image = QRCode.image(for: codes.link) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 168, height: 168)
                            .accessibilityLabel("QR code for connecting to this Mac")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Scan with a phone's camera, or copy the code and paste it into Visor on another device (Computers → Add Computer).")
                            .font(.caption).foregroundColor(.secondary)
                        Text(codes.qr)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(4)
                            .truncationMode(.middle)
                        ForEach(ConnectionPath.allCases, id: \.self) { kind in
                            if let code = codes.code(for: kind) {
                                Button("Copy \(kind.title) Code") { copy(code) }
                            }
                        }
                    }
                }
                Text("The code holds this Mac's address and password: share it only with your own devices. Each copy leads with that kind of path (the others follow it); a device that has this Mac shows the same codes in its settings, to hand it on.")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                Text(controls.password.isEmpty && controls.passwordSet ? Self.notTold
                     : controls.password.isEmpty ? "Set a password in Server to get a connection code." : "Open the server to the network, or set an address, in Server, to get a connection code.")
                    .font(.caption).foregroundColor(.secondary)
            }
        } header: {
            Text("Connect a device")
        }
    }

    private func passwordSection(_ controls: ServerControls) -> some View {
        Section {
            TextField("Password", text: $draft, prompt: Text("Required"))
            HStack {
                Button("Save") { save() }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || draft == controls.password)
                    .keyboardShortcut(.defaultAction)
                Button("Generate") { draft = VisorServer.generatePassword() }
            }
            if controls.password.isEmpty, controls.passwordSet {
                Text(Self.notTold).font(.caption).foregroundColor(.red)
            }
            Text(controls.password.isEmpty && !controls.passwordSet
                 ? "Visor does not serve until a password is set. Every client and every tool on this Mac signs in with it; the connection code carries it."
                 : "Changing it signs out every device that uses it. One with an SSH key on this Mac can still come in over SSH: to keep it out, remove its line from ~/.ssh/authorized_keys. Sessions go on.")
                .font(.caption).foregroundColor(.secondary)
            if let message { Text(message).font(.caption).foregroundColor(.red) }
            Picker("Clients show", selection: Binding(get: { controls.settings.authentication },
                                                       set: { send(ServerControlsChange(authentication: $0)) })) {
                Text("The password").tag("password")
                Text("Nothing").tag("none")
            }
            Text(controls.settings.asksNothing
                 ? "Anyone who reaches the server is let in: keep it to paths of your own — this Mac, a VPN of yours, SSH, or a front that signs users in before it reaches Visor."
                 : "A client signs in with the password (or a token it was given for it); SSH clients at the socket file need neither.")
                .font(.caption).foregroundColor(.secondary)
        } header: {
            Text("Password")
        }
    }

    private func adminTokenSection(_ controls: ServerControls) -> some View {
        Section {
            Button("Create Admin Token…") { Task { await ServerTokenAlerts.create(local) } }
                .disabled(controls.hasAdminToken)
            // Reset, and the signing keys dropped in an emergency, from here alone on a Mac (ServerTokenAlerts).
            HStack {
                Button("Reset Admin Token…") { Task { await ServerTokenAlerts.reset(local) } }
                Button("Rotate Signing Keys") { Task { await ServerTokenAlerts.rotateKeys(local, emergency: false) } }
                Button("Emergency Key Rotation…") { Task { await ServerTokenAlerts.rotateKeys(local, emergency: true) } }
            }
            Text(controls.hasAdminToken
                 ? "There is an admin token. Rotate it with the current one (visor-server admin-token rotate), or reset it here."
                 : "A token for the admin side over REST (Authorization: Bearer), beside the password: for deploys, restarts and backups. "
                    + "Shown once; only its hash is kept.")
                .font(.caption).foregroundColor(.secondary)
        } header: {
            Text("Admin token")
        }
    }

    private func pathsSection(_ controls: ServerControls) -> some View {
        Section {
            let addresses = NetworkAddresses.all().map { NetworkAddress(address: $0.address, interface: $0.name) }
            let scheme = controls.servesTLS ? "https" : "http"
            pathRow("http://127.0.0.1:\(String(controls.port))")
            Text("This Mac: always on, for its own Visor and its agents' tools.").font(.caption).foregroundColor(.secondary)
            Toggle("LAN", isOn: Binding(get: { controls.settings.lan }, set: { send(ServerControlsChange(lan: $0)) }))
            if controls.settings.lan {
                ForEach(addresses.filter { $0.kind == .lan }, id: \.address) { entry in
                    pathRow("\(scheme)://\(entry.address):\(String(controls.port))", note: entry.interface)
                }
            }
            Toggle("VPN", isOn: Binding(get: { controls.settings.vpn }, set: { send(ServerControlsChange(vpn: $0)) }))
            if controls.settings.vpn {
                ForEach(addresses.filter { $0.kind == .vpn }, id: \.address) { entry in
                    pathRow("\(scheme)://\(entry.address):\(String(controls.port))", note: entry.interface)
                }
            }
            Toggle("SSH", isOn: Binding(get: { controls.settings.sshEnabled }, set: { send(ServerControlsChange(sshEnabled: $0)) }))
            if controls.settings.sshEnabled {
                ForEach(controls.sshPaths, id: \.self) { path in pathRow(path) }
                if remoteLogin == false {
                    Text("Remote Login is off on this Mac, so nothing reaches these yet: turn it on in System Settings → General → Sharing.")
                        .font(.caption).foregroundColor(.red)
                } else {
                    Text("Through this Mac's Remote Login, as you: no password asked (the socket file \(VisorServer.socketPath)).")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Toggle("Reverse proxy", isOn: Binding(get: { controls.settings.proxyEnabled }, set: { send(ServerControlsChange(proxyEnabled: $0)) }))
            if controls.settings.proxyEnabled {
                TextField("Its address", text: $publicAddress, prompt: Text(verbatim: "https://proxy.example.com/visor"))
                    .focused($editing, equals: .publicAddress)
                    .onSubmit { apply(.publicAddress) }
                if !controls.settings.publicAddress.isEmpty { pathRow(controls.settings.publicAddress) }
                Text("A proxy, a tunnel or a name with certificates in front of this Mac, scheme and all; clients are told it first, and it is what the connection code carries. One that passes no WebSockets still works: clients poll. Applied on Return, or on leaving the field.")
                    .font(.caption).foregroundColor(.secondary)
            }
            Text("Each path is a way in; what a client must show is the sign-in above. The LAN's and a VPN's addresses change with the network; this list is as it is now.")
                .font(.caption).foregroundColor(.secondary)
            TextField("TLS identity (.p12 file)", text: $tlsPath, prompt: Text("None: plain, or TLS is the front's"))
                .focused($editing, equals: .tlsPath)
                .onSubmit { apply(.tlsPath) }
            SecureField("Its password", text: $tlsPassword)
                .focused($editing, equals: .tlsPassword)
                .onSubmit { apply(.tlsPassword) }
            Text(controls.servesTLS ? "Serving TLS with the identity above." : "Serving plain TCP: TLS, if any, is the front's. A field applies on Return, or on leaving it.")
                .font(.caption).foregroundColor(.secondary)
            if let error = controls.lastError { Text(error).font(.caption).foregroundColor(.red) }
        } header: {
            Text("Network paths")
        }
    }

    private func devicesSection(_ controls: ServerControls) -> some View {
        Section {
            Toggle("Let devices keep messages on disk", isOn: Binding(get: { controls.settings.clientsKeepMessages },
                                                                      set: { send(ServerControlsChange(clientsKeepMessages: $0)) }))
                .accessibilityIdentifier("devices-keep-messages")
            Text(controls.settings.clientsKeepMessages
                 ? "A device keeps the sessions' messages it has seen, so a session opens as last seen and reads back offline."
                 : "A device holds only the pages it shows, in memory, and asks again for those it let go of; what it kept on disk goes the next time it signs in.")
                .font(.caption).foregroundColor(.secondary)
        } header: {
            Text("Devices")
        }
    }

    private func pushSection(_ controls: ServerControls) -> some View {
        Section {
            Text(controls.apnsConfigured
                 ? "Key \(controls.apnsKeyID) is set; \(controls.pushDevices) device\(controls.pushDevices == 1 ? "" : "s") asked for notifications."
                 : "Not set up: phones hear of finished turns only while Visor is open.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Button(keyPEM.isEmpty ? "Choose APNs Key (.p8)…" : "Key chosen") { choosingKey = true }
                Spacer()
                Button("Send Test") { Task { pushMessage = await testPush() } }
                    .disabled(!controls.apnsConfigured)
            }
            TextField("Key ID", text: $keyID)
            TextField("Team ID", text: $teamID)
            Button("Save Key") { Task { await saveKey() } }
                .disabled(keyPEM.isEmpty || keyID.isEmpty || teamID.isEmpty)
            Text("An APNs key from your Apple developer account (Keys → Apple Push Notifications service). It stays in this Mac's keychain. A push says only the session's name and what happened: \"Halo: Goal achieved in 1h45m\".")
                .font(.caption).foregroundColor(.secondary)
            if let pushMessage { Text(pushMessage).font(.caption) }
        } header: {
            Text("Push Notifications")
        }
        .fileImporter(isPresented: $choosingKey, allowedContentTypes: [.item]) { result in
            guard let url = try? result.get() else { return }
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            keyPEM = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            // Apple names the file AuthKey_<key id>.p8.
            let name = url.deletingPathExtension().lastPathComponent
            if name.hasPrefix("AuthKey_") { keyID = String(name.dropFirst(8)) }
        }
    }

    private var generalSection: some View {
        Section {
            if let note = local.note { Text(note).font(.caption) }
            Text(local.mode == .elsewhere
                 ? "Another server answers on this Mac, and Visor is its client: Visor runs no server of its own while it does."
                 : local.mode == .waitingForVolume
                 ? "This Mac's server runs in Visor itself, once the Visor volume holding its data is mounted."
                 : "This Mac's server runs in Visor itself: the eye in the menu bar is it. Quitting Visor stops it, its agents ended; an update restarts it, its agents left running.")
            Toggle("Hide Dock Icon", isOn: Binding(get: { hidesDockIcon }, set: { hides in
                hidesDockIcon = hides
                AppDelegate.setHidesDockIcon(hides)
            }))
            Text("With every window closed, Visor is in the menu bar alone. Off, its Dock icon stays while it runs.")
                .font(.caption).foregroundColor(.secondary)
            if let problem = LocalServer.startsAtLoginProblem {
                Text("Open at Login is for Visor in /Applications: \(problem).").font(.caption).foregroundColor(.secondary)
            } else {
                Toggle("Open at Login", isOn: Binding(get: { local.startsAtLogin }, set: { on in
                    Task { loginProblem = await local.setStartsAtLogin(on) }
                }))
                Text("Visor opens when you log in, and opens again if it crashes (a launchd agent, in Login Items). Changing it restarts Visor.")
                    .font(.caption).foregroundColor(.secondary)
                if let loginProblem { Text(loginProblem).font(.caption).foregroundColor(.red) }
            }
        } header: {
            Text("General")
        }
    }

    /// A change sent to the server; what it refused shown.
    private func send(_ change: ServerControlsChange) {
        Task { if let problem = await local.change(change) { message = problem } }
    }

    /// What was typed in a field, applied: on Return, on leaving the field,
    /// and when the window closes. Only a change is sent: each may start
    /// the listener again.
    private func apply(_ field: EditedField) {
        guard let settings = local.controls?.settings else { return }
        switch field {
        case .publicAddress:
            if settings.publicAddress != publicAddress { send(ServerControlsChange(publicAddress: publicAddress)) }
        case .tlsPath:
            if settings.tlsIdentityPath != tlsPath { send(ServerControlsChange(tlsIdentityPath: tlsPath)) }
        case .tlsPassword:
            // The identity with its password, as Return always applied them.
            guard !tlsPassword.isEmpty else { return }
            send(ServerControlsChange(tlsIdentityPath: tlsPath, tlsPassword: tlsPassword))
        }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { message = "A password is required."; return }
        draft = trimmed
        message = nil
        send(ServerControlsChange(password: trimmed))
    }

    private func testPush() async -> String {
        do {
            try await local.client.sendTestPush()
            return "Sent."
        } catch {
            return VisorAgentServer.problem(error)
        }
    }

    private func saveKey() async {
        do {
            try await local.client.setPushKey(pem: keyPEM, keyID: keyID.trimmingCharacters(in: .whitespaces),
                                              teamID: teamID.trimmingCharacters(in: .whitespaces))
            pushMessage = "Saved."
            keyPEM = ""
            await local.refresh()
        } catch {
            pushMessage = VisorAgentServer.problem(error)
        }
    }

    /// Whether something listens on this Mac's port 22: a connection
    /// tried for a moment.
    private static func sshdAnswers() async -> Bool {
        await withCheckedContinuation { done in
            let connection = NWConnection(host: "127.0.0.1", port: 22, using: .tcp)
            let answered = Mutex(false)
            let finish: @Sendable (Bool) -> Void = { up in
                guard answered.withLock({ was in defer { was = true }; return !was }) else { return }
                connection.cancel()
                done.resume(returning: up)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { finish(false) }
        }
    }

    /// One path's address, selectable, with a Copy button.
    private func pathRow(_ path: String, note: String = "") -> some View {
        HStack {
            Text(path).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            if !note.isEmpty { Text(note).font(.caption).foregroundColor(.secondary) }
            Spacer()
            Button("Copy") { copy(path) }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
