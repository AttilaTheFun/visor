// The Sessions container's Claude sign-in changed to another account
// (docs/containers.md, "Another account"): Claude Code's sign-in there is one
// file for all its agents, but a running agent goes on with the account it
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
// Only an agent that started on the container's own sign-in is moved: not
// the admin container's, a native session's, or one on agent-proxy's shared
// token. The account is compared by the ids Claude Code keeps beside its
// tokens, which a token's refresh leaves as they are. No token is kept, and
// the ids are never logged or shown.

import Foundation
import VisorProtocol

extension VisorServer {
    /// How often the container's sign-in is looked at.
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

    /// The account the Sessions container is signed in to now.
    var containerClaudeAccount: String? {
        containerClaudeCredentialsFile.flatMap { try? Data(contentsOf: $0) }.flatMap(Self.claudeAccount(in:))
    }

    /// The container's sign-in looked at every `accountLookEvery`.
    func keepAgentsOnContainerAccount() {
        accountWatch?.cancel()
        accountWatch = Task { [weak self] in
            while !Task.isCancelled {
                self?.moveAgentsOntoContainerAccount()
                try? await Task.sleep(for: Self.accountLookEvery)
            }
        }
    }

    /// Each agent that started on another account than the container's now:
    /// started again if it is idle, else its session told that it will be.
    func moveAgentsOntoContainerAccount() {
        guard let account = containerClaudeAccount else { return }
        for record in sessions where startedOnAnotherAccount(record, than: account) {
            if canStartAgain(record), record.info.queued.isEmpty, !Self.justSent(record) {
                startOnContainerAccount(record)
            } else if record.info.agentState == .running, record.toldOfAccount != account {
                record.toldOfAccount = account
                let when = record.info.busy ? "when this turn ends" : "once what it is waiting for has ended"
                broadcast(record.apply(.notice(Self.dated("The Sessions container is signed in to another Claude account. This session's agent "
                    + "still uses the one before: it starts again on the new one \(when), or now with Restart Agent."))), session: record)
            }
        }
    }

    /// `record`'s turn has ended: its agent started again if the container
    /// is signed in to another account than it started on. Whether it was:
    /// what waits for it then goes to the new one.
    func moveOntoContainerAccountAtTurnEnd(_ record: SessionRecord) -> Bool {
        // Read only for an agent that could be moved.
        guard record.startedOnAccount != nil, let account = containerClaudeAccount,
              startedOnAnotherAccount(record, than: account), canStartAgain(record) else { return false }
        startOnContainerAccount(record)
        return true
    }

    private func startedOnAnotherAccount(_ record: SessionRecord, than account: String) -> Bool {
        guard let started = record.startedOnAccount, started != account else { return false }
        return !record.info.archived && container(of: record) == .sessions
    }

    /// Whether a restart now would cut nothing short.
    private func canStartAgain(_ record: SessionRecord) -> Bool {
        if let last = record.accountMoved, Date().timeIntervalSince(last) < Self.accountMoveInterval { return false }
        return !record.info.busy && record.info.agentState == .running && !record.held && record.info.pendingApproval == nil
            && record.signIn == nil && !isHandingBack(record.info.id) && SessionRecord.backgroundProcesses(record.info.background).isEmpty
    }

    private func startOnContainerAccount(_ record: SessionRecord) {
        record.accountMoved = Date()
        Self.log("\(record.info.title) (\(record.info.id)): its agent starts again, as the Sessions container is signed in to another Claude account")
        broadcast(record.apply(.notice(Self.dated("The Sessions container is signed in to another Claude account: this session's agent started "
            + "again on it."))), session: record)
        resumeDriven(record, why: "restarting, on the Sessions container's new Claude account, the agent of")
    }
}
