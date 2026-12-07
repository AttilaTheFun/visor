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
        print("bump_version: every place says \(version)")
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
