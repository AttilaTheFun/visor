import Foundation
import Synchronization

/// fake-claude as a tee (FAKE_CLAUDE_RECORD=<file>): the real claude run
/// with the same arguments, everything passed through both ways, and what
/// went in and came out written to the file as a recording (Recording):
/// `{"in": …}` for each line claude read, `{"ms": …, "out": …}` for each it
/// wrote, with the time since the line before. Once claude ends, its
/// conversation's file is copied beside the recording
/// (`<file>.conversation.jsonl`) for reference: a replay writes its own
/// from what the turns say. A recording holds the whole conversation, the
/// prompts and the agent's words, tools and results: read it before it
/// goes in a repository.
final class Recorder: Sendable {
    private struct State {
        var file: FileHandle
        var last = ContinuousClock.now
        var session: String?
    }

    private let state: Mutex<State>
    private let path: String

    init?(path: String) {
        guard FileManager.default.createFile(atPath: path, contents: nil), let file = FileHandle(forWritingAtPath: path) else { return nil }
        self.path = path
        state = Mutex(State(file: file))
        note("{\"comment\":\"recorded by fake-claude (tests/fake_claude) at \(ISO8601DateFormatter().string(from: Date()))\"}")
    }

    /// Runs `real` with `arguments`, recording, and gives its exit status.
    func run(_ real: String, arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: real)
        process.arguments = arguments
        // The real claude plays nothing back, and records nothing itself
        // (a fake-claude as FAKE_CLAUDE_REAL is played, not recorded again).
        process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "FAKE_CLAUDE_RECORD" }
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        do {
            try process.run()
        } catch {
            FileHandle.standardError.write(Data("fake-claude: \(real) didn't start: \(error)\n".utf8))
            return 127
        }
        let down = Thread { [self] in
            pump(from: FileHandle.standardInput, to: input.fileHandleForWriting) { self.heard($0) }
            try? input.fileHandleForWriting.close()
        }
        down.start()
        let finished = Mutex(false)
        let up = Thread { [self] in
            pump(from: output.fileHandleForReading, to: FileHandle.standardOutput) { self.said($0) }
            finished.withLock { $0 = true }
        }
        up.start()
        process.waitUntilExit()
        while !finished.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.01) }
        copyConversation()
        return process.terminationStatus
    }

    /// Everything from `source` to `sink`, each whole line also to `line`.
    private func pump(from source: FileHandle, to sink: FileHandle, line: (String) -> Void) {
        var pending = Data()
        while true {
            let chunk = source.availableData
            if chunk.isEmpty { break }
            sink.write(chunk)
            pending.append(chunk)
            while let end = pending.firstIndex(of: 0x0A) {
                line(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...end)
            }
        }
        if !pending.isEmpty { line(String(decoding: pending, as: UTF8.self)) }
    }

    private func heard(_ line: String) {
        guard line.hasPrefix("{") else { return }
        note("{\"in\":\(line)}")
    }

    private func said(_ line: String) {
        guard line.hasPrefix("{") else { return }
        if let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
           object["type"] as? String == "system", let session = object["session_id"] as? String {
            state.withLock { $0.session = session }
        }
        let ms = state.withLock { state in
            let now = ContinuousClock.now
            let elapsed = now - state.last
            return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        }
        note("{\"ms\":\(ms),\"out\":\(line)}")
    }

    private func note(_ record: String) {
        state.withLock { state in
            state.file.write(Data((record + "\n").utf8))
            state.last = ContinuousClock.now
        }
    }

    /// The conversation's file, beside the recording.
    private func copyConversation() {
        guard let session = state.withLock({ $0.session }) else { return }
        let conversation = ClaudeProjectFolder.conversation(session, cwd: FileManager.default.currentDirectoryPath)
        try? FileManager.default.copyItem(atPath: conversation.path, toPath: path + ".conversation.jsonl")
    }
}
