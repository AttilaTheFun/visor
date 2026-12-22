// Claude Code's files for a session's move (FolderMove): its project
// (`<Claude's folder>/projects/<name>/`, the name its folder's path with
// every character but a letter or a digit made a dash) holds transcripts
// by session id, so they don't clash, and memory: a folder with an index
// (MEMORY.md). A memory merged into another project keeps every file, a
// clashing name prefixed by the folder it came from, an identical file
// dropped, and the indexes combined under a heading for the folder.

import ClaudeTranscript
import Foundation
import VisorProtocol
import VisorSystem

extension FolderMove {
    var claudeProjects: URL { claude.appendingPathComponent("projects", isDirectory: true) }

    /// Claude Code's name for a folder's project, the folder as named:
    /// "/Users/someone/Developer" → "-Users-someone-Developer".
    public static func claudeKey(_ folder: String) -> String {
        ClaudeSessionFiles.projectDirectoryName(for: folder, followingLinks: false)
    }

    /// The folder as Claude Code sees it, started there: "~" expanded and
    /// every link followed, as realpath(3) gives it.
    public static func claudeFolder(_ folder: String) -> String {
        ClaudeSessionFiles.realPath(normalized(HostFolders.resolve(folder)))
    }

    /// The name of the project Claude Code keeps a session started in
    /// `folder` under (`claudeKey` of `claudeFolder`).
    public static func claudeProjectKey(_ folder: String) -> String { claudeKey(claudeFolder(folder)) }

    /// The project a Claude Code session's transcript is in: the old
    /// folder's, by its name or as Claude Code sees it, or wherever else it
    /// is (a folder renamed since it started).
    func claudeProject(of id: String, folder: String) -> String? {
        let manager = FileManager.default
        let named = [Self.claudeKey(folder), Self.claudeProjectKey(folder)]
        let others = ((try? manager.contentsOfDirectory(atPath: claudeProjects.path)) ?? []).sorted()
        return (named + others).first { key in
            manager.fileExists(atPath: claudeProjects.appendingPathComponent(key, isDirectory: true).appendingPathComponent(id + ".jsonl").path)
        }
    }

    func claudeMemory(_ key: String) -> URL {
        claudeProjects.appendingPathComponent(key, isDirectory: true).appendingPathComponent("memory", isDirectory: true)
    }

    func planClaude(_ plan: inout Plan, others: [SessionInfo]) {
        let manager = FileManager.default
        let from = plan.from
        let found = plan.resumeID.flatMap { claudeProject(of: $0, folder: from) }
        let source = found ?? Self.claudeProjectKey(from)
        let destination = Self.claudeProjectKey(plan.session.cwd)
        plan.claudeFrom = source
        plan.claudeTo = destination
        guard source != destination else { return }
        let project = claudeProjects.appendingPathComponent(source, isDirectory: true)
        if found != nil, let id = plan.resumeID {
            plan.claudeFiles = [id + ".jsonl"] + (manager.fileExists(atPath: project.appendingPathComponent(id).path) ? [id] : [])
        }
        plan.sharedWith = others.filter { other in
            let folder = HostFolders.resolve(other.cwd)
            return Self.claudeKey(Self.normalized(folder)) == source || Self.claudeProjectKey(folder) == source
        }.map(\.id)
        plan.memoryFiles = ((try? manager.contentsOfDirectory(atPath: claudeMemory(source).path)) ?? []).filter { $0 != "MEMORY.md" }.sorted()
        plan.memoryRenames = memoryRenames(source, folder: from, into: claudeMemory(destination))
        plan.claudeConfigEntry = claudeConfigEntry(from) != nil
    }

    func applyClaude(_ plan: Plan) throws -> [String] {
        guard let source = plan.claudeFrom, let destination = plan.claudeTo, source != destination else { return [] }
        let manager = FileManager.default
        let from = claudeProjects.appendingPathComponent(source, isDirectory: true)
        let to = claudeProjects.appendingPathComponent(destination, isDirectory: true)
        var done: [String] = []
        // The conversation first, every name it goes to seen to be free
        // before anything moves: until it's there, nothing is deleted.
        for name in plan.claudeFiles where manager.fileExists(atPath: to.appendingPathComponent(name).path) {
            throw FolderMoveError.taken(to.appendingPathComponent(name).path)
        }
        try manager.createDirectory(at: to, withIntermediateDirectories: true)
        for name in plan.claudeFiles { try manager.moveItem(at: from.appendingPathComponent(name), to: to.appendingPathComponent(name)) }
        if !plan.claudeFiles.isEmpty { done.append("Claude: \(plan.claudeFiles.joined(separator: ", ")) moved from \(source) to \(destination)") }
        let how = plan.shared ? "copied" : "moved"
        if manager.fileExists(atPath: claudeMemory(source).path) {
            try mergeMemory(source, folder: plan.from, into: claudeMemory(destination), copying: plan.shared)
            done.append("Claude: memory \(how) (\(plan.memoryFiles.count) files" + (plan.memoryRenames.isEmpty ? ")" : ", \(plan.memoryRenames.count) renamed)"))
        }
        if try carryClaudeConfig(from: plan.from, to: Self.claudeFolder(plan.session.cwd), copying: plan.shared) {
            done.append(".claude.json: \(plan.from)'s entry \(how)")
        }
        // The old project, left with nothing, goes too.
        if !plan.shared, (try? manager.contentsOfDirectory(atPath: from.path))?.isEmpty == true { try manager.removeItem(at: from) }
        return done
    }

    // MARK: Memory

    /// The files of project `key`'s memory whose names are taken in
    /// `destination` (with other contents): `<key>/memory/<name>`, and the
    /// name each is given there.
    func memoryRenames(_ key: String, folder: String, into destination: URL) -> [String: String] {
        let manager = FileManager.default
        var taken: [String: Data] = [:]
        for name in (try? manager.contentsOfDirectory(atPath: destination.path)) ?? [] where name != "MEMORY.md" {
            taken[name] = manager.contents(atPath: destination.appendingPathComponent(name).path) ?? Data()
        }
        let memory = claudeMemory(key)
        var renames: [String: String] = [:]
        for name in ((try? manager.contentsOfDirectory(atPath: memory.path)) ?? []).sorted() where name != "MEMORY.md" {
            let contents = manager.contents(atPath: memory.appendingPathComponent(name).path) ?? Data()
            guard let existing = taken[name] else {
                taken[name] = contents
                continue
            }
            if existing == contents { continue }
            let prefix = Self.origin(of: folder)
            var candidate = "\(prefix)-\(name)"
            var number = 2
            // A name it was given by a move before, with the same file
            // under it, is its own (a session's move copies memory, and
            // the next one from that folder brings it again).
            while let other = taken[candidate], other != contents {
                candidate = "\(prefix)-\(number)-\(name)"
                number += 1
            }
            taken[candidate] = contents
            renames["\(key)/memory/\(name)"] = candidate
        }
        return renames
    }

    /// Project `key`'s memory in `target`: each file moved (renamed where
    /// its name is taken; dropped where the same file is there), and the
    /// indexes combined, the moved one under the folder it came from, its
    /// links to renamed files following them; an index the target has
    /// already isn't added again. `copying`: each kept where it was too,
    /// for the sessions still there.
    func mergeMemory(_ key: String, folder: String, into target: URL, copying: Bool) throws {
        let manager = FileManager.default
        let source = claudeMemory(key)
        guard manager.fileExists(atPath: source.path) else { return }
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        let renames = memoryRenames(key, folder: folder, into: target)
        let targetIndex = target.appendingPathComponent("MEMORY.md")
        let sourceIndex = source.appendingPathComponent("MEMORY.md")
        var renamed: [String: String] = [:]
        for name in try manager.contentsOfDirectory(atPath: source.path) where name != "MEMORY.md" {
            let file = source.appendingPathComponent(name)
            let newName = renames["\(key)/memory/\(name)"] ?? name
            let destination = target.appendingPathComponent(newName)
            if manager.fileExists(atPath: destination.path) {
                // The same file already there.
                if !copying { try manager.removeItem(at: file) }
            } else if copying {
                try manager.copyItem(at: file, to: destination)
            } else {
                try manager.moveItem(at: file, to: destination)
            }
            if newName != name { renamed[name] = newName }
        }
        if var text = try? String(contentsOf: sourceIndex, encoding: .utf8) {
            for (old, new) in renamed { text = text.replacingOccurrences(of: "(\(old))", with: "(\(new))") }
            var combined = (try? String(contentsOf: targetIndex, encoding: .utf8)) ?? ""
            if combined.isEmpty {
                combined = text
            } else if !combined.contains(text) {
                if !combined.hasSuffix("\n") { combined += "\n" }
                combined += "\n## From \(folder)\n\n" + text
            }
            try combined.write(to: targetIndex, atomically: true, encoding: .utf8)
            if !copying { try manager.removeItem(at: sourceIndex) }
        }
        if !copying, (try? manager.contentsOfDirectory(atPath: source.path))?.isEmpty == true { try manager.removeItem(at: source) }
    }

    /// A short name for where a memory came from: its folder's last part,
    /// lowercased ("visor", "developer").
    static func origin(of folder: String) -> String {
        let last = (normalized(folder) as NSString).lastPathComponent
        let cleaned = last.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return cleaned.isEmpty ? "moved" : String(cleaned)
    }

    // MARK: .claude.json

    /// `.claude.json`'s entry for `folder`, as Claude Code keys it (the
    /// folder as named, or as it sees it), and the key it's under.
    func claudeConfigEntry(_ folder: String) -> String? {
        guard let data = FileManager.default.contents(atPath: claudeConfig.path),
              let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let projects = config["projects"] as? [String: Any] else { return nil }
        return [folder, Self.claudeFolder(folder)].first { projects[$0] != nil }
    }

    /// One folder's entry given to `destination` where it has none, and
    /// kept where it was too when `copying` (other sessions are still in
    /// the folder); else taken from there. Whether there was one.
    func carryClaudeConfig(from folder: String, to destination: String, copying: Bool) throws -> Bool {
        guard let key = claudeConfigEntry(folder), let data = FileManager.default.contents(atPath: claudeConfig.path),
              var config = (try JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var projects = config["projects"] as? [String: Any], let entry = projects[key] else { return false }
        if !copying { projects.removeValue(forKey: key) }
        if projects[destination] == nil { projects[destination] = entry }
        config["projects"] = projects
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes]).write(to: claudeConfig, options: .atomic)
        return true
    }
}
