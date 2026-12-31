// Where the client writes what it needs only for a while (a picked file's
// preview, a dropped file's copy, a video read for its thumbnail): the
// folder the app gives (Visor on the Mac: its own in the Visor volume's
// tmp/, emptied at each start), else the system's temporary folder. Visor keeps nothing
// outside its volume and its container (docs/sandboxed.md).

import Foundation
import Synchronization

public enum ClientTemporaryFolder {
    /// The folder the app gives, set once at its start; nil: the system's.
    public static let given = Mutex<URL?>(nil)

    /// Where to write now.
    public static var url: URL { given.withLock { $0 } ?? FileManager.default.temporaryDirectory }
}
