// This Mac's Rosetta for Linux, and its installation: Apple's own, which
// asks the person at the Mac, so it is begun by their click alone.

import Virtualization
import VisorContainerCore

extension RosettaAvailability {
    public static var current: RosettaAvailability {
        switch VZLinuxRosettaDirectoryShare.availability {
        case .installed: .installed
        case .notInstalled: .notInstalled
        case .notSupported: .notSupported
        @unknown default: .notSupported
        }
    }

    public static func install() async throws { try await VZLinuxRosettaDirectoryShare.installRosetta() }
}
