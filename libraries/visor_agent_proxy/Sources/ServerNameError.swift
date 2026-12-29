// A server whose certificate isn't for the name it was asked for by.

struct ServerNameError: Error, CustomStringConvertible {
    let host: String
    var description: String { "its certificate isn't for \(host)" }
}
