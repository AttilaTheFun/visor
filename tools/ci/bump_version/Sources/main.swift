// //tools/ci/bump_version: Visor's committed version, read, checked and
// moved (BUILD.bazel). Run from the repository's root, or through `bazel
// run`, which says where it is (BUILD_WORKSPACE_DIRECTORY).

import Foundation

let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BUILD_WORKSPACE_DIRECTORY"]
               ?? FileManager.default.currentDirectoryPath, isDirectory: true)
let arguments = Array(CommandLine.arguments.dropFirst())
do {
    let places = try VersionPlaces(root: root)
    switch arguments {
    case ["--print"]:
        print(try places.agreed())
    case ["--check"]:
        let version = try places.agreed()
        guard Version(version) != nil else {
            throw VersionError("the committed version, \(version), isn't MAJOR.MINOR.N with N from 1: move it with `bump_version <version>`")
        }
        // Published already (a release's tag: drafts have none): the line
        // moves on, so the first change after a publish says so at once.
        switch Published.tag("v" + version, in: root) {
        case .some(true):
            let parts = version.split(separator: ".")
            let next = parts.count == 3 ? "\(parts[0]).\((Int(parts[1]) ?? 0) + 1).1" : "the next line's .1"
            throw VersionError("v\(version) is published already: move the line on: bump_version \(next)")
        case .some(false):
            print("bump_version: every place says \(version), not yet published")
        case .none:
            print("bump_version: every place says \(version) (whether v\(version) is published couldn't be asked of origin)")
        }
    case let given where given.count == 1 && !given[0].hasPrefix("-"):
        guard let version = Version(given[0]) else { throw VersionError("\(given[0]) isn't MAJOR.MINOR.N with N from 1") }
        let changed = try places.move(to: version)
        print("bump_version: \(version.text) in \(changed.joined(separator: ", "))")
    default:
        throw VersionError("usage: bump_version <MAJOR.MINOR.N> | --check | --print")
    }
} catch {
    FileHandle.standardError.write(Data("bump_version: \(error)\n".utf8))
    exit(1)
}
