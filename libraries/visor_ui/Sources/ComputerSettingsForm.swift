// A computer's settings (a Visor server's): its address and password
// (editable, reconnecting on save), its state in words, Reconnect, and
// Forget, a page of Settings (VisorSettingsView).

import SwiftUI
import VisorClient
import VisorPasteboard
import VisorProtocol
import VisorServices

@MainActor
struct ComputerSettingsForm: View {
    var host: AgentServerConnection
    let forget: () -> Void
    @State private var name = ""
    @State private var address = ""
    @State private var password = ""
    @State private var showingAdmin = false
    @State private var authentication = PasswordAuthenticator.name
    /// The connection log as it was when this page opened.
    @State private var log = ""
    /// Whether the computer is reached over its own SSH.
    private var overSSH: Bool { SSHAddress(host.record.address) != nil }

    /// The transport a path is: SSH, HTTPS or HTTP.
    static func transport(of path: String) -> String {
        if SSHAddress(path) != nil { return "SSH" }
        return path.lowercased().hasPrefix("https") ? "HTTPS" : "HTTP"
    }

    /// How the connection signed in: by this device's key over SSH, else
    /// as the record's authenticator says.
    static func signIn(of path: String, record: AgentServerRecord) -> String {
        if SSHAddress(path) != nil { return "This device's SSH key" }
        return AgentServerAuthenticators.all.first { $0.id == record.authentication }?.title ?? "Password"
    }

    var body: some View {
        Form {
            // What the connection is, in plain rows, before anything editable.
            Section {
                LabeledContent("Status", value: host.state.label)
                if host.state == .connected, let path = host.path {
                    LabeledContent("Transport", value: Self.transport(of: path))
                    LabeledContent("Path", value: path)
                    LabeledContent("Sign-in", value: Self.signIn(of: path, record: host.record))
                    LabeledContent("Updates", value: host.live ? "Live" : "Polling")
                }
                if let version = host.serverVersion { LabeledContent("Visor Server", value: version) }
            } header: {
                Text("Connection")
            } footer: {
                if host.state == .connected, !host.live {
                    Text("Polling: this path carries no live channel, so updates arrive a little later.")
                }
            }
            Section {
                TitledField(title: "Name") { TextField("Name", text: $name) }
                TitledField(title: "Address") {
                    TextField("my-mac.tail1234.ts.net, https://… or user@host", text: $address)
                        .autocorrectionDisabled()
                        .keyboardTypeURL()
                }
                AuthenticationRows(address: address.trimmed, authentication: $authentication, secret: $password)
            } header: {
                Text("Computer")
            } footer: {
                if host.state.wantsAuthentication {
                    Text(overSSH
                         ? "The computer refused this device's key, or Visor Server refused the password. Put the key below in the user's authorized keys, check the password, and save."
                         : "This computer does not know this device as its owner's. Type the password its Visor menu bar app shows and save.")
                }
            }
            if overSSH, VisorHost.ssh != nil { DeviceKeySection(host: host) }
            if !overSSH, VisorHost.ssh != nil, !host.sshPaths.isEmpty {
                Section {
                    Button("Use SSH") {
                        if host.useSSH() { address = host.record.address }
                    }
                    .accessibilityIdentifier("use-ssh")
                } footer: {
                    Text("Makes the computer's own SSH the way in: this device's key is handed to the computer over the connection it has now, and the connection made again over SSH, with no password asked from then on.")
                }
            }
            if !host.record.paths.isEmpty || host.path != nil {
                Section {
                    if let path = host.path, path != host.record.address {
                        Text("Reached by \(path)").font(.footnote)
                    }
                    ForEach(host.record.paths, id: \.self) { path in
                        Text(path).font(.footnote.monospaced()).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                } header: {
                    Text("Network paths")
                } footer: {
                    Text("The other ways this computer is reached, as it says: tried in turn when the address above does not answer.")
                }
            }
            Section {
                Button("Save and reconnect", action: save)
                    .disabled(address.trimmed.isEmpty)
                Button("Reconnect") { host.connect() }
                // The account's computers come and go with its sign-in.
                if !host.record.fromAccount {
                    Button("Forget this computer", role: .destructive, action: forget)
                }
            }
            if host.offersRelay {
                Section {
                    Toggle("Carry Agents' Messages", isOn: relay)
                        .accessibilityIdentifier("relay-toggle")
                } header: {
                    Text("Messages between computers")
                } footer: {
                    Text("This device tells the computer which other computers it is connected to and their sessions, so the agents here can message the sessions there, and it carries those messages. No address or password goes from one computer to another. Off: the computer is told nothing by this device.")
                }
            }
            if host.backsUp, host.state == .connected { BackupSection(host: host) }
            if host.state == .connected { ContainerCredentialSection(host: host) }
            if host.state == .connected, ContainerCodexSignInRow.shows(host.container) {
                Section { ContainerCodexSignInRow(status: host.container) }
            }
            // Its admin sessions (0.79): the requests, Deny and Revoke, the trail.
            if host.state == .connected, host.container != nil {
                Section {
                    Button("Admin Sessions…") { showingAdmin = true }
                        .accessibilityIdentifier("admin-sessions")
                        .sheet(isPresented: $showingAdmin) { AdminSessionsView(host: host) }
                }
            }
            ConnectionCodeSection(host: host)
            // What the client did about its connections, to send to
            // whoever is finding out why one was slow.
            Section {
                connectionLogShareLink(log)
                    .accessibilityIdentifier("share-log")
                Button("Copy Connection Log") { Pasteboard.string = log }
                Button("Clear Connection Log", role: .destructive) {
                    ConnectionLog.shared.clear()
                    log = ConnectionLog.shared.text
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Every computer's sign-ins, drops and retries, and the app coming to the front and leaving it, with the time of each. Nothing of any conversation.")
            }
        }
        .insetGroupedForm()
        .onAppear {
            log = ConnectionLog.shared.text
            load()
        }
        .onChange(of: host.record.address) { load() }
    }

    private var relay: Binding<Bool> {
        Binding(get: { host.relayEnabled }, set: { on in host.update { $0.relay = on } })
    }

    /// The fields from the record.
    private func load() {
        name = host.record.name
        address = host.record.address
        password = host.record.secret
        authentication = host.record.authentication
    }

    private func save() {
        host.disconnect()
        host.update { record in
            record.rename(to: name)
            record.address = address.trimmed
            record.secret = password
            record.authentication = authentication
        }
        host.connect()
    }
}
