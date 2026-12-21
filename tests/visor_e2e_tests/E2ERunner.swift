import AgentProtocol
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2

/// A runner as a container's is one, on this computer: it claims a job from
/// the server's dispatcher over gRPC, and starts the real agent-wrapper
/// for it with the environment a runner gives (agent_protocol's contract:
/// AGENT_ID, AGENT_JOB, AGENT_DISPATCHER_URL, AGENT_DRIVER_URL,
/// AGENT_RUNNER, AGENT_SESSIONS_DIR, its token in a 0600 AGENT_TOKEN_FILE),
/// with a Claude folder and a home of its own, apart from the server's (a
/// container's), and fake-claude as its claude (AGENT_WRAPPER_CLAUDE). The
/// wrapper dials the server's driver itself. Its claim is renewed while it
/// runs.
@MainActor
final class E2ERunner {
    let port: Int
    let wrapper: String
    let environment: [String: String]
    /// Where the wrapper's standard error goes, for a failure's message.
    let log: URL
    private var process: Process?
    private var renewing: Task<Void, Never>?

    init(port: Int, wrapper: String, environment: [String: String], log: URL) {
        self.port = port
        self.wrapper = wrapper
        self.environment = environment
        self.log = log
    }

    nonisolated private static func dispatcher<T: Sendable>(_ port: Int, _ body: @escaping @Sendable (AgentProtocol_V1_AgentDispatcher.Client<HTTP2ClientTransport.Posix>) async throws -> T)
        async throws -> T {
        let transport = try HTTP2ClientTransport.Posix(target: .dns(host: "127.0.0.1", port: port), transportSecurity: .plaintext)
        return try await withGRPCClient(transport: transport) { client in
            try await body(AgentProtocol_V1_AgentDispatcher.Client(wrapping: client))
        }
    }

    /// The next job for a native runner of Claude, within `seconds`.
    func claim(within seconds: Int = 20) async throws -> AgentProtocol_V1_Job {
        let answer = try await Self.dispatcher(port) { try await $0.claim(.with {
            $0.runner = "e2e"
            $0.capabilities = ["native", "harness:claude"]
            $0.waitSeconds = Int32(seconds)
        }) }
        guard answer.hasJob else { throw E2EFailure("no job came for the runner within \(seconds) seconds") }
        return answer.job
    }

    /// The job's agent under agent-wrapper.
    func start(_ job: AgentProtocol_V1_Job) throws {
        let tokenFile = log.deletingLastPathComponent().appendingPathComponent("token-\(job.agent.uuid)")
        _ = FileManager.default.createFile(atPath: tokenFile.path, contents: Data(job.token.utf8), attributes: [.posixPermissions: 0o600])
        var environment = self.environment
        environment["AGENT_ID"] = "\(job.agent.uuid)@\(job.agent.dispatcherURL)"
        environment["AGENT_JOB"] = Self.json(job)
        environment["AGENT_DISPATCHER_URL"] = "http://127.0.0.1:\(port)"
        environment["AGENT_DRIVER_URL"] = job.driverURL.isEmpty ? nil : job.driverURL
        environment["AGENT_RUNNER"] = "e2e"
        environment["AGENT_TOKEN_FILE"] = tokenFile.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: wrapper)
        process.environment = environment
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        process.standardError = try FileHandle(forWritingTo: log)
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        self.process = process
        let agent = job.agent
        let token = job.token
        let port = self.port
        renewing = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                let metadata = Self.bearer(token)
                _ = try? await Self.dispatcher(port) { try await $0.renew(.with { $0.agent = agent }, metadata: metadata) }
            }
        }
    }

    /// What a call for the job's agent shows: its token.
    nonisolated static func bearer(_ token: String) -> Metadata {
        var metadata = Metadata()
        metadata.addString("Bearer \(token)", forKey: "authorization")
        return metadata
    }

    /// Whether its wrapper has ended, within `seconds`.
    func ended(within seconds: Double) async -> Bool {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if process?.isRunning != true { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    func stop() {
        renewing?.cancel()
        if process?.isRunning == true { process?.terminate() }
    }

    /// What the wrapper said on its standard error.
    var said: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    /// The job as AGENT_JOB's JSON, as Visor's native runner writes it.
    static func json(_ job: AgentProtocol_V1_Job) -> String {
        var object: [String: Any] = ["agent": job.agent.uuid, "dispatcherURL": job.agent.dispatcherURL, "title": job.title,
                                     "prompt": job.prompt, "labels": job.labels]
        for (key, value) in [("harness", job.harness), ("model", job.model), ("effort", job.effort),
                             ("workingDirectory", job.workingDirectory), ("driverURL", job.driverURL),
                             ("resumeSessionID", job.resumeSessionID)] where !value.isEmpty {
            object[key] = value
        }
        if job.hasSkipPermissions { object["skipPermissions"] = job.skipPermissions }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
