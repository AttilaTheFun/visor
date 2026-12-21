// A server's sockets where VISOR_RUNTIME_DIR says, when its home can't hold
// one (a folder shared into a container over virtiofs: Shireworks' primary
// container's /root). The SSH socket and the driver's go there. Unset,
// nothing moves.

import Foundation
@testable import VisorAgent
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class RuntimeDirectoryTests {
    init() { TestPlatform.install() }

    isolated deinit {
        VisorServer.socketPathOverride = nil
    }

    @Test func testTheVariableNamesTheSocketsFolder() {
        #expect(VisorServer.runtimeDirectory(in: [:]) == nil)
        #expect(VisorServer.runtimeDirectory(in: ["VISOR_RUNTIME_DIR": "  "]) == nil, "empty is unset")
        #expect(VisorServer.runtimeDirectory(in: ["XDG_RUNTIME_DIR": "/run/user/1000"]) == nil, "not XDG's: a desktop's goes when the user's last session ends")
        #expect((VisorServer.runtimeDirectory(in: ["VISOR_RUNTIME_DIR": "/run/visor"])?.path) == "/run/visor")
        #expect(AgentChildren.socketFolder(environment: ["VISOR_RUNTIME_DIR": "/run/visor"]).path == "/run/visor/hosts")
        #expect(AgentChildren.socketFolder(environment: [:]) == AgentChildren.folder, "in the agents' folder, as before")
    }
}
}
