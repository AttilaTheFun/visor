// Visor's own two containers, as a `--devices` run beside them sees them
// (DeviceCheck): the process that holds each one's disk open, its VM, as
// lsof lists it. Nothing of theirs is opened or asked.

import DiskVolumes
import Foundation
import VisorContainerCore

struct OtherContainers: Equatable {
    /// Each one's name and the processes that hold its disk; none: it
    /// isn't running, or this can't tell.
    let running: [String: Set<Int32>]

    static func look() -> OtherContainers {
        let volumes = DiskVolumes.locate(dataDirectory: VisorFolders.locate().data)
        var running: [String: Set<Int32>] = [:]
        for (name, container) in [("Sessions", ContainerLayout.sessions), ("Admin", ContainerLayout.admin)] {
            guard let layout = try? ContainerLayout.locate(volumes, container: container),
                  FileManager.default.fileExists(atPath: layout.rootfs.path) else { continue }
            let holders = holders(of: layout.rootfs.path)
            if !holders.isEmpty { running[name] = holders }
        }
        return OtherContainers(running: running)
    }

    /// What it says of them, in one line.
    var words: String {
        running.isEmpty ? "Visor's own containers: none seen running (or it can't be told from here)"
            : "Visor's own containers running: " + running.sorted { $0.key > $1.key }
                .map { "\($0.key) (its VM's process \($0.value.sorted().map(String.init).joined(separator: ", ")))" }.joined(separator: " and ")
    }

    private static func holders(of path: String) -> Set<Int32> {
        let lsof = Process(), output = Pipe()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-nP", "-t", "--", path]
        lsof.standardOutput = output
        lsof.standardError = FileHandle.nullDevice
        guard (try? lsof.run()) != nil else { return [] }
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        lsof.waitUntilExit()
        return Set(said.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) })
    }
}
