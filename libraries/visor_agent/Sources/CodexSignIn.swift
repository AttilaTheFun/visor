// Signing Codex in again from a session (`/login`): `codex login
// --device-auth` run beside the agent, with no terminal. It prints a page
// and a one-time code, which the person enters on that page from any device,
// and polls until they have; nothing comes back to it from here.

import Foundation
import VisorSystem

/// A Codex sign-in under way: the page and code to tell, once printed. This
/// computer's own (CodexSignIn), or one in a container (VisorServer's
/// ContainerCodexSignIn).
@MainActor
package protocol CodexDeviceSignIn: AgentSignIn {
    var onCode: (_ page: String, _ code: String) -> Void { get set }
}

@MainActor
package final class CodexSignIn: CodexDeviceSignIn {
    /// No page waits for a code from here: the code goes the other way.
    package var url: String? { nil }
    package var onURL: (String) -> Void = { _ in }
    package var onEnd: (_ signedIn: Bool, _ said: String) -> Void = { _, _ in }
    package var onCode: (_ page: String, _ code: String) -> Void = { _, _ in }

    /// `codex`'s arguments for it.
    package nonisolated static let arguments = ["login", "--device-auth"]
    /// A sign-in left this long is given up (its code lasts 15 minutes).
    package nonisolated static let limit: Duration = .seconds(16 * 60)

    private let process = Process()
    private var said = ""
    private var told = false
    private var cancelled = false
    private var deadline: Task<Void, Never>?

    /// Starts it, in the agents' environment: into this computer's own
    /// Codex folder (CODEX_HOME, else ~/.codex).
    package init(codex: String, environment: [String: String]) throws {
        let command = SystemPlatform.current.tools.command(codex, Self.arguments)
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        var environment = environment
        environment["BROWSER"] = "true"
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        let chunks = output.fileHandleForReading.chunks
        let (statuses, exited) = AsyncStream.makeStream(of: Int32.self)
        process.terminationHandler = { exited.yield($0.terminationStatus); exited.finish() }
        try process.run()
        Task { [weak self] in
            for await chunk in chunks { self?.read(String(decoding: chunk, as: UTF8.self)) }
            var status: Int32 = -1
            for await value in statuses { status = value }
            self?.finish(status: status)
        }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: Self.limit)
            guard !Task.isCancelled else { return }
            self?.cancel()
        }
    }

    package func submit(_ code: String) {}

    package func cancel() {
        cancelled = true
        guard process.isRunning else { return }
        SystemPlatform.current.processes.terminate(process.processIdentifier)
    }

    private func read(_ text: String) {
        said += text
        guard !told, let found = Self.device(in: said) else { return }
        told = true
        onCode(found.page, found.code)
    }

    private func finish(status: Int32) {
        deadline?.cancel()
        onEnd(status == 0 && !cancelled, cancelled ? "it was given up" : ClaudeSignIn.lastLine(said))
    }

    /// Codex's device page and one-time code in what it printed, colours
    /// and all: the first web address, and the first code shaped as Codex's
    /// are (letters and digits, a dash between).
    package nonisolated static func device(in printed: String) -> (page: String, code: String)? {
        let plain = ClaudeSignIn.plain(printed)
        // Its last line may still be coming.
        guard let page = ClaudeSignIn.url(in: plain), let end = plain.lastIndex(where: \.isWhitespace) else { return nil }
        let words = plain[..<end].split(whereSeparator: \.isWhitespace).map(String.init)
        guard let code = words.first(where: isCode) else { return nil }
        return (page, code)
    }

    package nonisolated static func isCode(_ word: String) -> Bool {
        let parts = word.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            (4...8).contains(part.count) && part.allSatisfy { ($0.isUppercase || $0.isNumber) && $0.isASCII }
        }
    }
}
