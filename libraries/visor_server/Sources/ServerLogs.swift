// Visor's own logs, for `visor_logs` (VisorServer+LogsTool): which there are,
// each by a name (never a path an agent gives), and the secrets the server's
// own store doesn't have, to take out of them. Given by a binary that keeps
// logs in files: Visor.app. Read on this computer alone: no log's file or
// folder is shared with a container.

import Foundation

/// Where Visor's logs are.
public struct ServerLogs: Sendable {
    /// A log by its name, and its files, the oldest first (one moved aside,
    /// then the one written now).
    public struct Log: Equatable, Sendable {
        public var name: String
        public var files: [URL]

        public init(name: String, files: [URL]) {
            self.name = name
            self.files = files
        }
    }

    /// The logs there may be now; a file that isn't there, or isn't a plain
    /// file, is passed over.
    public var logs: @Sendable () -> [Log]
    /// The names of what the server's store keeps now, where it can tell:
    /// beside those the code names (LogSecrets), one of an older build, say.
    public var keptNames: @Sendable () -> [String]
    /// Secrets kept apart from the server's store, by name.
    public var otherSecrets: @Sendable () -> [String: SecretLookup]

    public init(logs: @escaping @Sendable () -> [Log], keptNames: @escaping @Sendable () -> [String] = { [] },
                otherSecrets: @escaping @Sendable () -> [String: SecretLookup] = { [:] }) {
        self.logs = logs
        self.keptNames = keptNames
        self.otherSecrets = otherSecrets
    }

    /// The logs that are there, each with the files that are.
    var present: [Log] {
        logs().compactMap { log in
            let files = log.files.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
            return files.isEmpty ? nil : Log(name: log.name, files: files)
        }
    }
}
