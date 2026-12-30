// Claude Code and Codex updated in the Sessions container without a new image
// (docs/containers.md, "Updating Claude Code and Codex"), each step a
// person's click in Settings:
//
//   GET  /api/container/programs                       how each stands
//   POST /api/container/programs/<program>/install     {"text": "<version>"}
//   POST /api/container/programs/<program>/previous    the version before
//   POST /api/container/programs/<program>/image       the image's own
//   POST /api/container/programs/<program>/restart     the idle agents
//
// Every REST route refuses an agent's token, and no tool of Visor's does any
// of it. What's fetched and how it's checked is the container's own
// (SessionsContainer.fetchProgram). An installed version is what agents
// started from then on run; one that runs keeps its own until it starts
// again. Restarting first tries the version in a session of its own, a whole
// turn, then starts the idle agents again one at a time, each only once the
// one before runs; one at work moves when its turn ends.

import Foundation
import VisorProtocol

extension VisorServer {
    /// What's known of a program besides what the container has.
    struct ProgramLook {
        var newest: String?
        var askedNewest: Date?
        var installing: String?
        var restarting = false
        var problem: String?
        /// The session a version failed in, left to be looked at.
        var trial: String?
    }

    /// The agents whose programs can be updated, and the version of each this
    /// Visor was tested with: its image's (tools/containers/visor-agent/Dockerfile).
    nonisolated static let testedPrograms: [(agent: AgentKind, version: String)] = [(.claude, "2.1.356"), (.codex, "0.180.0")]

    /// How long the newest version's number stands.
    nonisolated static let newestProgramFresh: TimeInterval = 60 * 60

    enum ProgramAction: String { case install, previous, image, restart }

    func routeContainerPrograms(_ request: HTTPRequest, parts: [String], respond: @escaping (HTTPResponse) -> Void) {
        if request.method == "GET", parts.count == 2 {
            Task { respond(await programsAnswer(lookingUp: true)) }
            return
        }
        guard request.method == "POST", parts.count == 4, let agent = Self.testedPrograms.first(where: { $0.agent.tool == parts[2] })?.agent,
              let action = ProgramAction(rawValue: parts[3]) else { return respond(HTTPResponse(404, "{\"error\":\"not found\"}")) }
        let version = Envelope.decodeBody(request.body).text
        Task {
            if let refusal = await programAct(action, agent, version: version) {
                return respond(HTTPResponse(409, Envelope.error(refusal.reason).encoded()))
            }
            respond(await programsAnswer(lookingUp: false))
        }
    }

    private func programsAnswer(lookingUp: Bool) async -> HTTPResponse {
        let programs = await containerProgramsNow(lookingUp: lookingUp)
        return .json(JSONValue.object(["programs": .array(programs.map(\.json))]).encoded())
    }

    /// How each program stands in the container; none while it doesn't run.
    /// The newest versions' numbers are asked for in the background, when
    /// `lookingUp` (Settings is open) and it's due.
    func containerProgramsNow(lookingUp: Bool) async -> [ContainerAgentProgram] {
        guard let container = sessionsContainer, await container.status().state == .running else { return [] }
        let there = await container.programs()
        return Self.testedPrograms.compactMap { agent, tested in
            guard let programs = there[agent.tool] else { return nil }
            if lookingUp { lookUpNewest(agent, in: container) }
            let look = programLooks[agent] ?? ProgramLook()
            var program = ContainerAgentProgram(agent: agent, programs: programs, tested: tested)
            let previous = settings.container?.agentPrograms[agent.tool]?.previous
            program.previous = previous.flatMap { programs.fetched.contains($0) && $0 != programs.chosen ? $0 : nil }
            program.newest = look.newest
            program.installing = look.installing
            program.restarting = look.restarting
            program.problem = look.problem
            program.trial = look.trial.flatMap { session($0)?.info.archived == false ? $0 : nil }
            let others = sessionsOnAnother(agent, than: program.inUse)
            program.idle = others.filter(canMoveNow).count
            program.working = others.count - program.idle
            return program
        }
    }

    private func lookUpNewest(_ agent: AgentKind, in container: any SessionsContainer) {
        let look = programLooks[agent] ?? ProgramLook()
        if let asked = look.askedNewest, abs(Date().timeIntervalSince(asked)) < Self.newestProgramFresh { return }
        programLooks[agent, default: ProgramLook()].askedNewest = Date()
        Task { [weak self] in
            // Not had: what was known stands, and it's asked again later.
            guard let newest = try? await container.newestProgram(agent.tool) else { return }
            self?.programLooks[agent, default: ProgramLook()].newest = newest
        }
    }

    // MARK: Installing and choosing

    /// `action` done, or begun; why not otherwise.
    func programAct(_ action: ProgramAction, _ agent: AgentKind, version: String? = nil) async -> AgentJobRefusal? {
        guard let container = sessionsContainer else { return AgentJobRefusal(Self.noContainerEngine) }
        let status = await container.status()
        guard status.takesSessions else { return AgentJobRefusal(Self.containerRefusal(status)) }
        guard status.state == .running, let programs = await container.programs()[agent.tool] else {
            return AgentJobRefusal("Start the Sessions container first.")
        }
        let look = programLooks[agent] ?? ProgramLook()
        guard !look.restarting else { return AgentJobRefusal("\(agent.title)'s agents are being restarted: try again once that's done.") }
        guard !programLooks.values.contains(where: { $0.installing != nil }) else {
            return AgentJobRefusal("Another version is being installed: try again once it's done.")
        }
        let choice = settings.container?.agentPrograms[agent.tool] ?? AgentProgramChoice()
        switch action {
        case .install:
            // The one Settings showed, never another.
            guard let version, version == look.newest else { return AgentJobRefusal("Only \(agent.title)'s newest version can be installed.") }
            programLooks[agent, default: look].installing = version
            programLooks[agent]?.problem = nil
            programLooks[agent]?.trial = nil
            Task { await installProgram(agent, version, in: container) }
        case .previous:
            guard let previous = choice.previous, programs.fetched.contains(previous), previous != programs.chosen else {
                return AgentJobRefusal("There's no earlier version to go back to.")
            }
            choose(agent, previous, from: programs)
        case .image:
            choose(agent, nil, from: programs)
        case .restart:
            programLooks[agent, default: look].restarting = true
            programLooks[agent]?.problem = nil
            programLooks[agent]?.trial = nil
            Task {
                let problem = await restartOnto(agent, in: container)
                programLooks[agent]?.restarting = false
                programLooks[agent]?.problem = problem
                if let problem { Self.log("container: \(agent.title)'s agents weren't all restarted: \(problem)") }
            }
        }
        return nil
    }

    private func installProgram(_ agent: AgentKind, _ version: String, in container: any SessionsContainer) async {
        var problem: String?
        do {
            try await container.fetchProgram(agent.tool, version)
            if let programs = await container.programs()[agent.tool] { choose(agent, version, from: programs) }
        } catch {
            problem = "\(agent.title) \(version) wasn't installed. " + ((error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
        programLooks[agent]?.installing = nil
        programLooks[agent]?.problem = problem
        Self.log("container: " + (problem ?? "\(agent.title) \(version) installed: agents started from now on run it"))
    }

    /// `version` (nil, the image's) for the agents started from now on. An
    /// older one than is in use is a step back on purpose, and kept to when
    /// an image brings a newer one.
    private func choose(_ agent: AgentKind, _ version: String?, from programs: AgentPrograms) {
        let back = version.map { NativeWrappers.isOlder($0, than: programs.chosen ?? programs.image ?? "") } ?? true
        var container = settings.container ?? ContainerSettings()
        let before = container.agentPrograms[agent.tool]
        container.agentPrograms[agent.tool] = AgentProgramChoice(version: version, previous: programs.chosen == version ? before?.previous : programs.chosen, kept: back)
        settings.container = container
        programLooks[agent]?.problem = nil
        programLooks[agent]?.trial = nil
        // Marked for another version than this.
        programMoves = programMoves.filter { session($0)?.info.agent != agent }
        Self.log("container: \(agent.title) \(version ?? "\(programs.image ?? "") of the image") is what agents started from now on run")
    }

    // MARK: Restarting the idle agents

    /// The running agents of `agent` in the Sessions container known to be on
    /// another version than `version`.
    private func sessionsOnAnother(_ agent: AgentKind, than version: String?) -> [SessionRecord] {
        guard let version else { return [] }
        return sessions.filter { record in
            guard record.info.agent == agent, !record.info.archived, record.info.agentState == .running, container(of: record) == .sessions,
                  let runs = record.move?.agentBinary?.version else { return false }
            return runs != version
        }
    }

    private func canMoveNow(_ record: SessionRecord) -> Bool {
        restartCutsNothing(record) && record.info.queued.isEmpty && !Self.justSent(record)
    }

    /// The version in use tried, then the idle agents started again on it one
    /// after another, and the rest marked: what stopped it, or nil.
    func restartOnto(_ agent: AgentKind, in container: any SessionsContainer) async -> String? {
        guard let version = await container.programs()[agent.tool].flatMap({ $0.chosen ?? $0.image }) else {
            return "Which version of \(agent.title) the container has isn't known."
        }
        guard !sessionsOnAnother(agent, than: version).isEmpty else { return nil }
        if let failed = await tryProgram(agent, version) { return failed + " No agent was restarted." }
        for id in sessionsOnAnother(agent, than: version).map(\.info.id) {
            guard let record = session(id), sessionsOnAnother(agent, than: version).contains(where: { $0 === record }) else { continue }
            guard canMoveNow(record) else {
                programMoves.insert(id)
                continue
            }
            startAgainOnProgram(record, version)
            guard await runs(record, version) else {
                programMoves = programMoves.filter { session($0)?.info.agent != agent }
                return "The agent of “\(record.displayName)” didn't start on \(agent.title) \(version): the others were left as they are."
            }
        }
        return nil
    }

    private func startAgainOnProgram(_ record: SessionRecord, _ version: String?) {
        programMoves.remove(record.info.id)
        let onto = record.info.agent.title + (version.map { " " + $0 } ?? "'s version in use")
        broadcast(record.apply(.notice(Self.dated("This session's agent started again, on \(onto)."))), session: record)
        resumeDriven(record, why: "restarting, onto \(onto), the agent of")
    }

    /// `record`'s turn has ended, or it's looked at again: its agent started
    /// again if it was marked and nothing is cut short. Whether it was.
    @discardableResult
    func moveOntoProgram(_ record: SessionRecord) -> Bool {
        guard programMoves.contains(record.info.id), container(of: record) == .sessions, restartCutsNothing(record) else { return false }
        startAgainOnProgram(record, nil)
        return true
    }

    /// The marked ones whose turn ended with something in the background that
    /// has ended since.
    func moveMarkedOntoProgram() {
        for id in programMoves {
            // Gone, stopped or started again meanwhile: its next start has it.
            guard let record = session(id), record.info.agentState == .running else {
                programMoves.remove(id)
                continue
            }
            if canMoveNow(record) { moveOntoProgram(record) }
        }
    }

    /// Whether `record`'s agent runs `version` before long.
    private func runs(_ record: SessionRecord, _ version: String) async -> Bool {
        await within(programTrial.start) {
            record.info.agentState == .running && record.move?.agentBinary?.version == version
        } giveUp: { record.info.agentState == .stopped } ?? false
    }

    /// `version` tried in a session of its own: a message sent, its answer
    /// read, its turn's end seen. What went wrong, its session then left to
    /// be looked at; or nil, and the session is gone.
    private func tryProgram(_ agent: AgentKind, _ version: String) async -> String? {
        let title = "Trying \(agent.title) \(version)"
        let id: String
        switch await startSessionInContainer(agent: agent, title: title, prompt: "Answer with one word: ready.") {
        case .failure(let refusal): return "\(agent.title) \(version) couldn't be tried: \(refusal.reason)"
        case .success(let started): id = started
        }
        guard let record = session(id) else { return "The session that tried \(agent.title) \(version) was ended." }
        record.info.notifications = false
        let answered = await within(programTrial.turn) {
            guard self.session(id) === record, record.error == nil, !record.info.busy, record.info.queued.isEmpty,
                  record.move?.agentBinary?.version == version,
                  record.entries.contains(where: { $0.role == .assistant && !$0.text.isEmpty }),
                  let process = record.process as? HandingBackProcess, let began = process.turnSaidAt, let ended = process.idleSaidAt else { return false }
            return ended > began
        } giveUp: {
            self.session(id) == nil || record.error != nil || record.info.agentState == .stopped || record.heldForSignIn
        }
        if answered != true { programLooks[agent]?.trial = id }
        if answered == true {
            let folder = containerPathOnHost(record.info.cwd)
            var end = Envelope(type: "end")
            end.session = id
            perform(end, from: nil)
            // Its own folder, where its agent left nothing in it.
            if (try? FileManager.default.contentsOfDirectory(atPath: folder))?.isEmpty == true { try? FileManager.default.removeItem(atPath: folder) }
            return nil
        }
        if record.heldForSignIn { return "\(agent.title) isn't signed in in the Sessions container, so \(version) couldn't be tried." }
        let why = whyTrialFailed(record, version)
        // Said in its session too: a phone or another Mac has only that.
        if session(id) === record {
            broadcast(record.apply(.notice(Self.dated("Visor tried \(agent.title) \(version) in this session, and it didn't finish a turn: \(why) "
                                                      + "No agent was restarted. End this session once you've looked at it."))), session: record)
            saveArchive()
        }
        return "\(agent.title) \(version) didn't finish a turn when it was tried: \(why) See the session “\(title)”."
    }

    /// What kept a trial's turn from being a whole one, as a sentence.
    private func whyTrialFailed(_ record: SessionRecord, _ version: String) -> String {
        if let error = record.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            return error.last.map { ".!?".contains($0) } == true ? error : error + "."
        }
        if session(record.info.id) !== record { return "the session was ended." }
        if record.info.agentState == .stopped { return "its agent stopped." }
        if let runs = record.move?.agentBinary?.version, runs != version { return "its agent ran \(runs) instead." }
        let limit = "\(max(1, programTrial.turn.components.seconds / 60)) minutes"
        if record.info.agentState != .running { return "its agent hadn't started after \(limit)." }
        if !record.entries.contains(where: { $0.role == .assistant && !$0.text.isEmpty }) { return "it hadn't answered after \(limit)." }
        return "it answered, but its turn hadn't ended after \(limit)."
    }

    /// True once `done`; false when `giveUp`; nil past `limit`.
    private func within(_ limit: Duration, _ done: () -> Bool, giveUp: () -> Bool) async -> Bool? {
        let until = ContinuousClock.now + limit
        while ContinuousClock.now < until {
            if done() { return true }
            if giveUp() { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }
}
