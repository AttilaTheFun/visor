// Antigravity (Google's `agy`) in the Sessions container
// (docs/containers.md, "Antigravity"): never on this computer itself, nor
// in the admin container.
//
// It isn't in the container's image. A person installs it with Settings'
// button, which runs Google's own installer in the container, as the user its
// agents run as: into a folder beside where the program goes, moved into place
// only once it has said its version, so an install that fails or is broken
// off leaves nothing that counts. What the installer said is kept beside it.
//
// It keeps everything in one folder of its own on Sessions
// (`<Sessions>/.antigravity`, its owner's alone): the program (`bin/agy`,
// which goes on updating itself) and its own files, its sign-in among them
// (`gemini`, where `~/.gemini` leads in the container). Nothing here reads
// its sign-in; whether it has one is what `agy login --status` says.

import Foundation
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// How Antigravity stood in the container at its last looks.
    struct AntigravityLook {
        /// Which program the version and the models are of.
        var program: Program?
        var version: String?
        var signedIn: Bool?
        var askedSignIn: Date?
        var models: ModelList?
        var askedModels: Date?
        var installing = false
        /// Its program or its sign-in and files are being removed: nothing of
        /// its starts or signs in meanwhile.
        var removing = false
        var problem: String?

        /// The program's file as this computer sees it: another once it has
        /// updated itself.
        struct Program: Equatable {
            var size: UInt64
            var written: Date
        }
    }

    /// Google's installer.
    nonisolated static let antigravityInstaller = "https://antigravity.google/cli/install.sh"
    /// How long its download and install may take.
    nonisolated static let antigravityInstallLimit: Duration = .seconds(30 * 60)
    /// How long an answer about its sign-in stands, and one with its models.
    nonisolated static let antigravitySignedInFresh: TimeInterval = 60
    nonisolated static let antigravityModelsFresh: TimeInterval = 6 * 60 * 60

    /// Its folder in the container, on the Sessions volume at `sessions`.
    nonisolated static func containerAntigravityFolder(sessions: String) -> String { sessions + "/.antigravity" }

    nonisolated static func containerAntigravityProgram(sessions: String) -> String {
        containerAntigravityFolder(sessions: sessions) + "/bin/agy"
    }

    /// Its agents' environment: where its program is (agent-wrapper's
    /// `AGENT_WRAPPER_AGY`), gh's placeholder, agent-proxy's authorities,
    /// git's identity when given, and that it runs in a container.
    nonisolated static func containerAntigravityEnvironment(sessions: String, git: ContainerGitIdentity? = nil) -> [String: String] {
        ["AGENT_WRAPPER_AGY": containerAntigravityProgram(sessions: sessions),
         "GH_TOKEN": containerGitHubPlaceholder,
         "NODE_EXTRA_CA_CERTS": containerAuthoritiesInGuest,
         "AGENT_IN_CONTAINER": "1"].merging(git?.environment ?? [:]) { kept, _ in kept }
    }

    // MARK: Its commands

    /// `script` run by the container's shell with the folder as `$VISOR_AGY`
    /// and `arguments` after it.
    nonisolated static func antigravityCommand(_ script: String, _ arguments: [String] = [], sessions: String,
                                               environment: [String: String] = [:], input: Data? = nil,
                                               limit: Duration, stopping: @escaping @Sendable () -> Bool = { false },
                                               answered: @escaping @Sendable (String) -> Bool = { _ in false }) -> ContainerCommand {
        var environment = environment.merging(containerAntigravityEnvironment(sessions: sessions)) { given, _ in given }
        environment["VISOR_AGY"] = containerAntigravityFolder(sessions: sessions)
        return ContainerCommand(arguments: ["/bin/sh", "-ec", script, "sh"] + arguments, environment: environment, input: input,
                                limit: limit, stopping: stopping, answered: answered)
    }

    /// Its folder made, its owner's alone, and `~/.gemini` leading into it:
    /// the container's own disk goes with its image, Sessions doesn't.
    /// Files of another program's found there are left alone, and said.
    nonisolated static let antigravityFolderScript = """
        umask 077
        mkdir -p "$VISOR_AGY/gemini"
        chmod 700 "$VISOR_AGY" "$VISOR_AGY/gemini"
        if [ ! -L "$HOME/.gemini" ] && [ -d "$HOME/.gemini" ]; then
          rmdir "$HOME/.gemini" 2>/dev/null || { echo "$HOME/.gemini in the container holds files of another program: move them away first" >&2; exit 78; }
        fi
        ln -sfn "$VISOR_AGY/gemini" "$HOME/.gemini"

        """

    /// `agy` with `arguments`, its folder in place first.
    nonisolated static func antigravityCommand(agy arguments: [String], sessions: String) -> [String] {
        antigravityCommand(antigravityFolderScript + #"exec "$VISOR_AGY/bin/agy" "$@""#, arguments, sessions: sessions, limit: .zero).arguments
    }

    /// The installer's steps, everything under `installing` until the
    /// program there has said its version.
    nonisolated static let antigravityInstallSteps = """
        umask 077
        rm -rf "$VISOR_AGY/installing"
        mkdir -p "$VISOR_AGY/installing" "$VISOR_AGY/bin"
        export HOME="$VISOR_AGY/installing"
        cd "$HOME"
        curl -fsSL --retry 2 -o install.sh "$VISOR_AGY_INSTALLER"
        bash install.sh
        agy="$HOME/.local/bin/agy"
        [ -f "$agy" ] && [ ! -L "$agy" ] && [ -x "$agy" ] || { echo "The installer left no program at $agy"; exit 1; }
        "$agy" --version
        mv -f "$agy" "$VISOR_AGY/bin/agy"
        """

    /// Those, what they say kept in `install.log`, whose end is said when
    /// they fail; the folder they worked in gone either way.
    nonisolated static let antigravityInstallScript = """
        umask 077
        mkdir -p "$VISOR_AGY"
        chmod 700 "$VISOR_AGY"
        status=0
        /bin/sh -ec "$1" > "$VISOR_AGY/install.log" 2>&1 || status=$?
        [ "$status" = 0 ] || tail -n 3 "$VISOR_AGY/install.log"
        rm -rf "$VISOR_AGY/installing"
        exit "$status"
        """

    // MARK: Whether it's there

    /// The Sessions container's Sessions folder, in the guest and here.
    private var antigravityHome: (container: any SessionsContainer, sessions: String)? {
        guard let container = sessionsContainer, let sessions = container.sharedFolders.first else { return nil }
        return (container, sessions)
    }

    /// The program's file, at its host's path: a plain file, or it isn't
    /// installed. Looked at, never run or read here.
    var antigravityProgram: AntigravityLook.Program? {
        guard let (container, sessions) = antigravityHome,
              let file = try? FileManager.default.attributesOfItem(atPath: container.onHost(Self.containerAntigravityProgram(sessions: sessions))),
              file[.type] as? FileAttributeType == .typeRegular, let size = (file[.size] as? NSNumber)?.uint64Value, size > 0 else { return nil }
        return AntigravityLook.Program(size: size, written: file[.modificationDate] as? Date ?? .distantPast)
    }

    /// The agents a new session in the Sessions container can run now.
    var containerAgentsNow: [AgentKind] { Self.containerAgents + (antigravityProgram == nil ? [] : [.antigravity]) }

    /// How it stands, for the container's status: what's known, and, while
    /// the container runs, what's due asked in the background.
    func antigravityStatus(_ status: ContainerStatus) -> ContainerAntigravity? {
        guard status.enabled, sessionsContainer != nil else { return nil }
        let program = antigravityProgram
        if status.state == .running, program != nil { lookAtAntigravity() }
        let known = program != nil && antigravity.program == program
        return ContainerAntigravity(installed: program != nil, version: known ? antigravity.version : nil,
                                    signedIn: program == nil ? nil : antigravity.signedIn, installing: antigravity.installing,
                                    problem: antigravity.problem, models: antigravity.models?.models ?? [],
                                    defaultModel: antigravity.models?.defaultModel)
    }

    /// One look at a time, in the background.
    private func lookAtAntigravity() {
        guard antigravityLooking == nil else { return }
        antigravityLooking = Task { [weak self] in
            await self?.refreshAntigravity()
            self?.antigravityLooking = nil
        }
    }

    /// Its version, its sign-in and its models asked again, each only when
    /// it's due, of a container that runs.
    func refreshAntigravity() async {
        guard let (container, sessions) = antigravityHome, let program = antigravityProgram,
              await container.status().state == .running else { return }
        if antigravity.program != program {
            let ask = ContainerCommand(arguments: [Self.containerAntigravityProgram(sessions: sessions), "--version"], limit: .seconds(30))
            guard let said = try? await container.run(ask), !said.stopped else { return }
            antigravity.version = AgentBinary.version(printed: said.text)
            antigravity.program = program
            antigravity.askedModels = nil
        }
        await checkAntigravitySignIn()
        guard antigravity.signedIn == true else { return }
        if let asked = antigravity.askedModels, abs(Date().timeIntervalSince(asked)) < Self.antigravityModelsFresh { return }
        antigravity.askedModels = Date()
        // Held open a while: it answers only while its input is.
        let input = Data((AntigravityModels.requests(folder: "/tmp").joined(separator: "\n") + "\n").utf8)
        let question = Self.antigravityCommand(Self.antigravityFolderScript
                                                   + #"(cat; sleep 40) | "$VISOR_AGY/bin/agy" acp --process-per-session --disable-telemetry"#,
                                               sessions: sessions, input: input, limit: .seconds(60),
                                               answered: { AntigravityModels.answer(inOutput: $0) != nil })
        guard let said = try? await container.run(question), let models = AntigravityModels.answer(inOutput: said.text),
              !models.models.isEmpty else { return }
        antigravity.models = models
    }

    /// `agy login --status` asked in the container, unless it was just now
    /// (`force`: asked all the same). Asking starts a container that isn't
    /// running: only what is about to start an agent there does.
    @discardableResult
    func checkAntigravitySignIn(force: Bool = false) async -> Bool? {
        if !force, antigravity.signedIn != nil, let asked = antigravity.askedSignIn,
           abs(Date().timeIntervalSince(asked)) < Self.antigravitySignedInFresh { return antigravity.signedIn }
        guard let (container, sessions) = antigravityHome, antigravityProgram != nil else { return nil }
        let arguments = Self.antigravityCommand(agy: ["login", "--status"], sessions: sessions)
        let ask = ContainerCommand(arguments: arguments, environment: Self.antigravityEnvironment(sessions: sessions), limit: .seconds(30))
        // 0 or 1 is its answer; anything else isn't one.
        guard let said = try? await container.run(ask), !said.stopped, said.status == 0 || said.status == 1 else { return antigravity.signedIn }
        antigravity.signedIn = said.status == 0
        antigravity.askedSignIn = Date()
        return antigravity.signedIn
    }

    /// The environment `antigravityCommand(agy:sessions:)`'s script runs with.
    nonisolated static func antigravityEnvironment(sessions: String) -> [String: String] {
        antigravityCommand("", sessions: sessions, limit: .zero).environment
    }

    /// Before an agent of its starts: why it can't, or nil with its folder in
    /// place and its sign-in asked about.
    func antigravityRefusal(in placed: PlacedContainer) async -> AgentJobRefusal? {
        guard placed == .sessions, let (container, sessions) = antigravityHome else {
            return AgentJobRefusal("Antigravity runs in the Sessions container alone.")
        }
        guard antigravityProgram != nil else { return AgentJobRefusal(Self.antigravityNotInstalled) }
        guard !antigravity.removing else { return AgentJobRefusal(Self.antigravityBeingRemoved) }
        do {
            let ran = try await container.run(Self.antigravityCommand(Self.antigravityFolderScript, sessions: sessions, limit: .seconds(30)))
            guard ran.status == 0 else { return AgentJobRefusal("Antigravity's folder couldn't be made ready: \(ClaudeSignIn.lastLine(ran.text))") }
        } catch {
            let why = (error as? AgentJobRefusal)?.reason ?? (error as? LocalizedError)?.errorDescription ?? "\(error)"
            return AgentJobRefusal("Antigravity's folder couldn't be made ready: \(why)")
        }
        await checkAntigravitySignIn()
        return nil
    }

    nonisolated static let antigravityNotInstalled = "Antigravity isn't installed in the Sessions container: "
        + "install it in Settings › Sessions Container on the Mac."

    nonisolated static let antigravityBeingRemoved = "Antigravity is being removed from the Sessions container."

    /// `/login` in one of its sessions: its page, then the code it shows.
    func antigravitySignIn() -> (any AgentSignIn)? {
        guard let (container, sessions) = antigravityHome, antigravityProgram != nil else { return nil }
        return ContainerClaudeSignIn(container: container, command: Self.antigravityCommand(agy: ["login", "--no-browser"], sessions: sessions),
                                     environment: Self.antigravityEnvironment(sessions: sessions))
    }

    // MARK: Installing and removing it

    enum AntigravityAction: String {
        case install
        /// The program alone.
        case uninstall
        /// Its sign-in, settings and conversations.
        case forget
    }

    /// `POST /api/container/antigravity/<action>`: why it can't be done, or
    /// nil once it's done; an install goes on after the answer.
    func antigravityAct(_ action: AntigravityAction) async -> AgentJobRefusal? {
        guard let (container, sessions) = antigravityHome else { return AgentJobRefusal(Self.noContainerEngine) }
        guard !antigravity.installing else { return AgentJobRefusal("Antigravity is being installed.") }
        let status = await container.status()
        guard status.takesSessions else { return AgentJobRefusal(Self.containerRefusal(status)) }
        // Asked for twice at once.
        guard !antigravity.installing else { return AgentJobRefusal("Antigravity is being installed.") }
        guard !antigravity.removing else { return AgentJobRefusal(Self.antigravityBeingRemoved) }
        if action == .install {
            antigravity.installing = true
            antigravity.problem = nil
            Task { await installAntigravity(in: container, sessions: sessions) }
            return nil
        }
        let running = self.sessions.filter {
            $0.info.agent == .antigravity && !$0.info.archived && self.container(of: $0) == .sessions && $0.info.agentState != .stopped
        }
        guard running.isEmpty else {
            return AgentJobRefusal("Stop the agent of “\(running[0].info.title)” first: it's running Antigravity.")
        }
        guard !self.sessions.contains(where: { $0.info.agent == .antigravity && $0.signIn != nil }) else {
            return AgentJobRefusal("A sign-in to Antigravity is under way: finish it, or send /login cancel in its session, first.")
        }
        antigravity.removing = true
        defer { antigravity.removing = false }
        let script = action == .uninstall ? #"rm -rf "$VISOR_AGY/bin" "$VISOR_AGY/installing""# : #"rm -rf "$VISOR_AGY/gemini""#
        do {
            let ran = try await container.run(Self.antigravityCommand(script, sessions: sessions, limit: .seconds(60)))
            guard ran.status == 0 else { return AgentJobRefusal("It couldn't be removed: \(ClaudeSignIn.lastLine(ran.text))") }
        } catch {
            return AgentJobRefusal("It couldn't be removed: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
        }
        antigravity.problem = nil
        if action == .uninstall {
            antigravity.program = nil
            antigravity.version = nil
        } else {
            antigravity.signedIn = antigravityProgram == nil ? nil : false
            antigravity.askedSignIn = Date()
            antigravity.models = nil
            antigravity.askedModels = nil
        }
        Self.log("container: Antigravity's \(action == .uninstall ? "program" : "sign-in and files") removed")
        return nil
    }

    private func installAntigravity(in container: any SessionsContainer, sessions: String) async {
        Self.log("container: installing Antigravity with Google's installer")
        let command = Self.antigravityCommand(Self.antigravityInstallScript, [Self.antigravityInstallSteps], sessions: sessions,
                                              environment: ["VISOR_AGY_INSTALLER": antigravityInstallerAddress],
                                              limit: Self.antigravityInstallLimit)
        var problem: String?
        do {
            let ran = try await container.run(command)
            if ran.stopped {
                problem = "it took too long"
            } else if ran.status != 0 {
                let last = ClaudeSignIn.lastLine(ran.text)
                problem = last.isEmpty ? "the installer ended with \(ran.status)" : String(last.prefix(300))
            } else if antigravityProgram == nil {
                problem = "its program isn't where it should be"
            }
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
        // Its version and its sign-in known before it's said to be there.
        if problem == nil { await refreshAntigravity() }
        antigravity.installing = false
        antigravity.problem = problem.map {
            "Antigravity wasn't installed: \($0). What the installer said is in "
                + container.onHost(Self.containerAntigravityFolder(sessions: sessions)) + "/install.log"
        }
        Self.log("container: " + (antigravity.problem ?? "Antigravity installed"))
    }
}
