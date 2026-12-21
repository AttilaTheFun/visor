// What a session's changes tell the user: a turn finished, an agent
// waiting for approval or asking, a goal achieved, the agent's own words. A notification's id names its
// computer and session whatever the computer's address holds (a URL's
// slashes), and one made the old way still reads; a turn that finished
// says the agent's words, or that it is ready, never the user's own
// message back. A session switched off tells nothing, nor does a kind it
// switched off, nor a turn of mail ending, nor anything while Settings has
// this device's notifications off.

@testable import VisorClient
import VisorProtocol
import VisorServices
import XCTest

@MainActor
final class NotificationTests: XCTestCase {
    final class Told: VisorNotificationService {
        var said: [(id: String, title: String, body: String)] = []
        func requestPermission() {}
        func notify(id: String, title: String, body: String) { said.append((id, title, body)) }
    }

    func testChangesThatAreTold() {
        let told = Told()
        VisorHost.notifications = told
        defer { VisorHost.notifications = nil }
        let host = AgentServerConnection(record: AgentServerRecord(id: "h", name: "Mac", address: "mac.local", secret: ""))
        var working = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "Sync", busy: true, created: 0)
        working.goal = "Ship it"
        var done = working
        done.busy = false
        done.goal = nil
        done.preview = "Shipped."
        host.notifyChanges(from: [working], to: [done])
        XCTAssertEqual(told.said.map(\.title), ["Sync: goal achieved"], "a goal achieved says so, not also the turn")
        var waiting = done
        waiting.goal = nil
        waiting.pendingApproval = ApprovalRequest(id: "a", tool: "Bash", summary: "rm -rf build")
        var idle = done
        idle.goal = nil
        host.notifyChanges(from: [idle], to: [waiting])
        XCTAssertEqual(told.said.last?.title, "Sync is waiting")
        XCTAssertEqual(told.said.last?.body, "Allow Bash? rm -rf build")
        var busy = idle
        busy.busy = true
        host.notifyChanges(from: [busy], to: [idle])
        XCTAssertEqual(told.said.last?.title, "Sync finished")
        XCTAssertEqual(told.said.last?.id, VisorNotificationID(computer: "mac.local", session: "s", kind: "turn").rawValue)
        // A session seen for the first time is not news.
        let count = told.said.count
        host.notifyChanges(from: [], to: [idle])
        XCTAssertEqual(told.said.count, count)
    }

    /// Settings off: the device tells nothing, and says every kind is
    /// muted (an older server's "waiting" too) when it registers. On, each
    /// kind as the session tells it: one switched off isn't told, an
    /// approval and a question are kinds of their own, and the agent's own
    /// notification is told once, by its id.
    func testWhatTheDeviceAndTheSessionAllow() {
        let told = Told()
        VisorHost.notifications = told
        let preferences = VisorPreferences.shared
        defer {
            VisorHost.notifications = nil
            preferences.setNotificationsOn(true)
        }
        preferences.setNotificationsOn(false)
        XCTAssertEqual(preferences.mutedList, ["turn", "goal", "failed", "permission", "question", "custom", "waiting"])
        let host = AgentServerConnection(record: AgentServerRecord(id: "h", name: "Mac", address: "mac.local", secret: ""))
        let busy = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "Sync", busy: true, created: 0)
        var idle = busy
        idle.busy = false
        host.notifyChanges(from: [busy], to: [idle])
        XCTAssertTrue(told.said.isEmpty, "this device wants none")

        preferences.setNotificationsOn(true)
        XCTAssertEqual(preferences.mutedList, [])
        var turnOff = busy
        turnOff.notificationsOff = ["turn", "permission"]
        var turnOffIdle = turnOff
        turnOffIdle.busy = false
        host.notifyChanges(from: [turnOff], to: [turnOffIdle])
        var waiting = turnOffIdle
        waiting.pendingApproval = ApprovalRequest(id: "a", tool: "Bash", summary: "ls")
        host.notifyChanges(from: [turnOffIdle], to: [waiting])
        XCTAssertTrue(told.said.isEmpty, "the session's turn and approvals off")
        var asking = turnOffIdle
        asking.pendingApproval = ApprovalRequest(id: "q", tool: "AskUserQuestion", summary: "",
                                                 questions: [AgentQuestion(question: "Which branch?", options: [])])
        host.notifyChanges(from: [turnOffIdle], to: [asking])
        XCTAssertEqual(told.said.map(\.title), ["Sync asks"], "a question is its own kind")

        var noted = turnOffIdle
        noted.notification = SessionNotification(id: "n1", text: "Hourly: CI green.", at: 1)
        host.notifyChanges(from: [turnOffIdle], to: [noted])
        XCTAssertEqual(told.said.last?.title, "Sync")
        XCTAssertEqual(told.said.last?.body, "Hourly: CI green.")
        XCTAssertEqual(told.said.last?.id, VisorNotificationID(computer: "mac.local", session: "s", kind: "custom").rawValue)
        let count = told.said.count
        host.notifyChanges(from: [noted], to: [noted])
        XCTAssertEqual(told.said.count, count, "the same one isn't told twice")
        var customOff = noted
        customOff.notificationsOff = ["custom"]
        customOff.notification = SessionNotification(id: "n2", text: "Hourly: nothing new.", at: 2)
        host.notifyChanges(from: [noted], to: [customOff])
        XCTAssertEqual(told.said.count, count, "custom ones off")
    }

    /// A turn that ends on what it began with — the user's message, the
    /// reply not read yet — says it is ready; one that ends on the
    /// agent's words says them, however soon they were listed.
    func testAFinishedTurnNeverSaysTheUsersOwnMessage() {
        let told = Told()
        VisorHost.notifications = told
        defer { VisorHost.notifications = nil }
        let host = AgentServerConnection(record: AgentServerRecord(id: "h", name: "Mac", address: "mac.local", secret: ""))
        var idle = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "Fix", created: 0)
        idle.preview = "Earlier reply."
        var asked = idle
        asked.busy = true
        asked.preview = "Please fix the build"
        var ended = asked
        ended.busy = false
        host.notifyChanges(from: [idle], to: [asked])
        host.notifyChanges(from: [asked], to: [ended])
        XCTAssertEqual(told.said.last?.body, "Ready for your reply")
        // The reply listed while the turn still ran, then the turn ending.
        var replied = asked
        replied.preview = "Fixed: the import was missing."
        var finished = replied
        finished.busy = false
        host.notifyChanges(from: [ended], to: [asked])
        host.notifyChanges(from: [asked], to: [replied])
        host.notifyChanges(from: [replied], to: [finished])
        XCTAssertEqual(told.said.last?.body, "Fixed: the import was missing.")
    }

    /// A session whose notifications are off tells nothing; a turn of mail
    /// ending tells nothing, but an approval asked in it does.
    func testASessionSwitchedOffAndATurnOfMailAreNotTold() {
        let told = Told()
        VisorHost.notifications = told
        defer { VisorHost.notifications = nil }
        let host = AgentServerConnection(record: AgentServerRecord(id: "h", name: "Mac", address: "mac.local", secret: ""))
        var busy = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "Sync", busy: true, created: 0)
        busy.turnOrigin = .mail
        var idle = busy
        idle.busy = false
        host.notifyChanges(from: [busy], to: [idle])
        XCTAssertTrue(told.said.isEmpty, "a turn of mail ending")
        var waiting = busy
        waiting.pendingApproval = ApprovalRequest(id: "a", tool: "Bash", summary: "ls")
        host.notifyChanges(from: [busy], to: [waiting])
        XCTAssertEqual(told.said.map(\.title), ["Sync is waiting"], "an approval during mail is told")

        var muted = busy
        muted.turnOrigin = .user
        muted.notifications = false
        var mutedIdle = muted
        mutedIdle.busy = false
        host.notifyChanges(from: [muted], to: [mutedIdle])
        var mutedWaiting = muted
        mutedWaiting.pendingApproval = ApprovalRequest(id: "b", tool: "Bash", summary: "ls")
        host.notifyChanges(from: [muted], to: [mutedWaiting])
        XCTAssertEqual(told.said.count, 1, "switched off: neither the turn nor the approval")
    }

    func testAnIDNamesItsComputerAndSessionWhateverTheAddressHolds() throws {
        let id = VisorNotificationID(computer: "https://host/path", session: "abc", kind: "turn")
        let target = try XCTUnwrap(VisorNotificationID.target(of: id.rawValue))
        XCTAssertEqual(target.computer, "https://host/path")
        XCTAssertEqual(target.session, "abc")
        XCTAssertEqual(id.thread, "https://host/path\u{1E}abc")
    }

    func testAnOldIDStillReads() throws {
        let target = try XCTUnwrap(VisorNotificationID.target(of: "studio.local:7878/abc/approval"))
        XCTAssertEqual(target.computer, "studio.local:7878")
        XCTAssertEqual(target.session, "abc")
        XCTAssertNil(VisorNotificationID.target(of: "abc"))
    }
}
