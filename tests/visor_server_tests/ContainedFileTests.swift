// A file copied out of a folder its agent may change at any moment, and
// into one: never through a link, never past what was checked.

import Foundation
import Testing
@testable import VisorServer

@Suite final class ContainedFileTests {
    private let root: URL
    private let own: URL
    private let outside: URL
    private var place: ContainedFile.Place { ContainedFile.Place(root: root.appendingPathComponent("share").path, names: ["Claude", "one"]) }
    private let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private let files = FileManager.default

    init() throws {
        root = files.temporaryDirectory.appendingPathComponent("visor-contained-" + UUID().uuidString)
        own = root.appendingPathComponent("share/Claude/one", isDirectory: true)
        outside = root.appendingPathComponent("outside", isDirectory: true)
        for folder in [own, outside] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("private".utf8).write(to: outside.appendingPathComponent("secret"))
    }

    deinit { try? files.removeItem(at: root) }

    private func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: own.appendingPathComponent(name)) }
    private func link(_ path: String, to target: URL) throws { try files.createSymbolicLink(at: own.appendingPathComponent(path), withDestinationURL: target) }
    private var copy: URL { root.appendingPathComponent("copy") }

    private func send(_ names: [String], most: Int = 100, free: Int? = 1000, during: () -> Void = {}) -> Result<ContainedFile.Copied, ContainedFile.Refusal> {
        try? files.removeItem(at: copy)
        do {
            return .success(try ContainedFile.copy(names, in: place, to: copy, most: most, leaving: 10, free: free, during: during))
        } catch {
            #expect(!files.fileExists(atPath: copy.path), "nothing left of one refused")
            return .failure(error as? ContainedFile.Refusal ?? ContainedFile.Refusal("\(error)"))
        }
    }

    private func save(_ name: String = "id-a", _ expected: ContainedFile.Copied? = nil, during: () -> Void = {}) -> ContainedFile.Refusal? {
        do {
            try ContainedFile.save(copy, as: name, in: place, expected: expected ?? ContainedFile.Copied(size: 3, sha256: abc), leaving: 10,
                                   free: 1000, during: during)
            return nil
        } catch {
            return error as? ContainedFile.Refusal ?? ContainedFile.Refusal("\(error)")
        }
    }

    @Test func aPlainFileIsCopied() throws {
        try write("abc", "a")
        #expect(send(["a"]) == .success(ContainedFile.Copied(size: 3, sha256: abc)))
        #expect(try Data(contentsOf: copy) == Data("abc".utf8))
        try write("", "empty")
        #expect((try? send(["empty"]).get().size) == 0)
    }

    @Test func noLinkIsFollowed() throws {
        try link("file", to: outside.appendingPathComponent("secret"))
        try link("folder", to: outside)
        #expect(send(["file"]) == .failure(ContainedFile.Refusal(ContainedFile.notPlain)))
        #expect((try? send(["folder", "secret"]).get()) == nil)
        // The session's own folder a link.
        let elsewhere = ContainedFile.Place(root: place.root, names: ["Claude", "two"])
        try files.createSymbolicLink(at: own.deletingLastPathComponent().appendingPathComponent("two"), withDestinationURL: outside)
        #expect(throws: ContainedFile.Refusal.self) {
            try ContainedFile.copy(["secret"], in: elsewhere, to: self.copy, most: 100, leaving: 0, free: 1000)
        }
        // A file with a second name.
        try files.linkItem(at: outside.appendingPathComponent("secret"), to: own.appendingPathComponent("hard"))
        guard case .failure(let hard) = send(["hard"]) else { Issue.record("a hard link was sent"); return }
        #expect(hard.why.contains("hard link"))
    }

    @Test func onlyAPlainFileGoes() throws {
        try files.createDirectory(at: own.appendingPathComponent("folder"), withIntermediateDirectories: true)
        #expect(mkfifo(own.appendingPathComponent("pipe").path, 0o600) == 0)
        #expect(send(["folder"]) == .failure(ContainedFile.Refusal(ContainedFile.notPlain)))
        #expect(send(["pipe"]) == .failure(ContainedFile.Refusal(ContainedFile.notPlain)))
        for names in [["..", "one", "a"], [".."], ["."], [""], [], ["a/b"]] { #expect((try? send(names).get()) == nil, "\(names)") }
    }

    @Test func sizeAndRoomAreHeld() throws {
        try write(String(repeating: "x", count: 100), "most")
        try write(String(repeating: "x", count: 101), "more")
        #expect((try? send(["most"], free: 110).get().size) == 100)
        #expect((try? send(["more"]).get()) == nil)
        #expect(send(["most"], free: 109) == .failure(ContainedFile.Refusal(ContainedFile.noRoom)))
        #expect(send(["most"], free: nil) == .failure(ContainedFile.Refusal(ContainedFile.noRoom)))
    }

    /// One that grows, or is swapped for a link, while it is copied.
    @Test func aFileChangedMeanwhile() throws {
        try write("abc", "a")
        let file = own.appendingPathComponent("a")
        let grown = send(["a"]) {
            let handle = try? FileHandle(forWritingTo: file)
            _ = try? handle?.seekToEnd()
            try? handle?.write(contentsOf: Data("more".utf8))
            try? handle?.close()
        }
        #expect(grown == .failure(ContainedFile.Refusal(ContainedFile.changed)))
        try write("abc", "b")
        let other = own.appendingPathComponent("b"), secret = outside.appendingPathComponent("secret")
        let swapped = send(["b"]) {
            try? FileManager.default.removeItem(at: other)
            try? FileManager.default.createSymbolicLink(at: other, withDestinationURL: secret)
        }
        // The one that was opened, or none: never what the link leads to.
        if case .success(let copied) = swapped { #expect(copied.sha256 == abc) }
    }

    @Test func savedAsANewFile() throws {
        try Data("abc".utf8).write(to: copy)
        #expect(save() == nil)
        let saved = own.appendingPathComponent("received/id-a")
        #expect(try Data(contentsOf: saved) == Data("abc".utf8))
        #expect(save()?.why.contains("is there already") == true)
        // What isn't what was sent leaves nothing.
        #expect(save("id-b", ContainedFile.Copied(size: 3, sha256: "0"))?.why == "Visor's copy isn't what was sent")
        #expect(save("id-c", ContainedFile.Copied(size: 2, sha256: abc)) != nil)
        #expect(try files.contentsOfDirectory(atPath: own.appendingPathComponent("received").path) == ["id-a"])
        for name in ["..", "a/b", ""] { #expect(save(name) != nil) }
    }

    /// `received` a link or a file its agent made, before or meanwhile.
    @Test func receivedMustBeAFolder() throws {
        try Data("abc".utf8).write(to: copy)
        let received = own.appendingPathComponent("received")
        try link("received", to: outside)
        #expect(save()?.why.contains("isn't a folder of its own") == true)
        try files.removeItem(at: received)
        try write("x", "received")
        #expect(save()?.why.contains("isn't a folder of its own") == true)
        try files.removeItem(at: received)
        let aside = own.appendingPathComponent("aside"), away = outside
        for replace in [{ try? FileManager.default.createSymbolicLink(at: received, withDestinationURL: away) },
                        { try? FileManager.default.createDirectory(at: received, withIntermediateDirectories: false) }, {}] {
            #expect(save(during: {
                try? FileManager.default.moveItem(at: received, to: aside)
                replace()
            }) != nil)
            #expect(try files.contentsOfDirectory(atPath: aside.path).isEmpty, "nothing left where it went")
            try files.removeItem(at: aside)
            try? files.removeItem(at: received)
        }
        // A link in the file's own place isn't written through.
        try files.createDirectory(at: received, withIntermediateDirectories: false)
        try link("received/id-a", to: outside.appendingPathComponent("new"))
        #expect(save() != nil)
        #expect(try files.contentsOfDirectory(atPath: outside.path) == ["secret"])
    }

    @Test func pathsAndNames() {
        let folder = "/Volumes/Sessions/Claude/one"
        #expect(ContainedFile.names(of: "a/./b", in: folder) == ["a", "b"])
        #expect(ContainedFile.names(of: folder + "/a", in: folder + "/") == ["a"])
        for path in [folder, folder + "x/a", "/etc/hosts", "../two/a", folder + "/../two/a", "", ".", "a\0b"] {
            #expect(ContainedFile.names(of: path, in: folder) == nil, "\(path)")
        }
        #expect(ContainedFile.cleaned("a b\n[Visor: é].tar.gz") == "a_b__Visor:___.tar.gz".replacingOccurrences(of: ":", with: "_"))
        let long = ContainedFile.cleaned(String(repeating: "x", count: 300) + ".zip")
        #expect(long.count == 100 && long.hasSuffix(".zip"))
    }
}
