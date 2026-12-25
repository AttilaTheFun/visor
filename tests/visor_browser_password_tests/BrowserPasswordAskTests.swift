import Testing
import VisorClient

struct BrowserPasswordAskTests {
    private typealias Computer = BrowserPasswordAsk.Computer
    private var first = Computer(id: "first", name: "Studio", addresses: ["http://studio:7433"], asks: false)
    private var second = Computer(id: "second", name: "Mini", addresses: ["http://mini:7433", "https://mini.example.com"], asks: true)
    private var ask = BrowserPasswordAsk()

    private mutating func type(_ text: String) { ask.type(text, turn: ask.turn) }

    /// Two computers, the one higher in the list answering late.
    @Test mutating func testAPasswordNeverGoesToAnotherThatAsksLater() {
        ask.follow([first, second])
        #expect(ask.asked?.id == "second")
        type("pearl-grove")
        first.asks = true
        ask.follow([first, second])
        #expect(ask.asked?.id == "second")
        #expect(ask.typed == "pearl-grove", "still being typed")
        let sent = ask.signIn([first, second])
        #expect(sent?.id == "second")
        #expect(sent?.password == "pearl-grove")
        // Then the other's turn, with nothing typed for it.
        second.asks = false
        ask.follow([first, second])
        #expect(ask.asked?.id == "first")
        #expect(ask.typed.isEmpty)
        #expect(!ask.refused)
        let nothing = ask.signIn([first, second])
        #expect(nothing?.id == nil)
    }

    /// Signed in otherwise, or gone from the list, while its password is typed.
    @Test(arguments: [true, false]) mutating func testOneThatStopsAskingTakesWhatWasTypedWithIt(gone: Bool) {
        first.asks = true
        ask.follow([second])
        type("pearl-grove")
        let drawn = ask.turn
        second.asks = false
        let now = gone ? [first] : [first, second]
        // Pressed before the sheet has followed: nothing is sent.
        var pressed = ask
        let early = pressed.signIn(now)
        #expect(early?.id == nil)
        #expect(pressed.asked?.id == "first")
        ask.follow(now)
        #expect(ask.asked?.id == "first")
        #expect(ask.typed.isEmpty)
        // A key that was on its way to the field drawn for the other.
        ask.type("pearl-grove", turn: drawn)
        #expect(ask.typed.isEmpty)
    }

    @Test mutating func testAChangedAddressClearsWhatWasTyped() {
        ask.follow([second])
        type("pearl-grove")
        second.addresses.reverse()
        ask.follow([second])
        #expect(ask.typed == "pearl-grove", "the same addresses, another first")
        second.addresses.append("http://elsewhere.example")
        var pressed = ask
        let early = pressed.signIn([second])
        #expect(early?.id == nil)
        ask.follow([second])
        #expect(ask.typed.isEmpty)
        #expect(ask.asked?.addresses == second.addresses, "and the new ones are shown")
    }

    @Test mutating func testNotNowGoesOnToTheNextAndDoesNotAskAgain() {
        first.asks = true
        ask.follow([first, second])
        type("pearl")
        ask.notNow([first, second])
        #expect(ask.asked?.id == "second")
        #expect(ask.typed.isEmpty)
        ask.notNow([first, second])
        #expect(ask.asked == nil)
        ask.follow([first, second])
        #expect(ask.asked == nil)
    }

    @Test mutating func testOneThatRefusesAPasswordSaysSo() {
        ask.follow([second])
        type("wrong")
        let sent = ask.signIn([second])
        #expect(sent?.id == "second")
        ask.follow([second])
        #expect(ask.asked?.id == "second")
        #expect(ask.refused)
        #expect(ask.typed.isEmpty)
    }
}
