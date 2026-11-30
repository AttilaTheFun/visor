/// Something the end-to-end run couldn't do, in words.
struct E2EFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}
