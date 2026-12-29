// A process to run in the container: its arguments, its environment over
// the image's, its working folder, the file its standard output and error
// go to (appended), and what it reads on its standard input, if anything.

import Foundation

public struct ContainerProcessSpec: Equatable, Sendable {
    /// Unique among the container's processes.
    public var id: String
    public var arguments: [String]
    /// Set over the image's own environment.
    public var environment: [String: String]
    /// Folders searched before the rest of its PATH.
    public var pathFirst: [String] = []
    /// Nil: the image's.
    public var workingDirectory: String?
    public var log: URL
    /// Its standard input: these bytes, then the end; nil, none.
    public var input: Data?

    public init(id: String, arguments: [String], environment: [String: String] = [:], workingDirectory: String? = nil, log: URL,
                input: Data? = nil) {
        self.id = id
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.log = log
        self.input = input
    }

    /// Its environment over `list`, the image's `NAME=VALUE`s, with
    /// `pathFirst` ahead of the PATH it ends up with.
    public func environment(over list: [String]) -> [String] {
        var extra = environment
        if !pathFirst.isEmpty {
            let path = extra["PATH"] ?? list.last { $0.hasPrefix("PATH=") }.map { String($0.dropFirst("PATH=".count)) }
            extra["PATH"] = (pathFirst + [path ?? "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"]).joined(separator: ":")
        }
        guard !extra.isEmpty else { return list }
        let kept = list.filter { entry in !extra.keys.contains(String(entry.split(separator: "=", maxSplits: 1).first ?? "")) }
        return kept + extra.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    }
}
