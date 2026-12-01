// A native session under agent-wrapper has a terminal resume command, as on
// the host path: "cd <its folder> && claude --resume <its conversation>",
// the conversation its wrapper said. The client is told it, it outlasts a
// restart of the server, and it works: run in a shell (fake-claude as
// `claude`), it carries the conversation on where Claude Code keeps it.

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    /// The listed session's resume command, as a client is told it.
    func listedResumeCommand(_ session: String) -> String? {
        client.listed.first { $0.id == session }?.resumeCommand
    }

    /// `command` run by /bin/sh with the stream-JSON options fake-claude
    /// needs after it, sent `prompt`: the result it said.
    static func runResumeCommand(_ command: String, prompt: String) throws -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command + " -p --input-format stream-json --output-format stream-json --verbose"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["FAKE_CLAUDE_PACE"] = "0"
        process.environment = environment
        try process.run()
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": prompt]]]]
        input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: line) + Data("\n".utf8))
        try input.fileHandleForWriting.close()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: said, as: UTF8.self).split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }.last { $0["type"] as? String == "result" }?["result"] as? String
    }

    @Test func aDialInSessionsResumeCommandCarriesItsConversationOnInATerminal() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        server.settings.nativeAgentsDialIn = true
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Resume in a terminal", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        _ = try await turn(session, says: "first", turn: 1)
        #expect(server.isDialIn(record), "under the wrapper\n\(said)")
        let conversation = try #require(record.move?.conversation.isEmpty == false ? record.move?.conversation : nil,
                                        "the conversation its wrapper said\n\(said)")
        // The folder has a space ("Application Support"): quoted.
        let expected = "cd '\(record.info.cwd)' && claude --resume \(conversation)"
        let told = await eventually { listedResumeCommand(session) }
        #expect(told == expected, "the client is told the command: \(told ?? "none")\n\(said)")

        // A restart of the server: still there, before and after the
        // wrapper dials again.
        try await restartServer()
        let back = try #require(server.session(session), "read back")
        #expect(back.info.resumeCommand == expected, "kept through the restart: \(back.info.resumeCommand ?? "none")")
        let wrapper = try #require(await dialledIn(session), "the wrapper dialled again\n\(said)")
        #expect(back.info.resumeCommand == expected)

        // Stopped, it works in a terminal: the turn after the first.
        server.stopAgent(back)
        #expect(await gone(wrapper.pid), "Stop Agent ended the wrapper")
        let result = try Self.runResumeCommand(expected, prompt: "in a terminal")
        #expect(result == "Replied to turn 2: in a terminal", "the conversation carried on: \(result ?? "nothing")\n\(said)")
    }
}
