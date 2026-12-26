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

    @Test func nothingToWaitForIsSaidToo() {
        #expect(log.ended(at: since, stillWorking: 0) == "update 0.104.1: installs at once: no turn is in its way")
    }
}
