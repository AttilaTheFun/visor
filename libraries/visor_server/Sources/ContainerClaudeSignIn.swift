// `/login` in a session placed in the Sessions container: Claude Code signed
// in for the container's agents, by `claude auth login` run in the container
// (SessionsContainer.run) with the container's Claude folder
// (CLAUDE_CONFIG_DIR, on the Sessions volume), so its sign-in is the
// container's own, beside the agents that use it, and never this computer's.
// As on this computer (ClaudeSignIn): its page goes to the user, who sends
// back the code the page shows; the command reads it once it's sent (the
// command's `reply`). Its credentials are Claude Code's to write and refresh;
// nothing of them passes through here.

import Foundation
import Synchronization
import VisorAgent

@MainActor
final class ContainerClaudeSignIn: AgentSignIn {
    private(set) var url: String?
    var onURL: (String) -> Void = { _ in }
    var onEnd: (_ signedIn: Bool, _ said: String) -> Void = { _, _ in }

    /// What the command reads while it runs: the code once sent (its
    /// `reply`), and whether `cancel` ended it.
    private final class Shared: Sendable {
        let code = Mutex<String?>(nil)
        let stopped = Mutex(false)
    }

    private let shared = Shared()
    private var running: Task<Void, Never>?

    /// Starts `claude auth login`, with `arguments` after it, in `container`,
    /// with `environment` (its Claude folder, the guest's path, and
    /// agent-proxy's authorities).
    convenience init(container: any SessionsContainer, environment: [String: String], arguments: [String]) {
        self.init(container: container, command: ["claude", "auth", "login"] + arguments, environment: environment)
    }

    /// Starts `command`, one that signs in as Claude Code's does: a page
    /// printed, then the code it shows read (Antigravity's too).
    init(container: any SessionsContainer, command arguments: [String], environment: [String: String]) {
        let shared = self.shared
        // What it has printed, told here once it has a page in it.
        let heard: @Sendable (String) -> Void = { [weak self] said in
            guard let found = ClaudeSignIn.url(in: said) else { return }
            Task { @MainActor in self?.found(found) }
        }
        let command = ContainerCommand(arguments: arguments,
                                       environment: environment.merging(["BROWSER": "true"]) { _, new in new },
                                       limit: ClaudeSignIn.limit, stopping: { shared.stopped.withLock { $0 } },
                                       heard: heard, reply: { shared.code.withLock { $0 } })
        running = Task { [weak self] in
            let signedIn: Bool, said: String
            do {
                let output = try await container.run(command)
                signedIn = output.status == 0 && !output.stopped
                said = output.stopped ? "it was given up" : ClaudeSignIn.lastLine(output.text)
            } catch {
                signedIn = false
                said = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
            self?.onEnd(signedIn, said)
        }
    }

    private func found(_ page: String) {
        guard url == nil else { return }
        url = page
        onURL(page)
    }

    func submit(_ code: String) {
        let line = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        shared.code.withLock { $0 = $0 ?? line }
    }

    func cancel() {
        shared.stopped.withLock { $0 = true }
    }
}
