/// Which computer a browser's password sheet asks for, and what was typed
/// for it. Pinned: another that starts asking meanwhile waits until the
/// person is done with this one, so that a password typed for one computer
/// never goes to another. Values alone; the sheet (BrowserPassword) tells it
/// how the computers stand, and connects.
public struct BrowserPasswordAsk {
    /// A computer as the sheet sees it.
    public struct Computer: Equatable, Sendable {
        public var id: String
        public var name: String
        /// Everywhere a password for it would go.
        public var addresses: [String]
        /// It wants a password.
        public var asks: Bool

        public init(id: String, name: String, addresses: [String], asks: Bool) {
            self.id = id
            self.name = name
            self.addresses = addresses
            self.asks = asks
        }
    }

    /// The computer asked for, as it was when the sheet began to ask; nil, none.
    public private(set) var asked: Computer?
    public private(set) var typed = ""
    /// Which asking this is: a field drawn for an earlier one is a stranger's.
    public private(set) var turn = 0
    /// The computers it was put off for, until the page opens again.
    private var putOff: Set<String> = []
    /// Those a password was given for: asked again, it wasn't taken, or no longer is.
    private var tried: Set<String> = []

    public init() {}

    /// The asked computer refused a password typed here before.
    public var refused: Bool { asked.map { tried.contains($0.id) } ?? false }

    /// How the computers stand now. The one asked for stays while it asks at
    /// the same addresses; else what was typed goes, and the first that asks
    /// is next.
    public mutating func follow(_ computers: [Computer]) {
        if stands(computers) { return }
        pin(computers.first { $0.asks && !putOff.contains($0.id) })
    }

    /// What a field drawn for `turn` holds now.
    public mutating func type(_ text: String, turn: Int) {
        guard turn == self.turn, asked != nil else { return }
        typed = text
    }

    /// The password, and the computer it goes to; nil when nothing was typed,
    /// or the computer no longer stands as the sheet said.
    public mutating func signIn(_ computers: [Computer]) -> (id: String, password: String)? {
        guard stands(computers), let asked, !typed.isEmpty else {
            follow(computers)
            return nil
        }
        let password = typed
        tried.insert(asked.id)
        pin(nil)
        return (asked.id, password)
    }

    /// Put off until the page opens again; the next that asks is asked for.
    public mutating func notNow(_ computers: [Computer]) {
        guard let asked else { return }
        putOff.insert(asked.id)
        pin(nil)
        follow(computers)
    }

    private func stands(_ computers: [Computer]) -> Bool {
        guard let asked, let now = computers.first(where: { $0.id == asked.id }) else { return false }
        // Their order says only which is tried first.
        return now.asks && Set(now.addresses) == Set(asked.addresses)
    }

    private mutating func pin(_ computer: Computer?) {
        asked = computer
        typed = ""
        turn += 1
    }
}
