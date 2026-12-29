// The devices covered in a container, and what a look at those left says.

import Foundation
import Testing
import VisorContainerCore

@Suite struct ContainerDevicesTests {
    @Test func whatProgramsNeedIsntCovered() {
        let covered = Set(ContainerDevices.covered)
        #expect(covered.count == ContainerDevices.covered.count)
        for name in ["vda", "vdb", "loop0", "loop-control", "ram15", "vsock", "fuse", "hvc0", "ttyS0", "tty0", "tty63", "console", "net", "vfio", "vport0p0", "vport1p0"] {
            #expect(covered.contains("/dev/\(name)"), "\(name)")
        }
        for name in ["null", "zero", "full", "random", "urandom", "tty", "ptmx", "pts", "shm", "mqueue", "kmsg", "fd", "stdin", "stdout", "stderr"] {
            #expect(!covered.contains("/dev/\(name)"), "\(name)")
        }
    }

    @Test func aCoveredDeviceIsNullAndAnotherIsNamed() {
        // vda is covered (it's /dev/null then); the other three aren't.
        let found = ContainerDevices.unexpected(in: """
            21b6 1:3 /dev/null
            21b6 1:3 /dev/vda
            21a4 1:b /dev/kmsg
            21b6 5:0 /dev/tty
            6180 fe:20 /dev/vdz
            2180 5:1 /dev/console9
            dev-done
            21b6 1:3 /root/box/dev/null
            61a4 fe:10 /root/my disk\u{1b}[31m
            disk-done

            """)
        #expect(found.paths == ["/dev/vdz", "/dev/console9", "/root/my disk?[31m"])
        #expect(found.sawDev && found.sawDisk)
    }

    @Test func aBlockDeviceWithNullsNumbersIsNamed() {
        #expect(ContainerDevices.unexpected(in: "61b6 1:3 /dev/ram3\n").paths == ["/dev/ram3"])
    }

    @Test func aLookThatFailedSaysSo() {
        #expect(ContainerEngine.devices(said: "") == ["its devices couldn't be looked at"])
        // No stat, or no find: the ends are said, and nothing was listed.
        #expect(ContainerEngine.devices(said: "dev-done\ndisk-done\n") == ["its devices couldn't be looked at"])
        #expect(ContainerEngine.devices(said: "21b6 1:3 /dev/null\ndev-done\n") == ["its disk wasn't looked through to the end for device files"])
        #expect(ContainerEngine.devices(said: "21b6 1:3 /dev/null\ndev-done\ndisk-done\n") == ["no devices in it but the usual"])
    }

    @Test func manyAreCounted() {
        let many = (0..<25).map { "6180 fe:\(String($0, radix: 16)) /dev/x\($0)\n" }.joined()
        let lines = ContainerEngine.devices(said: "21b6 1:3 /dev/null\n" + many + "dev-done\ndisk-done\n")
        #expect(lines.count == 1 && lines[0].hasSuffix("/dev/x19 and 5 more"))
    }

    #if os(Linux)
    /// The listing itself, run by this system's shell on its own /dev.
    @Test func theListingRuns() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("devices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = Process(), pipe = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", ContainerDevices.listing(disk: folder.path, seconds: 20)]
        shell.standardOutput = pipe
        try shell.run()
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        shell.waitUntilExit()
        let found = ContainerDevices.unexpected(in: said)
        #expect(found.sawDev && found.sawDisk, "\(said)")
        // What this machine has beyond the usual is a device a container's
        // VM has too, or the tests run on another kind: only the usual are
        // asserted never to be named.
        for name in ["null", "zero", "urandom", "tty", "kmsg"] { #expect(!found.paths.contains("/dev/\(name)")) }
    }
    #endif
}
