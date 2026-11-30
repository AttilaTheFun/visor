// Codex's words reach the session as they stream, or whole when its
// message completes: a message Codex sent only whole is shown once, and a
// streamed one is not shown again when it completes.

import Foundation
@testable import VisorAgent
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class CodexMessageTests {
    init() { TestPlatform.install() }

    @Test func testACompletedMessageCarriesItsWords() {
        let line = #"{"method":"item/completed","params":{"threadId":"t","turnId":"u","item":{"type":"agentMessage","id":"m1","text":"All done."}}}"#
        let outputs = CodexOutput.parse(line)
        #expect(outputs.count == 2)
        guard case .messageCompleted(let item, let text)? = outputs.first else { Issue.record("no message"); return }
        #expect(item == "m1")
        #expect(text == "All done.")
        guard case .itemCompleted(let id, false)? = outputs.last else { Issue.record("not completed"); return }
        #expect(id == "m1")
    }

    /// A request Codex makes is declined as its method takes a no: current
    /// Codex rejects the older protocol's `denied` for its v2 approvals.
    @Test func testARequestIsDeclinedInItsOwnWords() {
        func result(_ method: String) -> [String: Any]? {
            CodexAppServerProcess.declining(4, method: method)["result"] as? [String: Any]
        }
        #expect(result("item/commandExecution/requestApproval")?["decision"] as? String == "decline")
        #expect(result("item/fileChange/requestApproval")?["decision"] as? String == "decline")
        #expect(result("execCommandApproval")?["decision"] as? String == "denied")
        #expect(result("applyPatchApproval")?["decision"] as? String == "denied")
        #expect((result("item/permissions/requestApproval")?["permissions"] as? [String: Any])?.isEmpty == true)
        #expect(result("mcpServer/elicitation/request")?["action"] as? String == "decline")
        let other = CodexAppServerProcess.declining(4, method: "item/tool/call")
        #expect(other["result"] == nil)
        #expect((other["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect(other["id"] as? Int == 4)
        // As CodexOutput reads them: each such request is `asked`.
        let line = #"{"id":4,"method":"item/commandExecution/requestApproval","params":{"threadId":"t","turnId":"u","itemId":"c","startedAtMs":1}}"#
        guard case .asked(4, "item/commandExecution/requestApproval")? = CodexOutput.parse(line).first else {
            Issue.record("not asked")
            return
        }
    }

    @Test func testAWholeMessageIsShownOnceAndAStreamedOneNotAgain() async {
        let process = CodexAppServerProcess(cwd: "/tmp", skipPermissions: true, resume: nil)
        // Sent only whole: shown as it completes.
        process.say(item: "a", text: "Whole.", whole: true)
        // Streamed, then completed with the same words: shown once.
        process.say(item: "b", text: "Stre", whole: false)
        process.say(item: "b", text: "amed.", whole: false)
        process.say(item: "b", text: "Streamed.", whole: true)
        // The next message, to read up to.
        process.say(item: "c", text: "Next.", whole: true)
        var said: [String] = []
        for await event in process.events {
            guard case .delta(let message, let text) = event else { continue }
            said.append("\(message): \(text)")
            if message == "c" { break }
        }
        #expect(said == ["a: Whole.", "b: Stre", "b: amed.", "c: Next."])
    }
}
}
