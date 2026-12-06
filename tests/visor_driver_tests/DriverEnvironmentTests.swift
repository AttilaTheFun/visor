// A command-line server's driver from its environment
// (VisorDriver+Environment): on by default at 7434, or the next free port;
// off with VISOR_AGENT_PROTOCOL_PORT=0; as given otherwise.

@testable import VisorDriver
import Testing

@Suite @MainActor struct DriverEnvironmentTests {
    @Test func itsOnByDefaultAt7434OrTheNextFreePort() throws {
        let first = try #require(VisorDriver.Listening.fromEnvironment([:], isFree: { _ in true }, socket: .some(nil)))
        #expect(first.port == 7434 && first.url == "http://127.0.0.1:7434" && first.host == "127.0.0.1" && first.harness == "claude")
        let beside = try #require(VisorDriver.Listening.fromEnvironment([:], isFree: { $0 > 7435 }, socket: .some(nil)))
        #expect(beside.port == 7436 && beside.url == "http://127.0.0.1:7436", "beside Visor.app's")
        #expect(VisorDriver.Listening.fromEnvironment([:], isFree: { _ in false }, socket: .some(nil)) == nil, "no free port: none")
    }

    @Test func zeroTurnsItOffAndAPortGivenIsTaken() throws {
        var said: [String] = []
        #expect(VisorDriver.Listening.fromEnvironment(["VISOR_AGENT_PROTOCOL_PORT": "0"], socket: .some(nil), log: { said.append($0) }) == nil)
        #expect(said.first?.contains("off") == true)
        #expect(VisorDriver.Listening.fromEnvironment(["VISOR_AGENT_PROTOCOL_PORT": "lots"], socket: .some(nil)) == nil)
        let given = try #require(VisorDriver.Listening.fromEnvironment(["VISOR_AGENT_PROTOCOL_PORT": "7500", "VISOR_JOB_HARNESS": "echo",
                                                                        "VISOR_AGENT_PROTOCOL_URL": "http://visor.test:7500"],
                                                                       isFree: { _ in false }, socket: .some(nil)))
        #expect(given.port == 7500 && given.harness == "echo" && given.url == "http://visor.test:7500", "a port given is taken as it is")
    }
}
