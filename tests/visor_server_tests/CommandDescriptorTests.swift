// The commands a server runs leave no file open behind them: a server runs
// for weeks, and Foundation on Linux (6.4) can crash as it starts a process
// with some 1,300 files open.

import Foundation
import Testing
@testable import VisorSystem

extension ServerTests {
@Suite @MainActor final class CommandDescriptorTests {
    init() { TestPlatform.install() }

    private var open: Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }

    /// A command of each kind: read to its end, given input, asked and
    /// ended, and one that can't start.
    private func commands(_ count: Int) async {
        let home = FileManager.default.temporaryDirectory
        for _ in 0..<count {
            #expect(await Command.output("/bin/echo", ["said"], errors: false)?.text == "said\n")
            let given = await Command.output("/bin/cat", [], environment: [:], directory: home, errors: false, input: Data("given".utf8),
                                             every: .seconds(1), stopping: { false })
            #expect(given?.text == "given")
            #expect(await Command.ask("/bin/cat", [], saying: ["asked"], environment: [:], answer: { $0 }) == "asked")
            #expect(await Command.output("/nonexistent/command", [], errors: false) == nil)
        }
    }

    @Test func commandsLeaveNoFileOpen() async throws {
        // What the system opens once, for the first of them, isn't theirs.
        await commands(10)
        let before = open
        try #require(before > 0)
        await commands(40)
        // The last ones' threads may still be ending; other suites run beside this one.
        for _ in 0..<50 where open > before + 20 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(open <= before + 20, "\(open - before) more open after 160 commands")
    }
}
}
