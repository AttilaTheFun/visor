// An update's relaunch refused only because an earlier one is still being
// watched (409: a Restart Server just before) is asked again until the
// watch ends, not reported failed (the Mini's 0.76.2, failed with "An
// update is still being watched; try again in 656 s."); any other refusal
// fails at once; a watch that outlasts the longest one fails.

import Foundation
import Testing
import VisorUpdateInstall

@MainActor
struct UpdateRelaunchTests {
    /// The answers given in turn, and the pauses taken.
    final class Script {
        var answers: [UpdateRelaunch.Attempt]
        var asked = 0
        var paused: [Duration] = []

        init(_ answers: [UpdateRelaunch.Attempt]) { self.answers = answers }

        func attempt() -> UpdateRelaunch.Attempt {
            asked += 1
            return answers.isEmpty ? .started : answers.removeFirst()
        }
    }

    private func run(_ script: Script, longestWait: Duration = UpdateRelaunch.longestWait) async -> String? {
        await UpdateRelaunch.run(attempt: { script.attempt() }, pause: { script.paused.append($0) }, longestWait: longestWait)
    }

    @Test func startedAtOnceIsDone() async {
        let script = Script([.started])
        #expect(await run(script) == nil)
        #expect(script.asked == 1 && script.paused.isEmpty)
    }

    @Test func watchedIsAskedAgainUntilItStarts() async {
        let watched = UpdateRelaunch.Attempt.watched("An update is still being watched; try again in 656 s.")
        let script = Script([watched, watched, watched, .started])
        #expect(await run(script) == nil, "no failure for a watch that ends")
        #expect(script.asked == 4)
        #expect(script.paused == [UpdateRelaunch.retryEvery, UpdateRelaunch.retryEvery, UpdateRelaunch.retryEvery])
    }

    @Test func anyOtherRefusalFailsAtOnce() async {
        let script = Script([.failed("not a build of Visor")])
        #expect(await run(script) == "not a build of Visor")
        #expect(script.asked == 1 && script.paused.isEmpty)
    }

    @Test func aWatchThatOutlastsTheLongestFails() async {
        let script = Script(Array(repeating: .watched("still being watched"), count: 100))
        let why = await run(script, longestWait: .seconds(90))
        #expect(why?.contains("still being watched") == true, "\(why ?? "nil")")
        #expect(script.asked == 4, "asked at 0, 30, 60 and 90 s, then given up")
    }

    @Test func theLongestWaitCoversTheServersLongestWatch() {
        // RelaunchWatchLock.longest: 600 + 120 s.
        #expect(UpdateRelaunch.longestWait > .seconds(720))
    }
}
