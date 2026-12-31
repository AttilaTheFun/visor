// A server's admin sessions as the client reads them (`GET
// /api/admin-sessions`), a session's placement on its info, and the moves
// as the client asks for them.

@testable import VisorClient
import VisorProtocol
import XCTest

final class AdminSessionsTests: XCTestCase {
    func testThePlacementsAndTheTrailAreRead() throws {
        var placement = AdminPlacement(id: "p1", session: "s1", title: "Releases", movedBy: "a signed-in client", at: 100, until: 3700)
        let audit = AdminAuditEntry(at: 100, event: .movedIn, request: "p1", session: "s1", title: "Releases", by: "a signed-in client",
                                    detail: "until 2026-12-06 20:00 UTC")
        let body: JSONValue = .object(["placements": .array([placement.json]), "audit": .array([audit.json])])
        let read = try XCTUnwrap(AdminSessions(json: try XCTUnwrap(parseJSON(body.encoded()))))
        XCTAssertEqual(read.placements, [placement])
        XCTAssertEqual(read.audit, [audit])
        XCTAssertNil(AdminSessions(json: .object(["requests": .array([])])), "0.79's answer isn't one")
        // On a session's info, for its mark and Migrate….
        var info = SessionInfo(id: "s1", agent: .claude, cwd: "/", title: "Releases", created: 0)
        info.adminPlacement = placement
        info.adminContainer = true
        let again = SessionInfo(json: info.json)
        XCTAssertEqual(again?.adminPlacement, placement)
        XCTAssertEqual(again?.adminContainer, true)
        XCTAssertNil(placement.json["mayAdminister"].bool, "off unless the owner turned it on")
        placement.mayAdminister = true
        XCTAssertEqual(AdminPlacement(json: placement.json)?.mayAdminister, true)
        placement.state = .out
        XCTAssertFalse(placement.isActive)
    }

    /// Who the admin container's GitHub acts as, and its writes, latest
    /// first; a server that doesn't say has none.
    func testTheOwnersGitHubAndItsWritesAreRead() throws {
        let moved = AdminAuditEntry(at: 100, event: .movedIn, request: "p1", session: "s1", title: "Releases", by: "a signed-in client")
        let first = AdminAuditEntry(at: 200, event: .githubWrite, request: "", session: "s1", title: "Releases", by: "the admin container",
                                    detail: "push o/r: refs/heads/main 1111111..2222222 → 200")
        let second = AdminAuditEntry(at: 300, event: .githubWrite, request: "", session: "s1", title: "Releases", by: "the admin container",
                                     detail: "PUT api.github.com/repos/o/r/pulls/3/merge → 200")
        let standing = OwnerGitHubStanding(acting: true, login: "owner", said: "present, scope ok")
        let body: JSONValue = .object(["placements": .array([]), "audit": .array([moved.json, first.json, second.json]), "github": standing.json])
        let read = try XCTUnwrap(AdminSessions(json: try XCTUnwrap(parseJSON(body.encoded()))))
        XCTAssertEqual(read.github, standing)
        XCTAssertEqual(read.githubWrites, [second, first])
        let without = try XCTUnwrap(AdminSessions(json: .object(["placements": .array([])])))
        XCTAssertNil(without.github, "a server that doesn't say")
        XCTAssertNil(without.nimbus)
        // Nimbus as the admin: whether its key is kept, and the calls, latest first.
        let call = AdminAuditEntry(at: 400, event: .nimbusCall, request: "p1", session: "s1", title: "Releases", by: "an admin session (Releases)",
                                   detail: "nimbus: secret_set → 200")
        let nimbus = OwnerGitHubStanding(acting: true, said: "present")
        let withNimbus = try XCTUnwrap(AdminSessions(json: .object(["placements": .array([]), "audit": .array([first.json, call.json]),
                                                                     "nimbus": nimbus.json])))
        XCTAssertEqual(withNimbus.nimbus, nimbus)
        XCTAssertEqual(withNimbus.nimbusCalls, [call])
        XCTAssertEqual(withNimbus.githubWrites, [first])
        let refused = OwnerGitHubStanding(acting: false, said: "no one is signed in to GitHub in the owner's apps (Shireworks)")
        XCTAssertEqual(OwnerGitHubStanding(json: refused.json), refused)
        XCTAssertNil(refused.json["login"].string)
        let personal = OwnerGitHubStanding(acting: true, login: "owner", said: "present, scope ok", credential: "personal token", until: "2027-03-01")
        XCTAssertEqual(OwnerGitHubStanding(json: personal.json), personal)
    }

    func testTheMovesAreActionsOfTheirOwn() {
        XCTAssertNotEqual(SessionAction.moveIntoAdmin(hours: 8), SessionAction.moveIntoAdmin(hours: nil))
        XCTAssertNotEqual(SessionAction.moveOutOfAdmin, SessionAction.moveBack)
    }
}
