// A folder's project directory, named as Claude Code names it: every
// UTF-16 unit that isn't an ASCII letter or digit as "-".

import ClaudeTranscript
import Foundation
import Testing

@Suite struct ProjectDirectoryNameTests {
    private func name(_ path: String) -> String { ClaudeSessionFiles.projectDirectoryName(for: path, followingLinks: false) }

    @Test func aSpaceIsADashAsEverythingButLettersAndDigitsIs() {
        #expect(name("/Users/someone/Library/Application Support/Visor/Sessions/Claude/44txkc3y")
            == "-Users-someone-Library-Application-Support-Visor-Sessions-Claude-44txkc3y")
        #expect(name("/Volumes/Sessions/Claude/a_b.c+d@e") == "-Volumes-Sessions-Claude-a-b-c-d-e")
    }

    @Test func lettersOutsideASCIIAreDashesOneAUTF16Unit() {
        #expect(name("/tmp/é") == "-tmp--")
        #expect(name("/tmp/😀") == "-tmp---")
    }
}
