import Foundation

/// Every executable and library the app carries (Contents/MacOS, Helpers and
/// Frameworks) finds each library it links by @rpath: one of its LC_RPATHs,
/// with @executable_path and @loader_path resolved, holds the file, or a
/// system rpath (/usr/lib, /System) does as dyld sees it (its shared cache
/// included, so it's asked with dlopen). Any other absolute rpath, such as a
/// toolchain's in Xcode that a local build carries, counts for nothing: the
/// Macs the app runs on have no Xcode. 0.85.1 and 0.86.1 shipped an agent-wrapper with
/// no LC_RPATH for @rpath/libswiftCompatibilitySpan.dylib, and dyld ended every
/// native session's agent at its start; nothing ran it before the release.
extension LaunchCheck {
    static func rpathProblem(_ app: VisorApp) -> String? {
        let contents = app.url.appendingPathComponent("Contents")
        var problems: [String] = []
        var checked = 0
        for folder in ["MacOS", "Helpers", "Frameworks"] {
            let dir = contents.appendingPathComponent(folder)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names.sorted() {
                let file = dir.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: file), let image = MachO(data) else { continue }
                checked += 1
                let executable = file.deletingLastPathComponent()
                for library in image.libraries where library.hasPrefix("@rpath/") {
                    let leaf = String(library.dropFirst("@rpath/".count))
                    let found = image.rpaths.contains { rpath in
                        if rpath.hasPrefix("/usr/lib/") || rpath.hasPrefix("/System/") {
                            guard let handle = dlopen(URL(fileURLWithPath: rpath).appendingPathComponent(leaf).path, RTLD_LAZY) else { return false }
                            dlclose(handle)
                            return true
                        }
                        guard rpath.hasPrefix("@executable_path") || rpath.hasPrefix("@loader_path") else { return false }
                        let base = rpath.replacingOccurrences(of: "@executable_path", with: executable.path)
                            .replacingOccurrences(of: "@loader_path", with: executable.path)
                        return FileManager.default.fileExists(atPath: URL(fileURLWithPath: base).appendingPathComponent(leaf).standardized.path)
                    }
                    if !found {
                        let said = image.rpaths.isEmpty ? "it has no LC_RPATH" : "not in \(image.rpaths.joined(separator: ", "))"
                        problems.append("Contents/\(folder)/\(name) links \(library), \(said)")
                    }
                }
            }
        }
        guard problems.isEmpty else { return problems.joined(separator: "; ") }
        say("\(checked) Mach-O files in Contents/MacOS, Helpers and Frameworks find every @rpath library")
        return nil
    }
}

/// A Mach-O file's linked libraries and LC_RPATHs (a thin arm64 or x86_64
/// image, or each slice of a universal one); nil for anything else.
struct MachO {
    var libraries: [String] = []
    var rpaths: [String] = []

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 32 else { return nil }
        let magic = Self.u32(bytes, 0, big: false)
        if magic == 0xbeba_feca {  // FAT_MAGIC, as little-endian bytes
            let count = Int(Self.u32(bytes, 4, big: true))
            guard count > 0, count < 16 else { return nil }
            for slice in 0..<count {
                let at = 8 + slice * 20
                guard at + 20 <= bytes.count else { return nil }
                let offset = Int(Self.u32(bytes, at + 8, big: true)), size = Int(Self.u32(bytes, at + 12, big: true))
                guard offset + size <= bytes.count else { return nil }
                guard readThin(Array(bytes[offset..<offset + size])) else { return nil }
            }
        } else {
            guard readThin(bytes) else { return nil }
        }
    }

    private mutating func readThin(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 32, Self.u32(bytes, 0, big: false) == 0xfeed_facf else { return false }  // MH_MAGIC_64
        let commands = Int(Self.u32(bytes, 16, big: false))
        var at = 32
        for _ in 0..<commands {
            guard at + 8 <= bytes.count else { return false }
            let command = Self.u32(bytes, at, big: false), size = Int(Self.u32(bytes, at + 4, big: false))
            guard size >= 8, at + size <= bytes.count else { return false }
            let lcLoad: UInt32 = 0xc, lcWeak: UInt32 = 0x8000_0018, lcReexport: UInt32 = 0x8000_001f, lcRpath: UInt32 = 0x8000_001c
            if [lcLoad, lcWeak, lcReexport, lcRpath].contains(command) {
                let offset = Int(Self.u32(bytes, at + 8, big: false))
                if offset < size {
                    let text = bytes[(at + offset)..<(at + size)].prefix { $0 != 0 }
                    let string = String(decoding: text, as: UTF8.self)
                    if command == lcRpath {
                        if !rpaths.contains(string) { rpaths.append(string) }
                    } else if !libraries.contains(string) {
                        libraries.append(string)
                    }
                }
            }
            at += size
        }
        return true
    }

    private static func u32(_ bytes: [UInt8], _ at: Int, big: Bool) -> UInt32 {
        let value = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        return big ? value.byteSwapped : value
    }
}
