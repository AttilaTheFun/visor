import Foundation

/// Why an ElsewhereRequest got no answer, in words.
public struct ElsewhereError: LocalizedError, Equatable {
    public let why: String
    public var errorDescription: String? { why }
}
