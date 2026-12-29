// What the server's log says of an update's wait for sessions: once as it
// begins, once as it ends, with the reason.

import Foundation
import Testing
import VisorUpdateInstall

struct UpdateWaitLogTests {
    private let since = Date(timeIntervalSince1970: 1_798_238_767)
    private var log: UpdateWaitLog { UpdateWaitLog(version: "0.104.1", since: since, until: since.addingTimeInterval(1800)) }

    @Test func itsBeginningIsSaidOnce() {
        var log = log
        #expect(log.waiting(for: 3) == "update 0.104.1: waits for 3 sessions' turns to finish, and installs by 2026-12-25T23:16:07Z at the latest")
        #expect(log.waiting(for: 2) == nil)
        #expect(log.waiting(for: 1) == nil)
    }

    @Test func itEndsAsTheTurnsDo() {
        var log = log
        _ = log.waiting(for: 1)
        #expect(log.ended(at: since.addingTimeInterval(150), stillWorking: 0)
            == "update 0.104.1: installs after waiting 2 min 30 s: no turn is in its way any more")
    }

    @Test func itEndsWhenItsTimeRunsOut() {
        var log = log
        _ = log.waiting(for: 4)
        #expect(log.ended(at: since.addingTimeInterval(1800), stillWorking: 1)
            == "update 0.104.1: installs after waiting 30 min 0 s, its longest, and cuts short 1 session's turn, told to carry on when the server is back")
    }

    @Test func backgroundWorkIsCountedApart() {
        var log = log
        #expect(log.waiting(for: 0, background: 2)
            == "update 0.104.1: waits for 2 sessions' background work to finish, and installs by 2026-12-25T23:16:07Z at the latest")
        #expect(log.ended(at: since.addingTimeInterval(1800), stillWorking: 1, background: 1)
            == "update 0.104.1: installs after waiting 30 min 0 s, its longest, and cuts short 1 session's turn and 1 session's background work, "
            + "told to carry on when the server is back")
    }

    @Test func itsBeingCalledOffIsSaid() {
        #expect(log.calledOff(at: since.addingTimeInterval(61)) == "update 0.104.1: called off after waiting 1 min 1 s: nothing was installed")
    }

    @Test func thePersonIsToldWhomItWaitsFor() {
        func words(_ turns: [String], _ background: [String]) -> String {
            UpdateWaiting(version: "0.104.1", until: since, turns: turns, background: background).words { _ in "21:40" }
        }
        #expect(words(["A"], []) == "Update 0.104.1 waits for 1 session to finish its turn (A), and installs by 21:40 at the latest.")
        #expect(words(["A", "B", "C", "D"], ["E"]) == "Update 0.104.1 waits for 4 sessions to finish their turns (A, B, C, …) "
            + "and for what 1 session runs in the background (E), and installs by 21:40 at the latest.")
        #expect(words([], ["E", "F"]) == "Update 0.104.1 waits for what 2 sessions run in the background (E, F), and installs by 21:40 at the latest.")
    }

    @Test func nothingToWaitForIsSaidToo() {
        #expect(log.ended(at: since, stillWorking: 0) == "update 0.104.1: installs at once: no turn is in its way")
    }
}
