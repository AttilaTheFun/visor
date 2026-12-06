// A server's admin sessions as the client reads them (`GET
// /api/admin-sessions`), and a session's request on its info.

@testable import VisorClient
import VisorProtocol
import XCTest

final class AdminSessionsTests: XCTestCase {
    func testTheListAndTheTrailAreRead() throws {
        var approved = AdminRequest(id: "r1", session: "s1", title: "Releases", reason: "to merge #12", minutes: 30, asked: 100, state: .approved)
        approved.decidedBy = "an approver"
        approved.until = 1900
        let audit = AdminAuditEntry(at: 200, event: .movedIn, request: "r1", session: "s1", title: "Releases", by: "Visor", detail: "in")
        let body: JSONValue = .object(["requests": .array([approved.json]), "audit": .array([audit.json])])
        let read = try XCTUnwrap(AdminSessions(json: try XCTUnwrap(parseJSON(body.encoded()))))
        XCTAssertEqual(read.requests, [approved])
        XCTAssertEqual(read.audit, [audit])
        XCTAssertNil(AdminSessions(json: .object(["error": .string("x")])), "not one")
        // On a session's info, for its card.
        var info = SessionInfo(id: "s1", agent: .claude, cwd: "/", title: "Releases", created: 0)
        info.adminRequest = approved
        info.adminContainer = true
        let again = SessionInfo(json: info.json)
        XCTAssertEqual(again?.adminRequest, approved)
        XCTAssertEqual(again?.adminContainer, true)
    }
}
