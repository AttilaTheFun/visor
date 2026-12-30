// A container's Claude sign-in changed to another account
// (docs/containers.md, "Another account"): Claude Code's sign-in there is one
// file for all its agents (each container's its own), but a running agent goes on with the account it
// started with, at its limit or not. So each agent is remembered with the
// account it started on, and once the file names another, it starts again on
// that one, on the same conversation, as Restart Agent does:
//
// - At once if it is idle: no turn, no messages or approval waiting, and
//   nothing of its own running in the background, which a restart would end.
// - Otherwise when its turn ends, before what waits for it is given to it;
//   with something in the background, once that has ended. The session is
//   told so meanwhile, once.
// - At most once in `accountMoveInterval`.
//
// An agent that started before its container was signed in is moved onto the sign-in the same
// way once there is one. A native session's never is. The account is compared by the ids Claude Code keeps beside its
// tokens, which a token's refresh leaves as they are. No token is kept, and
// the ids are never logged or shown.
//
// Codex's agents in the Sessions container move the same way, by the account's
// id in Codex's `auth.json` there. Each `/login` there counts as a new sign-in
// too, whichever account it names: one is made again because the one before
// stopped working, and an agent already running may go on with that. Visor's
// own refresh of the sign-in (`codex-refresh`) changes neither.

import Foundation
import VisorProtocol

extension VisorServer {
    /// `startedOnAccount` of an agent whose container wasn't signed in by
    /// itself when it started.
    nonisolated static let noAccountOfItsOwn = ""
    /// How often the containers' sign-ins are looked at.
    nonisolated static let accountLookEvery: Duration = .seconds(30)
    /// How long after an agent started again on another account it is left
    /// alone, whatever the file says.
    nonisolated static let accountMoveInterval: TimeInterval = 600

    /// Whose sign-in `credentials` (Claude Code's `.credentials.json`) is:
    /// its account and organization. Nil when it can't be read or doesn't say.
    nonisolated static func claudeAccount(in credentials: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: credentials)) as? [String: Any],
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let account = oauth["accountUuid"] as? String, !account.isEmpty else { return nil }
        return account + "/" + (oauth["organizationUuid"] as? String ?? "")
    }

    /// The account `placed` is signed in to now.
    func containerClaudeAccount(in placed: PlacedContainer = .sessions) -> String? {
        containerClaudeCredentialsFile(in: placed).flatMap { try? Data(contentsOf: $0) }.flatMap(Self.claudeAccount(in:))
    }

    /// Codex's account in `auth.json`; nil when it can't be read or doesn't say.
    nonisolated static func codexAccount(in auth: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: auth)) as? [String: Any],
              let tokens = object["tokens"] as? [String: Any],
              let account = tokens["account_id"] as? String, !account.isEmpty else { return nil }
        return account
    }

    /// The Sessions container's Codex sign-in now: its account, and which
    /// `/login` there it is of this server's run.
    func containerCodexAccount() -> String? {
        guard let container = sessionsContainer, let folder = containerCodexFolderOnHost(container),
              let account = (try? Data(contentsOf: folder.appendingPathComponent("auth.json"))).flatMap(Self.codexAccount(in:)) else { return nil }
        return "\(account)#\(containerCodexLogins)"
    }

    /// The sign-in an agent of `kind` starts on in `placed` now; nil with none,
    /// and for a kind that isn't moved.
    private func containerAccount(of kind: AgentKind, in placed: PlacedContainer) -> String? {
        switch kind {
        case .claude: containerClaudeAccount(in: placed)
        // Not while a `/login` is under way: Codex writes the file a moment
        // before it says it's done, and each agent would start again twice.
        case .codex: placed == .sessions && !isSigningInToContainerCodex ? containerCodexAccount() : nil
        case .antigravity, .unavailable: nil
        }
    }

    private var isSigningInToContainerCodex: Bool {
        sessions.contains { $0.info.agent == .codex && $0.signIn != nil && container(of: $0) == .sessions }
    }

    /// Each container's sign-in looked at every `accountLookEvery`.
    func keepAgentsOnContainerAccount() {
        accountWatch?.cancel()
        accountWatch = Task { [weak self] in
            while !Task.isCancelled {
                for placed in PlacedContainer.allCases {
                    await self?.lookAtContainerDisk(in: placed)
                    await self?.askAfterNewClaudeCredentials(in: placed)
                    self?.moveAgentsOntoContainerAccount(in: placed)
                    self?.deliverHeldForSignIn(in: placed)
                }
                self?.moveMarkedOntoProgram()
                try? await Task.sleep(for: Self.accountLookEvery)
            }
        }
    }

    /// `claude auth status` asked in `placed` where an agent there started
    /// without a sign-in of the container's, or a session's words wait for
    /// one, and credentials were written since it was last asked: `claude auth login` run by hand there.
    func askAfterNewClaudeCredentials(in placed: PlacedContainer) async {
        guard sessions.contains(where: { $0.info.agent == .claude && ($0.startedOnAccount == Self.noAccountOfItsOwn || $0.heldForSignIn) && container(of: $0) == placed }),
              !containerSignedInByItself(placed), let file = containerClaudeCredentialsFile(in: placed),
              let written = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return }
        if let held = containerClaudeSignIns[placed], written <= held.asked { return }
        await checkContainerClaudeSignIn(in: placed, force: true)
    }

    /// Each agent in `placed` that started on another account than its own
    /// now: started again if it is idle, else its session told that it will
    /// be.
    func moveAgentsOntoContainerAccount(in placed: PlacedContainer = .sessions) {
        // Read once each, however many agents there are.
        let claude = containerAccount(of: .claude, in: placed), codex = containerAccount(of: .codex, in: placed)
        for record in sessions where record.startedOnAccount != nil && container(of: record) == placed {
            guard let account = record.info.agent == .codex ? codex : claude,
                  startedOnAnotherAccount(record, than: account, in: placed) else { continue }
            if canStartAgain(record), record.info.queued.isEmpty, !Self.justSent(record) {
                startOnContainerAccount(record, in: placed)
            } else if record.info.agentState == .running, record.toldOfAccount != account, !record.heldForSignIn {
                record.toldOfAccount = account
                let when = record.info.busy ? "when this turn ends" : "once what it is waiting for has ended"
                broadcast(record.apply(.notice(Self.dated("\(Self.newSignIn(record.info.agent, in: placed)). This session's agent "
                    + "still uses the one before: it starts again on the new one \(when), or now with Restart Agent."))), session: record)
            }
        }
    }

    /// `record`'s turn has ended: its agent started again if the container
    /// is signed in to another account than it started on. Whether it was:
    /// what waits for it then goes to the new one.
    func moveOntoContainerAccountAtTurnEnd(_ record: SessionRecord) -> Bool {
        // Read only for an agent that could be moved.
        guard record.startedOnAccount != nil, let placed = container(of: record), let account = containerAccount(of: record.info.agent, in: placed),
              startedOnAnotherAccount(record, than: account, in: placed), canStartAgain(record) else { return false }
        startOnContainerAccount(record, in: placed)
        return true
    }

    private func startedOnAnotherAccount(_ record: SessionRecord, than account: String, in placed: PlacedContainer) -> Bool {
        guard !record.info.archived, let started = record.startedOnAccount, started != account else { return false }
        // From none, only onto a sign-in known to work.
        return started != Self.noAccountOfItsOwn || record.info.agent == .codex || containerSignedInByItself(placed)
    }

    /// What its sessions are told has changed.
    private nonisolated static func newSignIn(_ kind: AgentKind, in placed: PlacedContainer) -> String {
        kind == .codex ? "\(placed.Named) has a new Codex sign-in" : "\(placed.Named) is signed in to another Claude account"
    }

    /// Whether a restart now would cut nothing short, and none was made just now.
    private func canStartAgain(_ record: SessionRecord) -> Bool {
        if let last = record.accountMoved, Date().timeIntervalSince(last) < Self.accountMoveInterval { return false }
        return restartCutsNothing(record)
    }

    /// Whether its agent runs with nothing under way, asked or waited for.
    func restartCutsNothing(_ record: SessionRecord) -> Bool {
        restartCutsNoTurn(record) && !hasBackground(record)
    }

    /// The same, but for what it has in the background.
    func restartCutsNoTurn(_ record: SessionRecord) -> Bool {
        !record.info.busy && record.info.agentState == .running && !record.held && record.info.pendingApproval == nil
            // Its connection dropped in the middle of a turn: the session's
            // turn ended with it, its agent's perhaps not.
            && (record.process as? HandingBackProcess)?.heardWorking != true
            && record.signIn == nil && !isHandingBack(record.info.id)
    }

    /// Whether its agent has something running in the background, or has yet
    /// to hear that the last of it ended.
    func hasBackground(_ record: SessionRecord) -> Bool {
        !record.agentBackground.isEmpty || hasYetToHear(record)
    }

    /// Whether the last of its background work ended only just now: its agent
    /// hears of it by a turn that is about to begin.
    func hasYetToHear(_ record: SessionRecord) -> Bool {
        record.backgroundEndedAt.map { ContinuousClock.now - $0 < backgroundHeardWithin } ?? false
    }

    private func startOnContainerAccount(_ record: SessionRecord, in placed: PlacedContainer) {
        record.accountMoved = Date()
        Self.log("\(record.info.title) (\(record.info.id)): its agent starts again: \(Self.newSignIn(record.info.agent, in: placed))")
        broadcast(record.apply(.notice(Self.dated("\(Self.newSignIn(record.info.agent, in: placed)): this session's agent started "
            + "again on it."))), session: record)
        resumeDriven(record, why: "restarting, on \(placed.named)'s new \(record.info.agent.title) sign-in, the agent of")
    }
}
