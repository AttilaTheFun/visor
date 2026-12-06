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
        placement.state = .out
        XCTAssertFalse(placement.isActive)
    }

    func testTheMovesAreActionsOfTheirOwn() {
        XCTAssertNotEqual(SessionAction.moveIntoAdmin(hours: 8), SessionAction.moveIntoAdmin(hours: nil))
        XCTAssertNotEqual(SessionAction.moveOutOfAdmin, SessionAction.moveBack)
    }
}
