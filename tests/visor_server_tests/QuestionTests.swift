// The agent's questions, as Visor's permission prompt carries them: shown
// to the clients as the session's pending approval, and answered from a
// client with the answers, which go back to the agent.

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

/// An agent that does nothing but take its answers.
@MainActor
private final class QuietAgent: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }

    init() { (events, _) = AsyncStream.makeStream() }

    /// The answers it was given, by the request they answer.
    var answered: [(String, [String: String]?)] = []

    func send(_ text: String) throws {}
    func start() throws {}
    func answer(_ request: String, with answers: [String: String]?) { answered.append((request, answers)) }
    func startsTurn(_ text: String) -> Bool { true }
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
}

extension ServerTests {
@Suite @MainActor final class QuestionTests {
    private var server: VisorServer!

    init() async throws {
        TestPlatform.install()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-question-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
        server.password = "pw"
    }

    isolated deinit {
        server.stop()
    }

    /// A question the agent itself asked (Codex's request_user_input) is
    /// shown the same way, and its answers go to the agent.
    @Test func testAnAgentsOwnQuestionIsAnsweredToIt() throws {
        let agent = QuietAgent()
        let record = SessionRecord(info: SessionInfo(id: "c", agent: .codex, cwd: "/tmp", title: "c", created: 0), process: agent)
        server.sessions = [record]
        let request = ApprovalRequest(id: "codex-7", tool: "request_user_input", summary: "Which color?",
                                      questions: [AgentQuestion(question: "Which color?", options: [.init(label: "Red"), .init(label: "Blue")])])
        server.handle(.question(request), from: record)
        #expect(record.info.pendingApproval == request)
        let body = Envelope.approve(session: "c", id: "codex-7", allow: true, answers: ["Which color?": "Red"]).encoded()
        #expect((server.route(HTTPRequest(method: "POST", path: "/api/sessions/c/approve", headers: ["authorization": "Bearer pw"], body: body)).status) == 200)
        #expect((agent.answered.first?.0) == "codex-7")
        #expect((agent.answered.first?.1) == ["Which color?": "Red"])
        #expect(record.info.pendingApproval == nil)
    }
}
}
