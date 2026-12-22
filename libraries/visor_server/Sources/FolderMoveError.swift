// Why a session can't be given another working directory (FolderMove), in
// words a person reads: the inspector's sheet shows them as they are.

import Foundation

/// Why a session can't be given a folder.
public enum FolderMoveError: Error, Equatable, LocalizedError {
    /// Not a path from the root ("~" aside).
    case notAbsolute(String)
    case missing(String)
    case notAFolder(String)
    case unreadable(String)
    /// The folder it's in already, by the same name.
    case sameFolder(String)
    /// A file of the conversation's is in the new project already.
    case taken(String)

    public var errorDescription: String? {
        switch self {
        case .notAbsolute(let path): "\(path) is not a full path (one from /)."
        case .missing(let path): "There is no \(path)."
        case .notAFolder(let path): "\(path) is a file, not a folder."
        case .unreadable(let path): "\(path) can't be read."
        case .sameFolder(let path): "The session is in \(path) already."
        case .taken(let path): "\(path) is there already: the conversation was not moved."
        }
    }
}
