// The clean-up pass's guard: a cleaned transcript stands in for what was heard
// only when it isn't empty and isn't much longer (a model that answered the
// message, or added to it).

import Testing
import VisorServices

@Suite struct VisorCleanupCheckTests {
    @Test func aShorterOrSimilarCleanupIsTaken() {
        let heard = "um so check the uh admin container no wait the sessions container"
        #expect(VisorCleanupCheck.accepts("Check the sessions container.", for: heard))
        #expect(VisorCleanupCheck.accepts("Hi.", for: "hi"), "short ones get room for punctuation")
    }

    @Test func anEmptyOrMuchLongerOneIsNot() {
        #expect(!VisorCleanupCheck.accepts("  \n", for: "check the logs"))
        let answer = "Sure! Here's how to check the logs: open the Console app, filter by Visor, and look for errors in the last hour."
        #expect(!VisorCleanupCheck.accepts(answer, for: "check the logs"))
    }
}
