// The VM a container is started in, kept as it's made: a LinuxContainer
// whose start failed ends its VM without a word of how that went, and
// gives it to nobody after.

import Containerization
import Synchronization

final class KeptVirtualMachine: VirtualMachineManager {
    private let manager: VZVirtualMachineManager
    private let made = Mutex<(any VirtualMachineInstance)?>(nil)

    init(_ manager: VZVirtualMachineManager) { self.manager = manager }

    var vm: (any VirtualMachineInstance)? { made.withLock { $0 } }

    func create(config: some VMCreationConfig) async throws -> any VirtualMachineInstance {
        let vm = try manager.create(config: config)
        made.withLock { $0 = vm }
        return vm
    }
}
