// Every place Visor's version is committed, each found exactly once:
// MODULE.bazel's module(version), each app's Info.plist's
// CFBundleShortVersionString, the Android app's version_name and
// version_code (MAJOR·1000000 + MINOR·1000 + N, as stamp_android.sh makes
// it), and the web client's host.appVersion.

import Foundation

struct VersionError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// MAJOR.MINOR.N, N from 1.
struct Version: Equatable {
    let major: Int, minor: Int, build: Int

    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let build = Int(parts[2]), build >= 1, minor < 1000, build < 1000 else { return nil }
        self.major = major
        self.minor = minor
        self.build = build
    }

    var text: String { "\(major).\(minor).\(build)" }
    /// The Android version_code it is.
    var code: Int { major * 1_000_000 + minor * 1000 + build }
}

struct VersionPlaces {
    /// A place: its file (from the root), and the pattern whose one group is the value there.
    struct Place {
        let file: String
        let pattern: String
        /// The value's form: the version, or the Android code.
        let isCode: Bool
    }

    static let places: [Place] = [
        Place(file: "MODULE.bazel", pattern: #"module\(\s*name = "visor",\s*version = "([^"]*)""#, isCode: false),
        Place(file: "applications/visor_ios/Info.plist", pattern: #"<key>CFBundleShortVersionString</key>\s*<string>([^<]*)</string>"#, isCode: false),
        Place(file: "applications/visor_ios/Widget/Info.plist", pattern: #"<key>CFBundleShortVersionString</key>\s*<string>([^<]*)</string>"#, isCode: false),
        Place(file: "applications/visor_mac/Info.plist", pattern: #"<key>CFBundleShortVersionString</key>\s*<string>([^<]*)</string>"#, isCode: false),
        Place(file: "applications/visor_disk_utility/Info.plist", pattern: #"<key>CFBundleShortVersionString</key>\s*<string>([^<]*)</string>"#, isCode: false),
        Place(file: "applications/visor_android/BUILD.bazel", pattern: #"(?m)^ *version_name = "([^"]*)","#, isCode: false),
        Place(file: "applications/visor_android/BUILD.bazel", pattern: #"(?m)^ *version_code = ([0-9]+),"#, isCode: true),
        Place(file: "applications/visor_web/page/main.js", pattern: #""host\.appVersion": "([^"]*)""#, isCode: false),
    ]

    let root: URL

    init(root: URL) throws {
        self.root = root
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("MODULE.bazel").path) else {
            throw VersionError("\(root.path) isn't Visor's repository (no MODULE.bazel): run it there, or through bazel run")
        }
    }

    /// The value at `place` and its range in `text`: found exactly once, or why not.
    static func found(_ place: Place, in text: String) throws -> (value: String, range: NSRange) {
        let expression = try NSRegularExpression(pattern: place.pattern)
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let match = matches.first else {
            throw VersionError("\(place.file): \(place.isCode ? "version_code" : "the version") found \(matches.count) times, not once")
        }
        let range = match.range(at: 1)
        return ((text as NSString).substring(with: range), range)
    }

    func read(_ file: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
    }

    /// The version every place says, or which say otherwise.
    func agreed() throws -> String {
        let module = try Self.found(Self.places[0], in: try read(Self.places[0].file)).value
        var differing: [String] = []
        for place in Self.places.dropFirst() {
            let value = try Self.found(place, in: try read(place.file)).value
            let expected = place.isCode ? Version(module).map { String($0.code) } ?? "" : module
            if value != expected { differing.append("\(place.file) says \(value)" + (place.isCode ? " (version_code), not \(expected)" : "")) }
        }
        guard differing.isEmpty else {
            throw VersionError("MODULE.bazel says \(module), but " + differing.joined(separator: "; ") + ": move them with `bump_version <version>`")
        }
        return module
    }

    /// Every place moved to `version`; the files changed.
    func move(to version: Version) throws -> [String] {
        var texts: [String: String] = [:]
        for place in Self.places {
            var text = try texts[place.file] ?? read(place.file)
            let (_, range) = try Self.found(place, in: text)
            text = (text as NSString).replacingCharacters(in: range, with: place.isCode ? String(version.code) : version.text)
            texts[place.file] = text
        }
        var changed: [String] = []
        for (file, text) in texts.sorted(by: { $0.key < $1.key }) where text != (try read(file)) {
            try Data(text.utf8).write(to: root.appendingPathComponent(file))
            changed.append(file)
        }
        return changed
    }
}
