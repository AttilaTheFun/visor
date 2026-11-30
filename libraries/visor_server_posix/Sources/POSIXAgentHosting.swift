import CVisorPOSIX
import Foundation
import VisorServer
import VisorSystem

/// Agents' hosts on a POSIX system: the host program (visor-agent-host),
/// and the socket file each listens at, reached as a Unix domain socket.
public struct POSIXAgentHosting: AgentHosting {
    public let program: String

    public init(program: String) {
        self.program = program
    }

    public func problem() -> String? {
        guard FileManager.default.isExecutableFile(atPath: program) else { return "there is no agent host at \(program)" }
        guard output(of: program, ["--version"]) != nil else { return "the agent host at \(program) does not run" }
        return nil
    }

    /// The host program beside the running one: how the command-line
    /// server carries it.
    public static func beside(_ executable: String) -> POSIXAgentHosting {
        let folder = URL(fileURLWithPath: executable).resolvingSymlinksInPath().deletingLastPathComponent()
        return POSIXAgentHosting(program: folder.appendingPathComponent("visor-agent-host", isDirectory: false).path)
    }

    @MainActor public func connect(_ path: String) async -> (any ByteStream)? {
        await POSIXUnixSocket.connect(path)
    }

    /// The wrapper forked from the server and the leader of a session of
    /// its own (visor_spawn_session), its input a pipe holding `input`
    /// alone (its end closed once written: the wrapper reads to its end),
    /// its output and errors appended to its log.
    @MainActor public func startWrapper(_ start: WrapperStart) throws -> Int32 {
        let log = open(start.log, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard log >= 0 else { throw Self.failure("\(start.log): \(String(cString: strerror(errno)))") }
        defer { closeDescriptor(log) }
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw Self.failure("no pipe for its token: \(String(cString: strerror(errno)))") }
        _ = fcntl(ends[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(ends[1], F_SETFD, FD_CLOEXEC)
        // A token is far less than a pipe holds: written whole before the
        // wrapper reads, and the end closed so it reads to the end.
        writeAll(ends[1], Data(start.input.utf8))
        closeDescriptor(ends[1])
        defer { closeDescriptor(ends[0]) }
        let argv = ([start.program] + start.arguments).map { strdup($0) } + [nil]
        let envp = start.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        let pid = visor_spawn_session(start.program, argv, envp, start.directory, ends[0], log)
        guard pid > 0 else { throw Self.failure("\(start.program): \(String(cString: strerror(errno)))") }
        return pid
    }

    /// Reaped when it is this process's child; one an earlier launch
    /// started (no longer a child) is asked whether it still runs.
    public func wrapperEnded(_ pid: Int32) -> Int32? {
        var status: Int32 = 0
        switch visor_reap(pid, &status) {
        case 1: return status
        case 0: return nil
        default: return processExists(pid) ? nil : -1
        }
    }

    private static func failure(_ words: String) -> NSError {
        NSError(domain: "Visor", code: 1, userInfo: [NSLocalizedDescriptionKey: words])
    }
}
