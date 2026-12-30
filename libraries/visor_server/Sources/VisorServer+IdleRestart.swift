// A container restarted once none of its sessions works
// (docs/containers.md, "Restarting when idle"):
//
//   POST /api/container/restart-idle     asked for, by a person's click
//   POST /api/container/cancel-restart   called off
//
// and the admin container's at `/api/container/admin/…`. From then on its
// sessions finish what they do and start no new turn: whatever one is sent,
// by the person, another session or a wake-up, waits in its queue. Once
// none works and none has anything in the background, it restarts, and what
// waited goes over. A session at work may be waiting for the answer of one
// that is held, so it gives up after an hour: what waited goes over then,
// and nothing restarts. It isn't tried again by itself.
//
// Kept in memory alone: Visor's own restart restarts the container too, and
// what waited is in the sessions' stored queues.

import Foundation
import VisorProtocol

extension VisorServer {
    /// Whether `placed`'s sessions are held from starting a turn.
    func holdsTurns(_ placed: PlacedContainer) -> Bool {
        idleRestarts[placed].map { $0.phase != .gaveUp } ?? false
    }

    /// Whether what `record` is sent waits for its container's restart. Its
    /// session is told so, once.
    func waitsForRestart(_ record: SessionRecord) -> Bool {
        guard let placed = container(of: record), holdsTurns(placed), let restart = idleRestarts[placed] else {
            record.heldForRestart = false
            return false
        }
        if !record.heldForRestart {
            record.heldForRestart = true
            broadcast(record.apply(.notice(Self.restartHolds(placed, until: restart.until))), session: record)
        }
        return true
    }

    nonisolated static func restartHolds(_ placed: PlacedContainer, until: Date) -> String {
        "\(placed.Named) restarts as soon as no session in it is working. What's sent here waits for that, and goes over then, or at "
            + "\(until.formatted(date: .omitted, time: .shortened)) at the latest."
    }

    /// Asked for: its sessions held, and watched until none works.
    func restartWhenIdle(_ placed: PlacedContainer) {
        guard !holdsTurns(placed), engine(for: placed) != nil else { return }
        let now = Date()
        Self.log("container: \(placed.named) restarts once none of its sessions works; they start no new turn")
        idleRestarts[placed] = IdleRestart(since: now, until: now.addingTimeInterval(idleRestartTiming.limit))
        idleRestarts[placed]?.watch = Task { [weak self] in await self?.watchForIdle(placed) }
    }

    /// Called off before it began: what waited goes over.
    func cancelIdleRestart(_ placed: PlacedContainer) {
        guard let restart = idleRestarts[placed], restart.phase != .restarting else { return }
        if restart.phase == .waiting { Self.log("container: \(placed.named)'s restart when idle was called off") }
        endIdleRestart(placed)
    }

    /// `restart` run on `placed` now, its sessions held (if they were) until
    /// it is done.
    func restartNow(_ placed: PlacedContainer, _ restart: () async -> ContainerStatus) async -> ContainerStatus {
        if idleRestarts[placed]?.phase == .waiting { idleRestarts[placed]?.phase = .restarting }
        idleRestarts[placed]?.watch?.cancel()
        let status = await restart()
        if holdsTurns(placed) { await seeOldAgentsGone(from: placed, before: status.since) }
        endIdleRestart(placed)
        return status
    }

    /// Waits, ten seconds at most, until the agents that went with
    /// `placed`'s restart are seen to be gone, and their sessions on the way
    /// to the next ones: what waited is for those.
    private func seeOldAgentsGone(from placed: PlacedContainer, before since: Double?) async {
        guard let since else { return }
        let until = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < until, containerRunner.hasAgent(in: placed, startedBefore: since) || hasEndedAgent(in: placed) {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Whether a session of `placed` still counts as running on an agent that
    /// has ended: its next one isn't asked for yet.
    private func hasEndedAgent(in placed: PlacedContainer) -> Bool {
        sessions.contains { record in
            guard !record.info.archived, record.info.agentState == .running, container(of: record) == placed, let agent = record.move?.agent else { return false }
            return !containerRunner.runs(agent)
        }
    }

    /// The hold over, with why where it gave up: what waited goes over, each
    /// session's in the order it came.
    private func endIdleRestart(_ placed: PlacedContainer, gaveUp why: String? = nil) {
        guard var restart = idleRestarts[placed] else { return }
        restart.watch?.cancel()
        restart.watch = nil
        if let why {
            Self.log("container: \(placed.named) wasn't restarted: \(why)")
            restart.phase = .gaveUp
            restart.why = why
            idleRestarts[placed] = restart
        } else {
            idleRestarts[placed] = nil
        }
        for record in sessions where record.heldForRestart && container(of: record) == placed {
            record.heldForRestart = false
            // Where its agent is only starting, that hands it over.
            deliverQueued(record)
        }
    }

    private func watchForIdle(_ placed: PlacedContainer) async {
        while !Task.isCancelled, let restart = idleRestarts[placed], restart.phase == .waiting, let engine = engine(for: placed) {
            let status = await engine.status()
            guard !Task.isCancelled else { return }
            guard status.state == .running else { return endIdleRestart(placed, gaveUp: "it stopped meanwhile.") }
            if placed == .sessions { await refreshBoxes() }
            guard !Task.isCancelled else { return }
            let working = stillWorking(in: placed)
            if working.isEmpty {
                idleRestarts[placed]?.phase = .restarting
                Self.log("container: none of \(placed.named)'s sessions works: it restarts")
                let before = status.since
                let after = await engine.restart()
                // It runs on as it was when what it starts from couldn't be had.
                let failed = after.state != .running ? "it didn't start again: see its errors."
                    : after.since == before ? "what it starts from couldn't be fetched or checked, so it runs on as it was." : nil
                if failed == nil { await seeOldAgentsGone(from: placed, before: after.since) }
                endIdleRestart(placed, gaveUp: failed)
                if after.takesSessions { resumeHeldContainerSessions(in: placed) }
                return
            }
            if Date() >= restart.until {
                let names = working.prefix(3).map { "\($0.name) (\($0.what))" }.joined(separator: ", ") + (working.count > 3 ? " and \(working.count - 3) more" : "")
                return endIdleRestart(placed, gaveUp: "after an hour, still not idle: \(names). What was sent meanwhile has gone to its sessions.")
            }
            try? await Task.sleep(for: idleRestartTiming.look)
        }
    }

    /// The sessions of `placed` that a restart would cut short, and in what:
    /// a box that runs too, whatever its session does.
    func stillWorking(in placed: PlacedContainer) -> [ContainerIdleRestart.Working] {
        let boxed = placed == .sessions ? sessionsWithBoxes() : []
        let boxes = boxed.map { record in
            let names = runningBoxes.filter { $0.session == record.info.id }.map(\.name)
            return ContainerIdleRestart.Working(name: record.displayName, what: "a box runs: " + names.joined(separator: ", "))
        }
        return boxes + sessions.compactMap { record in
            guard !boxed.contains(where: { $0 === record }), !record.info.archived, record.info.agentState == .running, container(of: record) == placed,
                  !restartCutsNothing(record) || Self.justSent(record) else { return nil }
            let background = record.agentBackground
            let what = record.info.pendingApproval != nil ? "waiting for your answer"
                : record.info.busy ? "at work"
                : !background.isEmpty ? "in the background: " + background.prefix(2).joined(separator: ", ")
                    + (background.count > 2 ? " and \(background.count - 2) more" : "")
                : record.signIn != nil ? "signing in" : "at work"
            return ContainerIdleRestart.Working(name: record.displayName, what: what)
        }
    }

    /// How `placed`'s restart when idle stands, for its status.
    func idleRestartStatus(_ placed: PlacedContainer) -> ContainerIdleRestart? {
        guard let restart = idleRestarts[placed] else { return nil }
        return ContainerIdleRestart(phase: restart.phase, since: restart.since.timeIntervalSince1970, until: restart.until.timeIntervalSince1970,
                                    working: restart.phase == .waiting ? stillWorking(in: placed) : [],
                                    held: sessions.filter { $0.heldForRestart && container(of: $0) == placed }.count, why: restart.why)
    }
}
