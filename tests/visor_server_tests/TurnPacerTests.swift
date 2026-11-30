// A session's turn states as they are told (TurnPacer): each change at
// once, but a tool call's state held for at least its hold once told; what
// changes meanwhile waits, the latest of it told after, but a call not yet
// told is never passed over; what the person has to answer is told at once.

import Foundation
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite struct TurnPacerTests {
    let held: Duration = .milliseconds(500)
    let start = ContinuousClock.now

    func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    static func tool(_ id: String) -> TurnState { TurnState(.waiting, waits: [TurnWait(kind: .tool, id: id, label: "Read: \(id)")]) }

    static func said(_ states: [TurnState]) -> [String] { states.map(ServerTests.TurnStateTests.said) }

    @Test func aToolThatEndsAtOnceIsHeldThenTheLatestIsTold() {
        var pacer = TurnPacer()
        #expect(Self.said(pacer.offer(TurnState(.thinking), at: at(0), held: held)) == ["thinking"])
        #expect(Self.said(pacer.offer(Self.tool("a"), at: at(100), held: held)) == ["waiting tool:Read: a"])
        // Its result 20 ms later: thinking, then words, wait for the hold.
        #expect(pacer.offer(TurnState(.thinking), at: at(120), held: held).isEmpty)
        #expect(pacer.offer(TurnState(.responding), at: at(300), held: held).isEmpty)
        #expect(pacer.nextRelease(held: held) == at(600))
        #expect(pacer.flush(at: at(599), held: held).isEmpty)
        #expect(Self.said(pacer.flush(at: at(600), held: held)) == ["responding"], "the latest, once the hold is over")
        #expect(pacer.nextRelease(held: held) == nil)
    }

    @Test func everyToolIsToldEachForItsHold() {
        var pacer = TurnPacer()
        _ = pacer.offer(Self.tool("a"), at: at(0), held: held)
        // b and c begin and end while a is held: each is told in turn.
        for (state, ms) in [(TurnState(.thinking), 10), (Self.tool("b"), 20), (TurnState(.thinking), 30), (Self.tool("c"), 40),
                            (TurnState(.thinking), 50), (TurnState.idle, 60)] {
            #expect(pacer.offer(state, at: at(ms), held: held).isEmpty)
        }
        #expect(Self.said(pacer.flush(at: at(500), held: held)) == ["waiting tool:Read: b"])
        #expect(pacer.nextRelease(held: held) == at(1000))
        #expect(Self.said(pacer.flush(at: at(1000), held: held)) == ["waiting tool:Read: c"])
        #expect(Self.said(pacer.flush(at: at(1500), held: held)) == ["idle"])
    }

    @Test func aToolsLabelComingIsNoHold() {
        var pacer = TurnPacer()
        _ = pacer.offer(TurnState(.waiting, waits: [TurnWait(kind: .tool, id: "a", label: "Bash")]), at: at(0), held: held)
        #expect(Self.said(pacer.offer(TurnState(.waiting, waits: [TurnWait(kind: .tool, id: "a", label: "Bash: ls")]), at: at(80), held: held))
                == ["waiting tool:Bash: ls"])
        // Held from when it was first told, not from its label.
        #expect(pacer.offer(TurnState(.thinking), at: at(200), held: held).isEmpty)
        #expect(pacer.nextRelease(held: held) == at(500))
    }

    @Test func anApprovalIsToldAtOnce() {
        var pacer = TurnPacer()
        _ = pacer.offer(Self.tool("a"), at: at(0), held: held)
        let approval = TurnState(.waiting, waits: [TurnWait(kind: .approval, id: "p", label: "Bash")])
        #expect(Self.said(pacer.offer(approval, at: at(10), held: held)) == ["waiting approval:Bash"])
        #expect(pacer.nextRelease(held: held) == nil)
    }

    @Test func noHoldTellsEachChange() {
        var pacer = TurnPacer()
        _ = pacer.offer(Self.tool("a"), at: at(0), held: .zero)
        #expect(Self.said(pacer.offer(TurnState(.thinking), at: at(0), held: .zero)) == ["thinking"])
    }
}
}
