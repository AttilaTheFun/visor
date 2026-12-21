// Codex's app-server lines as CodexOutput reads them: a completed message
// with its words, a request it makes.

import Foundation
@testable import VisorAgent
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

    /// A request Codex makes (an approval) is read as `asked`.
    @Test func testARequestIsReadAsAsked() {
        let line = #"{"id":4,"method":"item/commandExecution/requestApproval","params":{"threadId":"t","turnId":"u","itemId":"c","startedAtMs":1}}"#
        guard case .asked(4, "item/commandExecution/requestApproval")? = CodexOutput.parse(line).first else {
            Issue.record("not asked")
            return
        }
    }
}
}
