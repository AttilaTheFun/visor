// A container's restart that waits until none of its sessions works
// (VisorServer+IdleRestart).

import Foundation
import VisorProtocol

/// One asked for: in the server while it waits and restarts, and, once it
/// gave up, for its status to say why.
struct IdleRestart {
    var phase = ContainerIdleRestart.Phase.waiting
    let since: Date
    let until: Date
    var why: String?
    var watch: Task<Void, Never>?
}
