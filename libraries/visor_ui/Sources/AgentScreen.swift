// A session's page: AgentUI's AgentView over the session's transcript, as
// synced from the computer's record. The composer's pills attach files,
// open the model sheet (model, effort, approval mode) and show a goal, a
// loop or queued messages; Stop interrupts the turn on the computer.

import AgentUI
import NavigationUI
import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct AgentScreen: View {
    var host: AgentServerConnection
    let sessionID: String
    private let transcript: SessionTranscript
    /// The agent's questions open, and the last request opened on its own.
    @State private var answering = false
    @State private var questionsOffered: String?
    @State private var draft = ""
    /// The time the line under the thread counts from while the agent
    /// compacts its context: moved on every ten seconds then, else still.
    @State private var now = Date()
    @State private var showModels = false
    /// The goal whose words are being shown, with a way to clear it.
    @State private var goalShown: String?
    @State private var loopShown = false
    /// Pictures chosen for the next message, already on the computer.
    @State private var attachments: [PickedImage] = []
    /// An attachment about to be sent, as a file for the system's preview.
    @State private var previewFile: URL?
    /// The attach source open (files, the photo library, the camera).
    @State private var attachSource: AttachSource?
    /// The window's one trailing pane (VisorRootView's): this session's
    /// details open there, in Settings' place.
    @Environment(\.trailingPane) private var trailingPane
    /// Whether the host shows Visor (EnvironmentValues+VisorShown).
    /// The screen has appeared, and is counted among the session's screens
    /// (AgentServerConnection.subscribe): counted only while it has
    /// appeared and the host shows it, once.
    @State private var appeared = false
    @State private var counted = false
    /// A fork or branch whose ✕ was tapped, while the person confirms.
    @State private var ending: SubSession?
    /// The composer has the keyboard: taken down before a command opens a
    /// page over the chat, which would give it back under the keyboard.
    @FocusState private var composerFocused: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The session was ended from here: the screen has nothing left to show.
    /// Held by the caller across its passes, not a closure, so the screen
    /// compares equal when its computer and session are the same: given a
    /// closure, the whole chat was evaluated again on every pass of the
    /// root (each change to the sidebar's sessions, from any session).
    let ended: ViewAction
    /// Opens another page in the window: a fork, a branch, the side
    /// questions, or the session this one was made from.
    let open: SelectionAction

    /// `ended` nil: nothing to do when the session is ended here. (Made in
    /// the body, not as a default argument: compiled in the Swift 5 mode, a
    /// default argument is not on the main actor, and the action is.)
    init(host: AgentServerConnection, sessionID: String, ended: ViewAction? = nil, open: SelectionAction? = nil) {
        self.host = host
        self.sessionID = sessionID
        self.ended = ended ?? ViewAction()
        self.open = open ?? SelectionAction()
        self.transcript = host.transcript(for: sessionID)
    }

    /// The session as the computer lists it, through the transcript: told
    /// with the thread's own changes, not each time the list changes.
    private var info: SessionInfo? { transcript.info }

    /// This session, as the trailing pane names it.
    private var selection: SessionSelection { SessionSelection(serverID: host.id, sessionID: sessionID) }

    /// This session's details in the window's trailing pane, or closed if
    /// they are open (Settings, open there, gives way).
    /// Counted as on screen: the session's sync and state go on.
    private func count() {
        guard appeared, !counted else { return }
        counted = true
        host.subscribe(sessionID)
    }

    /// No longer on screen: a little later the session is let go of.
    private func uncount() {
        guard counted else { return }
        counted = false
        host.leave(sessionID)
    }

    private func toggleDetails() {
        trailingPane.wrappedValue = trailingPane.wrappedValue == .session(selection) ? nil : .session(selection)
    }

    /// The composer's words before anything is typed: what the agent is
    /// waiting for, when it is not simply the next message.
    private var placeholder: String {
        if transcript.signIn != nil { return "Paste the sign-in code…" }
        if info?.agent.startable == false { return "This session's agent is no longer available" }
        if info?.agentState == .stopped { return "The agent is stopped: messages wait until it starts…" }
        return "Message \(info?.agentTitle ?? "the agent")…"
    }

    /// While a draft is a slash and the start of a command's name, the
    /// commands it could be, best first: names that begin with what is
    /// typed, then names that hold it. Asked by the composer as the draft
    /// changes: this screen does not read the draft, so typing does not
    /// redraw it (or the thread).
    static func suggestions(for draft: String, from commands: [SlashCommand]) -> [AgentSuggestion] {
        guard let typed = commandPrefix(draft) else { return [] }
        let sorted = commands.sorted { $0.name.lowercased() < $1.name.lowercased() }
        let starting = sorted.filter { $0.name.lowercased().hasPrefix(typed) }
        let holding = typed.isEmpty ? [] : sorted.filter { !$0.name.lowercased().hasPrefix(typed) && $0.name.lowercased().contains(typed) }
        return (starting + holding).prefix(40).map { command in
            AgentSuggestion(text: "/\(command.name) ", title: "/" + command.name,
                            detail: command.description.isEmpty ? command.argumentHint : command.description)
        }
    }

    /// What follows the slash of a draft that is only a slash command's
    /// name so far ("/co" → "co"), in lower case; nil otherwise.
    static func commandPrefix(_ draft: String) -> String? {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return nil }
        return String(draft.dropFirst()).lowercased()
    }

    var body: some View {
        chat
        // On the Mac, no minimum width of the chat's own (Compat.swift).
        .chatColumn()
        // Screenshot and UI tests: the new-rows pill stays until tapped, so a
        // test on a slow machine still finds it (4 s otherwise).
        .environment(\.newRowsPillSeconds, VisorFixture.active ? 600 : 4)
        // The title is the session's; the inspector opens from an explicit
        // button, a pane beside the chat where there is room, a sheet on a
        // phone.
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // Titled, as Settings' gear is: the toolbar's overflow
                // menu names it when the window is too narrow for it.
                Button { toggleDetails() } label: {
                    Label("Session Details", systemImage: "info.circle")
                }
                .help("Session Details")
                .accessibilityIdentifier("session-title")
            }
        }
        .confirmationDialog("End \(ending?.title ?? "it")?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }),
                            titleVisibility: .visible) {
            Button("End \(ending?.kind.label ?? "Session")", role: .destructive) {
                if let ending { host.end(ending.id) }
                ending = nil
            }
            Button("Cancel", role: .cancel) { ending = nil }
        } message: {
            Text("Its agent stops, and it leaves Visor. The agent keeps its conversation on the computer, to resume there."
                 + VisorRootView.boxesExplanation(host.transcript(for: ending?.id ?? "").info))
        }
        .navigationTitle(sessionTitle)
        .toolbarTitleDisplayMode(.inline)
        // The draft is kept as it is typed, and taken up again when the
        // session is opened again (SavedDrafts).
        .onAppear { if draft.isEmpty { draft = SavedDrafts.draft(server: host.record.id, session: sessionID) } }
        // Kept by a view of its own that reads the draft: read here (an
        // onChange of it), each keystroke evaluated the whole screen again.
        .background(DraftKeeper(draft: $draft, server: host.record.id, session: sessionID))
        // Words dictated for this session from outside the composer (the Mac's voice shortcut), after the draft.
        .background(DictatedTaker(draft: $draft, server: host.record.id, session: sessionID))
        // The time the agent has been compacting its context, or has been
        // quiet, in the line under the thread: every ten seconds, and
        // nothing otherwise.
        .task(id: transcript.turnState.timed) {
            // The same time in every picture.
            if VisorFixture.active, let since = transcript.turnState.timed {
                now = Date(timeIntervalSince1970: since + VisorFixture.timedFor)
                return
            }
            while transcript.turnState.timed != nil, !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
        // Left: a little later its rows go from memory (the cache keeps
        // them) and its sync stops, unless it is shown again first.
        .onDisappear {
            appeared = false
            uncount()
        }
        // Let go of while shown all the same: taken up again, rather than
        // left saying it is loading.
        .onChange(of: transcript.loaded) { _, loaded in if !loaded, counted { host.takeUp(sessionID) } }
        .onAppear {
            appeared = true
            count()
            // Screenshot tests: the inspector or the model picker, open —
            // once the screen has arrived and the thread has settled on
            // its last row (its second scroll comes 0.3 s after the rows),
            // so the chat behind a sheet is the same every run.
            let screen = VisorFixture.screen
            let inspector = screen == "inspector" || screen == "inspector-container"
            if inspector || screen == "models" || screen == "model-refused" {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    await VisorFixture.standing()
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) {
                        if inspector { trailingPane.wrappedValue = .session(selection) } else { showModels = true }
                    }
                }
            }
        }
        // What the user is told about the session (a fork found, a command
        // the agent's memory limit stopped, where it moved from).
        .alert(info?.title ?? "Session", isPresented: Binding(get: { transcript.notice != nil && info?.otherBranch == nil },
                                                               set: { if !$0 { host.acknowledge(sessionID) } })) {
            Button("OK") { host.acknowledge(sessionID) }
        } message: {
            Text(transcript.notice ?? "")
        }
        // Signing Claude Code in again (`/login`): its page, to open here,
        // and the code it shows asked for when the user is back.
        .signInToClaude(host: host, sessionID: sessionID, agent: info?.agent, transcript: transcript)
        // The conversation went on elsewhere, beside the branch shown: the
        // user chooses which to carry on.
        .alert("This Conversation Went On Elsewhere", isPresented: Binding(get: { info?.otherBranch != nil }, set: { _ in })) {
            Button("Keep This Branch", role: .cancel) { host.keepBranch(sessionID) }
            Button("Continue That Branch") { host.continueBranch(sessionID) }
        } message: {
            Text(Self.otherBranchWords(info?.otherBranch))
        }
    }

    /// What the choice between branches says of the other one.
    static func otherBranchWords(_ prompt: String?) -> String {
        let latest = (prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let named = latest.isEmpty ? "" : " Its latest message: “\(latest.count > 140 ? String(latest.prefix(140)) + "…" : latest)”."
        return "Another Claude Code carried this conversation on, on a branch beside the one shown here.\(named) "
            + "Keep this branch, and your next message carries it on, or continue that one: Visor reads it and its agent resumes there."
    }

    private var chat: some View {
        AgentView(
            messages: rows,
            // One line under the thread: where the turn stands (sending,
            // thinking, responding, waiting on what), or the path to the
            // computer when it is down, which says more.
            status: connectionStatus == nil ? Self.turnLine(transcript.turnState) : [],
            activity: connectionStatus ?? transcript.turnState.words(at: now, startsOver: info?.agent == .claude),
            error: transcript.error ?? transcript.unsentWords,
            emptyTitle: transcript.loaded ? (info?.archived == true ? "Archived" : "What should we do?") : "Loading…",
            emptyBody: transcript.loaded
                ? "Write the first message below; \(info?.agentTitle ?? "the agent") starts in \(info?.cwd ?? "its directory")."
                : "Fetching the transcript from \(host.record.name).",
            draft: $draft,
            placeholder: placeholder,
            busy: transcript.busy,
            // The send button spins only for what is not in the thread yet.
            sending: transcript.sending.contains { !$0.shown },
            attachmentCount: attachments.count,
            send: send,
            stop: { host.stop(sessionID) },
            steer: {
                // Queued first, then the turn is cut short: the host hands
                // the queue over as soon as the agent falls idle, so there
                // is no race between stopping and saying it.
                send()
                host.stop(sessionID)
            },
            loadEarlier: transcript.hasEarlier ? { host.loadEarlier(sessionID) } : nil,
            // Rows far below the reader aren't in `rows`: more as they are
            // read down to, and all of them for a message sent.
            loadLater: transcript.endsShort ? { host.showLater(sessionID) } : nil,
            goToEnd: { host.showEnd(sessionID) },
            newBelow: transcript.newBelow,
            // Read when the draft asks for them, not here: read here, their
            // coming (after the screen opened) was a pass of the whole chat.
            suggestions: { [host, sessionID] draft in Self.suggestions(for: draft, from: host.sessionCommands[sessionID] ?? []) },
            pick: { draft = $0.text },
            dictation: DictationBridge.installed,
            subSessions: SubSessionList.items(of: info, children: transcript.children),
            openSubSession: { [open, host, sessionID] item in
                open(SubSessionList.selection(of: item, under: SessionSelection(serverID: host.id, sessionID: sessionID)))
            },
            endSubSession: { [host, sessionID] item in
                // Side questions and a subagent's row go at once; a fork or
                // branch, a session of its own, is asked about.
                if item.id == SubSessionList.sideID {
                    host.endSide(sessionID)
                } else if item.id.hasPrefix(SubSessionList.subagentPrefix) {
                    host.closeSubagent(sessionID, agent: String(item.id.dropFirst(SubSessionList.subagentPrefix.count)))
                } else {
                    ending = item
                }
            },
            focus: $composerFocused,
            branchFromHere: branchFromHere,
            // Once the reader stops: rows far above and below them are let go of.
            viewport: { [host, sessionID] viewport in host.reading(sessionID, top: viewport.topID, bottom: viewport.bottomID) },
            // What came while the app was in the background, or in a
            // catch-up's pages: one jump to the end, not eased in.
            catchUp: transcript.caughtUp
        ) {
            if let approval = transcript.pendingApproval {
                ApprovalControls(request: approval, host: host, sessionID: sessionID, answering: $answering)
            } else if let info, VisorFixture.screen != "settings-plain" {
                // (The Mac proof's "settings-plain": the composer with none of
                // these, beside Settings, to tell them from the rest.)
                // Pictures, before anything else in the row: what you are
                // about to say, then how it is being said.
                // A phone asks where from; a Mac or a browser goes
                // straight to files.
                if Self.offersAttachMenu {
                    Menu {
                        if Self.canTakePhotos {
                            Button("Camera", systemImage: "camera") { attachSource = .camera }
                        }
                        Button("Photo Library", systemImage: "photo.on.rectangle") { attachSource = .library }
                        Button("Files", systemImage: "folder") { attachSource = .files }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .agentSoftCircleButton()
                    .accessibilityLabel("Attach")
                    .accessibilityIdentifier("attach")
                } else {
                    Button { attachSource = .files } label: { Image(systemName: "plus") }
                        .agentSoftCircleButton()
                        .accessibilityLabel("Attach files")
                        .accessibilityIdentifier("attach")
                }
                // The model, as the Claude app's pill: tap to change it or the effort.
                let fallback = host.fallbackModel(for: info)
                Button { showModels = true } label: {
                    // "Opus 5 High": the model, then how hard it is being
                    // asked to think, in grey so the two read apart. After
                    // a fallback, the model the turn ran on, marked; one the
                    // agent refused, marked too.
                    let effort = Text(info.effort.map { " " + AgentCatalog.effortTitle($0) } ?? "").foregroundColor(.secondary)
                    if info.modelRefused != nil {
                        Text("\(Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundColor(.orange)) \(fallback?.title ?? host.modelTitle(for: info))\(effort)")
                    } else if let fallback {
                        Text("\(Text(Image(systemName: "arrow.down.circle.fill")).foregroundColor(.orange)) \(fallback.title)\(effort)")
                    } else {
                        Text("\(host.modelTitle(for: info))\(effort)")
                    }
                }
                .lineLimit(1)
                .agentPillButton()
                .accessibilityLabel(info.modelRefused != nil ? "Model: \(host.modelTitle(for: info)) not applied" : fallback.map { "Model: fell back to \($0.title) from \(host.modelTitle(for: info))" } ?? "Model")
                .accessibilityIdentifier("model")
                // What the agent keeps working toward, or wakes itself for:
                // there for as long as it lasts.
                if let goal = info.goal {
                    // A glyph, not words: the row is a phone's width, and the
                    // model's name needs it more. Tapped, it says what it is.
                    Button { goalShown = goal } label: {
                        Image(systemName: "flag.fill")
                    }
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
                    .agentPillButton()
                    .accessibilityLabel("Goal: " + goal)
                    .accessibilityIdentifier("goal")
                }
                if info.loopWake != nil || info.loopCron != nil {
                    Button { loopShown = true } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
                    .agentPillButton()
                    .accessibilityLabel("Looping")
                    .accessibilityIdentifier("loop")
                }
                // What the computer never took: in the thread still, to be
                // sent again or let go of, never dropped unsaid.
                if !transcript.unsent.isEmpty {
                    let count = transcript.unsent.count
                    Menu {
                        Button { host.resend(sessionID) } label: {
                            Label(count == 1 ? "Send it again" : "Send all \(count) again", systemImage: "arrow.clockwise")
                        }
                        Button(role: .destructive) { host.discardUnsent(sessionID) } label: {
                            Label(count == 1 ? "Discard it" : "Discard all \(count)", systemImage: "trash")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.circle").font(.caption)
                            AgentPillLabel("Not sent")
                        }
                    }
                    .foregroundColor(.red)
                    .agentPillButton()
                    .accessibilityLabel(count == 1 ? "A message was not sent" : "\(count) messages were not sent")
                    .accessibilityIdentifier("unsent")
                }
                // What the user has said while the agent works. It goes
                // over when the turn ends; this is how to jump the queue
                // or think better of it.
                if !info.queued.isEmpty {
                    Menu {
                        Button { host.stop(sessionID) } label: {
                            Label("Send now (interrupts the turn)", systemImage: "forward.end")
                        }
                        Button(role: .destructive) { host.unqueue(sessionID) } label: {
                            Label(info.queued.count == 1 ? "Discard it" : "Discard all \(info.queued.count)", systemImage: "trash")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock").font(.caption)
                            AgentPillLabel(info.queued.count == 1 ? "1 queued" : "\(info.queued.count) queued")
                        }
                    }
                    .agentPillButton()
                    .accessibilityLabel("Queued messages")
                    .accessibilityIdentifier("queued")
                }
            }
        } attachments: {
            ForEach(attachments) { picked in
                AgentAttachmentTile(remove: { attachments.removeAll { $0.id == picked.id } },
                                    open: { previewFile = picked.temporaryFile() }) {
                    if picked.isVideo {
                        // A frame of it, marked as a video.
                        ZStack {
                            if let thumbnail = picked.thumbnail {
                                Base64Image(base64: thumbnail, key: picked.id + "#frame")
                            } else {
                                Color.secondary.opacity(0.15)
                            }
                            Image(systemName: "play.circle.fill")
                                .font(.title3)
                                .foregroundColor(.white)
                                .shadow(radius: 2)
                        }
                    } else if AttachmentKind.isImage(picked.name) {
                        Base64Image(base64: picked.base64, key: picked.id)
                    } else {
                        // Any other file: what it is called.
                        VStack(spacing: 4) {
                            Image(systemName: "doc").font(.title3).foregroundColor(.secondary)
                            Text(picked.name).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                        }
                        .padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.secondary.opacity(0.12))
                    }
                }
            }
        }
        .attachmentPickers($attachSource, onPick: attach)
        .filePreview($previewFile)
        // Files dropped on the chat are attached, as if picked.
        .attachmentDrop(onPick: attach)
        .alert("Goal", isPresented: Binding(get: { goalShown != nil }, set: { if !$0 { goalShown = nil } })) {
            Button("Clear Goal", role: .destructive) { host.sendMessage(sessionID, text: "/goal clear") }
            Button("OK", role: .cancel) {}
        } message: {
            Text((goalShown ?? "") + "\n\nThe agent keeps working until this is met.")
        }
        .alert("Loop", isPresented: $loopShown) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(info?.loopCron.map { "The agent runs again on the schedule \($0)." }
                 ?? "The agent has set itself to wake and carry on.")
        }
        .sheet(isPresented: $showModels) {
            if let info { ModelSheet(host: host, session: info) }
        }
        // The agent's questions: open on their own when they come, once
        // each, and closed when they are answered elsewhere.
        .sheet(isPresented: $answering) {
            if let approval = transcript.pendingApproval, approval.questions?.isEmpty == false {
                QuestionSheet(request: approval, host: host, sessionID: sessionID)
            }
        }
        .onAppear { offerQuestions() }
        .onChange(of: transcript.pendingApproval?.id) { _, _ in offerQuestions() }
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                // Super Compact's cut-over: the session that carries this
                // one on, and the one this carries on, each a tap away.
                if let next = info?.continuedAs {
                    continuation("Continued as", next, id: "continued-as")
                } else if info?.archived == true {
                    Text("Archived — a message resumes it")
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
                if let previous = info?.continuedFrom {
                    continuation("Continued from", previous, id: "continued-from")
                }
            }
            .padding(.top, 6)
        }
    }

    /// A row linking to the session `other`, "Continued as “…”" or
    /// "Continued from “…”": opened in the window when tapped.
    private func continuation(_ words: String, _ other: String, id: String) -> some View {
        let title = host.sessions.first { $0.id == other }?.title ?? other
        return Button { open(.session(SessionSelection(serverID: host.id, sessionID: other))) } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.turn.up.right.circle")
                Text("\(words) “\(title)”")
                Image(systemName: "chevron.right").font(.caption2)
            }
            .font(.caption)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(words) “\(title)”")
        .accessibilityIdentifier(id)
    }

    /// Opens the agent's questions when a new request asks some (once
    /// each), and closes them when none waits any more.
    private func offerQuestions() {
        guard let approval = transcript.pendingApproval, approval.questions?.isEmpty == false else {
            answering = false
            return
        }
        guard approval.id != questionsOffered else { return }
        questionsOffered = approval.id
        answering = true
    }

    /// The path to the computer, when it is not open: shown where the
    /// turn's status goes, under the thread, rather than floating over it.
    private var connectionStatus: String? {
        switch host.state {
        case .connected: nil
        case .connecting: host.record.everConnected ? "Reconnecting…" : "Connecting…"
        case .offline: "Reconnecting…"
        case .failed(let reason): "Connection failed: \(reason)"
        case .needsAuthentication: "The computer wants its password — see Computer Settings"
        case .disconnected: "Not connected"
        }
    }

    /// The record's rows, each under the id it keeps through its copies.
    /// Then what was just sent to an idle agent: in the thread at once,
    /// under the id its copy in the record takes over, so the row stays
    /// where it is when the record catches up; then what the agent was
    /// handed from the queue and has not written down yet. The reply being
    /// written is not drawn: it is the line under the thread
    /// ("Responding…") until its row syncs.
    private var rows: [TranscriptMessage] {
        let held = transcript.shownEntries.map { TranscriptMessage($0, host: host.id, id: transcript.displayID(of: $0)) }
        // What comes after the record's last row comes after rows not drawn.
        if transcript.endsShort { return held }
        return held
            + transcript.sending.filter(\.shown).map { TranscriptMessage($0.entry, host: host.id, id: $0.id) }
            + transcript.deliveredEntries.map { TranscriptMessage($0, host: host.id, id: $0.id) }
    }

    /// The turn's line, with its work's symbol (a shell, a monitor, a
    /// subagent, a tool) when it waits on one: the status row shows a
    /// running item's words and symbol, and the plain words (`activity`)
    /// otherwise.
    static func turnLine(_ turn: TurnState) -> [ActivityItem] {
        guard let work = turn.work, let words = turn.words else { return [] }
        return [ActivityItem(StatusItem(id: "turn", kind: work, label: words, running: true))]
    }

    private var sessionTitle: String {
        info.map { $0.title.isEmpty ? $0.agentTitle : $0.title } ?? "Session"
    }

    /// Puts what was picked on the computer as it is chosen: by the time
    /// the message goes, the agent already has somewhere to look.
    private func attach(_ picked: [PickedImage]) {
        Task {
            for var file in picked {
                if file.isVideo { file.thumbnail = await VideoThumbnail.png(videoBase64: file.base64, name: file.name) }
                file.path = try? await host.upload(base64: file.base64, name: file.name)
                if file.path != nil { attachments.append(file) }
            }
        }
    }

    private func send() {
        let text = draft.trimmed
        let paths = attachments.compactMap(\.path)
        guard !text.isEmpty || !paths.isEmpty else { return }
        // `/btw`, `/fork` and `/branch` open what they make.
        if paths.isEmpty, let command = SubSessionCommand(text) {
            draft = ""
            SavedDrafts.clear(server: host.record.id, session: sessionID)
            perform(command)
            return
        }
        draft = ""
        SavedDrafts.clear(server: host.record.id, session: sessionID)
        attachments = []
        // The pictures travel beside the words: the transcript shows them,
        // and the host names their paths to the agent.
        host.sendMessage(sessionID, text: text, images: paths)
    }
}

extension AgentScreen {
    /// A side question is asked and its page opened; a fork or branch is
    /// made and opened once the computer has it.
    func perform(_ command: SubSessionCommand) {
        let here = SessionSelection(serverID: host.id, sessionID: sessionID)
        composerFocused = false
        switch command {
        case .side(let question):
            if let question { host.askSide(sessionID, question: question) }
            open(.side(here))
        case .fork(let prompt):
            Task { if let id = try? await host.fork(sessionID, origin: .fork, prompt: prompt) { open(.session(SessionSelection(serverID: here.serverID, sessionID: id))) } }
        case .branch(let name):
            Task { if let id = try? await host.fork(sessionID, origin: .branch, title: name) { open(.session(SessionSelection(serverID: here.serverID, sessionID: id))) } }
        }
    }

    /// Branch from Here, where the agent branches at a row: Claude Code's
    /// alone (`--resume-session-at`).
    var branchFromHere: ((String) -> Void)? {
        guard info?.agent == .claude, info?.archived != true else { return nil }
        return { row in branch(from: row) }
    }

    /// Branch from Here on a reply: a branch through the end of its turn,
    /// opened once the computer has it. The row goes by the id it is shown
    /// under, which the computer's may have replaced.
    func branch(from row: String) {
        composerFocused = false
        let at = transcript.entries.first { transcript.displayID(of: $0) == row }?.id ?? row
        Task {
            if let id = try? await host.fork(sessionID, origin: .branch, at: at) {
                open(.session(SessionSelection(serverID: host.id, sessionID: id)))
            }
        }
    }
}

/// Keeps the draft as it is typed (SavedDrafts): a view of its own reading
/// it, so the screen around it does not.
private struct DraftKeeper: View {
    @Binding var draft: String
    let server: String
    let session: String

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: draft) { _, now in SavedDrafts.keep(now, server: server, session: session) }
    }
}

/// Takes words dictated for this session from outside its composer
/// (VisorStore.dictated, the Mac's voice shortcut) into its draft, after what's
/// there: a view of its own, so the screen doesn't read the store's field.
private struct DictatedTaker: View {
    @Environment(VisorStore.self) private var store
    @Binding var draft: String
    let server: String
    let session: String

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: store.dictated, initial: true) { _, dictated in
                guard let dictated, dictated.server == server, dictated.session == session else { return }
                store.dictated = nil
                guard !dictated.text.isEmpty else { return }
                draft = draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") ? draft + dictated.text : draft + " " + dictated.text
            }
    }
}
