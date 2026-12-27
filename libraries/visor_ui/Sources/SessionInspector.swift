// The session's inspector, from the title: what it is, where (and another
// folder for it on its computer: Working Directory…), whether it notifies, and the ways out: its agent and model, and what it has used of
// its context and its account's limits.

import SwiftUI
import VisorClient
import VisorPasteboard
import VisorProtocol

@MainActor
struct SessionInspector: View {
    var host: AgentServerConnection
    let session: SessionInfo
    /// Presented as a sheet by the screen (a phone). Only a sheet has a
    /// title and a Done button: a pane is closed from the toolbar's
    /// inspector button.
    let compact: Bool
    /// The size class inside the presentation: compact also where the
    /// screen asked for a pane and the host made a sheet of it anyway (a
    /// portable SwiftUI, in a window too short for a third column).
    @Environment(\.horizontalSizeClass) private var presentedSizeClass
    private var asSheet: Bool { compact || presentedSizeClass == .compact }
    let close: () -> Void
    let archive: () -> Void
    let end: () -> Void
    @State private var title = ""
    /// The session's title as last put in the field: what is typed is a
    /// rename only where it differs from this, so a field left as it was
    /// never renames the session back.
    @State private var shown = ""
    /// The pause after typing before the title is saved.
    @State private var titleSave: Task<Void, Never>?
    /// Working Directory… is open.
    @State private var editingFolder = false

    var body: some View {
        NavigationStack {
            Form {
                Section("About") {
                    TitledField(title: "Title") {
                        TextField(session.agentTitle, text: $title)
                            .onSubmit(saveTitle)
                            // Saved as it is typed (after a pause) and when
                            // the inspector goes, not only on Return: a
                            // sheet swiped away never submits.
                            .accessibilityIdentifier("details-title")
                            .onChange(of: title) {
                                titleSave?.cancel()
                                titleSave = Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 800_000_000)
                                    guard !Task.isCancelled else { return }
                                    saveTitle()
                                }
                            }
                    }
                    LabeledContent("Agent", value: session.agentTitle)
                    LabeledContent("Model", value: host.modelTitle(for: session) + (session.effort.map { " " + AgentCatalog.effortTitle($0) } ?? ""))
                    LabeledContent("Folder", value: session.cwd)
                    // Another folder on its computer, its conversation going
                    // with it: only for a session that runs there, not
                    // archived. One in the Sessions container always runs
                    // from its own folder there.
                    if !session.archived, (session.placement ?? .host) == .host {
                        Button { editingFolder = true } label: { Label("Working Directory…", systemImage: "folder") }
                            .accessibilityIdentifier("details-folder")
                    }
                    LabeledContent("Computer", value: host.record.name.isEmpty ? host.record.address : host.record.name)
                    LabeledContent("State", value: AgentStateButtons.stateTitle(session))
                    // The agent and what it runs, as its host says.
                    if let memory = session.memory { LabeledContent("Memory", value: MigrationSheet.size(Int(clamping: memory))) }
                    // Which agent-wrapper runs it, for a session under one.
                    if let wrapper = session.wrapperVersion { LabeledContent("Wrapper", value: "agent-wrapper " + wrapper) }
                    // To carry the conversation on in the agent's own
                    // interface: end this session, and run this in a
                    // terminal on the computer.
                    if let command = session.resumeCommand {
                        Button { Pasteboard.string = command } label: { Label("Copy resume command", systemImage: "doc.on.doc") }
                            .accessibilityIdentifier("details-copy-resume")
                    }
                }
                // The session's own, kept by its computer: every device
                // follows it. Off mutes a noisy session; its row, its
                // preview and the widget still update.
                // Each kind on its own while they're on, from a server that
                // keeps them (0.82 and later).
                Section {
                    Toggle("Notifications", isOn: Binding(get: { session.notifications },
                                                          set: { host.setNotifications(session.id, on: $0) }))
                        .accessibilityIdentifier("details-notifications")
                    if session.notifications, session.switchesNotificationKinds {
                        ForEach(PushKind.allCases, id: \.self) { kind in
                            Toggle(kind.title, isOn: Binding(get: { !(session.notificationsOff ?? []).contains(kind.rawValue) },
                                                             set: { host.setNotifications(session.id, kind: kind, on: $0) }))
                                .accessibilityIdentifier("details-notify-" + kind.rawValue)
                        }
                    }
                } footer: {
                    Text(session.notifications
                         ? "On every device. Custom ones are what the agent sends you itself. None shows while you have this session open."
                         : "Off: nothing this session does is pushed or notified, on any device. Approvals still wait for you in the app.")
                }
                SessionUsageSection(session: session, account: host.catalog(for: session)?.account)
                SessionMailSection(host: host, session: session)
                if !session.archived {
                    Section {
                        AgentStateButtons(host: host, session: session)
                    }
                }
                Section {
                    Button("Archive", action: archive)
                        .accessibilityIdentifier("details-archive")
                    Button("End session", role: .destructive, action: end)
                        .accessibilityIdentifier("details-end")
                }
            }
            // The system's grouped form, as the pane has it (Compat's
            // paneOnMac), with no frame or margins of its own.
            // Titled only as a sheet: as a pane beside the chat, its title
            // would stand in for the window's, which is the session's.
            .titled("Details", when: asSheet)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                if asSheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: close)
                            .accessibilityIdentifier("details-done")
                    }
                }
            }
        }
        .sheet(isPresented: $editingFolder) { WorkingDirectorySheet(host: host, session: session) }
        .onAppear {
            title = session.title
            shown = session.title
        }
        // The account's limits as they stand now, not as a turn last left
        // them: each time the inspector shows a session.
        .task(id: session.id) { if session.route == nil { host.refreshAccount(session.agent) } }
        // Renamed elsewhere (the sidebar, another device): the field
        // follows, unless a name of the user's own is being typed in it.
        .onChange(of: session.title) {
            if title == shown { title = session.title }
            shown = session.title
        }
        .onDisappear {
            titleSave?.cancel()
            saveTitle()
        }
    }

    /// Renames the session to what is typed, when the user typed a new name.
    private func saveTitle() {
        let trimmed = title.trimmed
        guard !trimmed.isEmpty, trimmed != session.title, title != shown else { return }
        host.rename(session.id, title: trimmed)
    }
}
