// This Mac's open files, as the kernel counts them.

import Darwin
import VisorContainerCore

extension HostOpenFiles {
    /// Now; nil when the kernel won't say.
    public static var current: HostOpenFiles? {
        guard let open = number("kern.num_files"), let most = number("kern.maxfiles"),
              let mostPerProcess = number("kern.maxfilesperproc") else { return nil }
        return HostOpenFiles(open: open, most: most, mostPerProcess: mostPerProcess)
    }

    private static func number(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
    }
}
