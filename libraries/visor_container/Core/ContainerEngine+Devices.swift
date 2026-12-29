// The devices left in a container, looked at a while after its start
// (ContainerDevices): a newer kernel may bring one that the list doesn't
// have. What there is is said in the log; nothing is stopped or deleted for
// it.

import Foundation

extension ContainerEngine {
    /// Never in the way of the start: on its own, and only after the pause.
    func lookAtDevices(_ machine: any ContainerMachine, _ layout: ContainerLayout) {
        let booting = generation, context = context
        Task { [weak self] in
            try? await Task.sleep(for: context.devicesPause)
            guard let self, await self.runs(booting) else { return }
            let log = layout.log(process: "devices")
            // Each start's own: it's read whole.
            try? FileManager.default.removeItem(at: log)
            let limit = Self.devicesSeconds
            let spec = ContainerProcessSpec(id: "devices-\(booting)", arguments: ["/bin/sh", "-c", ContainerDevices.listing(seconds: limit)], log: log)
            _ = try? await Self.run(machine.exec(spec), within: .seconds(limit + 10))
            guard await self.runs(booting) else { return }
            for line in Self.devices(said: Self.head(log, bytes: 1 << 20)) { context.log("container: \(line)") }
        }
    }

    /// How long its disk is looked at.
    static let devicesSeconds = 120

    /// What the log says of a listing.
    public static func devices(said listing: String) -> [String] {
        let found = ContainerDevices.unexpected(in: listing)
        guard found.sawDev else { return ["its devices couldn't be looked at"] }
        var lines: [String] = []
        if !found.paths.isEmpty {
            let more = found.paths.count > 20 ? " and \(found.paths.count - 20) more" : ""
            lines.append("devices in it that aren't covered: " + found.paths.prefix(20).joined(separator: ", ") + more)
        }
        if !found.sawDisk { lines.append("its disk wasn't looked through to the end for device files") }
        return lines.isEmpty ? ["no devices in it but the usual"] : lines
    }

    private func runs(_ booting: Int) -> Bool { generation == booting && machine != nil }

    private static func head(_ log: URL, bytes: Int) -> String {
        guard let file = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? file.close() }
        return String(decoding: (try? file.read(upToCount: bytes)) ?? Data(), as: UTF8.self)
    }
}
