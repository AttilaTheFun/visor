// visor-agent-host as the containers have it: a link to visor-server
// (tools/linux_programs.sh), the program itself run by that name. Its
// `codex-refresh` was the bundle's program's alone, so in the container it
// ended with 64 and Codex's sign-in was never refreshed ahead.

import Foundation
@testable import VisorMCPBridge
import VisorProtocol
import Testing

struct AgentHostCommandTests {
    /// `visor-agent-host <arguments>`, run through a link to visor-server.
    private func run(_ arguments: [String], _ variables: [String: String] = [:]) throws -> (status: Int32, printed: String) {
        let environment = ProcessInfo.processInfo.environment
        let runfiles = try #require(environment["TEST_SRCDIR"])
        let server = runfiles + "/" + (try #require(environment["VISOR_SERVER"]))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-host-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appendingPathComponent(AgentHostCommand.name)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: server)
        let process = Process(), out = Pipe()
        process.executableURL = link
        process.arguments = arguments
        process.environment = environment.merging(variables) { _, given in given }
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A Codex folder signed in with `auth`, for `body`.
    private func home(_ auth: JSONValue, _ body: (String) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("agent-host-codex-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(auth.encoded().utf8).write(to: home.appendingPathComponent("auth.json"))
        try body(home.path)
    }

    @Test func theContainersProgramRefreshesCodexsSignIn() throws {
        // Good for years: looked at, and left.
        try home(CodexRefreshTests.auth(expiresIn: 3 * 3600)) { home in
            let ran = try run(["codex-refresh"], ["CODEX_HOME": home])
            #expect(ran.status == 0, "\(ran.printed)")
            #expect(parseJSON(ran.printed).flatMap(CodexRefresh.Outcome.init(json:))?.kind == .fresh, "\(ran.printed)")
        }
        // Due: the token endpoint asked, and none there (a port nothing has).
        try home(CodexRefreshTests.auth(expiresIn: -4_000_000_000)) { home in
            let ran = try run(["codex-refresh"], ["CODEX_HOME": home, CodexRefresh.endpointVariable: "http://127.0.0.1:1/oauth/token"])
            let outcome = parseJSON(ran.printed).flatMap(CodexRefresh.Outcome.init(json:))
            #expect(ran.status == 1 && outcome?.kind == .failed, "\(ran.printed)")
            #expect(outcome?.message == "the token endpoint couldn't be reached", "\(ran.printed)")
        }
    }

    @Test func itsOtherCommands() throws {
        #expect(try run(["--version"]) == (0, AgentHostCommand.name))
        #expect(try run(["mcp-headers"], ["AGENT_MCP_SOCKET": ""]).status == 1, "known, and says why it has none")
        #expect(try run(["no-such-command"]).status == 64)
    }
}
