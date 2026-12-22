// Claude Code's files for a session's move (FolderMove): its project
// (`<Claude's folder>/projects/<name>/`, the name its folder's path with
// every character but a letter or a digit made a dash) holds transcripts
// by session id, so they don't clash, and memory: a folder with an index
// (MEMORY.md). The session's transcript moves; the project's memory is
// copied into the new folder's, keeping every file, a clashing name
// prefixed by the folder it came from, an identical file dropped, and the
// indexes combined under a heading for the folder. The old project keeps
// its memory and its `.claude.json` entry: Claude Code run in that folder
// outside Visor still has them.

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

    func planClaude(_ plan: inout Plan) {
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
        plan.memoryFiles = ((try? manager.contentsOfDirectory(atPath: claudeMemory(source).path)) ?? []).filter { $0 != "MEMORY.md" }.sorted()
        plan.memoryRenames = memoryRenames(source, folder: from, into: claudeMemory(destination))
        plan.claudeConfigEntry = claudeConfigEntry(from) != nil
    }

    /// The plan carried out on Claude Code's files. Until the transcript
    /// has moved, a failure throws with nothing changed; once it has, the
    /// move is made, and what then goes wrong (its folder, the memory, the
    /// `.claude.json` entry, the empty old project) is a warning.
    func applyClaude(_ plan: Plan, into outcome: inout Outcome) throws {
        guard let source = plan.claudeFrom, let destination = plan.claudeTo, source != destination else { return }
        let manager = FileManager.default
        let from = claudeProjects.appendingPathComponent(source, isDirectory: true)
        let to = claudeProjects.appendingPathComponent(destination, isDirectory: true)
        // The transcript first, every name the conversation goes to seen to
        // be free before anything moves.
        for name in plan.claudeFiles where manager.fileExists(atPath: to.appendingPathComponent(name).path) {
            throw FolderMoveError.taken(to.appendingPathComponent(name).path)
        }
        try manager.createDirectory(at: to, withIntermediateDirectories: true)
        if let transcript = plan.claudeFiles.first {
            try manager.moveItem(at: from.appendingPathComponent(transcript), to: to.appendingPathComponent(transcript))
            outcome.done.append("Claude: \(transcript) moved from \(source) to \(destination)")
        }
        // From here the move is made: the session is in the new folder.
        for name in plan.claudeFiles.dropFirst() {
            do {
                try manager.moveItem(at: from.appendingPathComponent(name), to: to.appendingPathComponent(name))
                outcome.done.append("Claude: \(name)/ moved from \(source) to \(destination)")
            } catch {
                outcome.warnings.append("The conversation's folder \(name) stayed in \(from.path): \(Self.words(error))")
            }
        }
        if manager.fileExists(atPath: claudeMemory(source).path) {
            let problems = mergeMemory(source, folder: plan.from, into: claudeMemory(destination))
            outcome.warnings += problems
            outcome.done.append("Claude: memory copied (\(plan.memoryFiles.count) files"
                + (plan.memoryRenames.isEmpty ? "" : ", \(plan.memoryRenames.count) renamed") + (problems.isEmpty ? ")" : ", with problems)"))
        }
        do {
            if let written = try carryClaudeConfig(from: plan.from, to: Self.claudeFolder(plan.session.cwd)) { outcome.done.append(written) }
        } catch {
            outcome.warnings.append("\(claudeConfig.path)'s entry for \(plan.from) wasn't copied: \(Self.words(error))")
        }
        // The old project, left with nothing, goes too.
        if (try? manager.contentsOfDirectory(atPath: from.path))?.isEmpty == true {
            do { try manager.removeItem(at: from) } catch {
                outcome.warnings.append("The empty \(from.path) wasn't removed: \(Self.words(error))")
            }
        }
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
            // under it, is its own (each session's move copies the memory,
            // and the next one from that folder brings it again).
            while let other = taken[candidate], other != contents {
                candidate = "\(prefix)-\(number)-\(name)"
                number += 1
            }
            taken[candidate] = contents
            renames["\(key)/memory/\(name)"] = candidate
        }
        return renames
    }

    /// Project `key`'s memory copied into `target`, kept where it was too:
    /// each file renamed where its name is taken, left out where the same
    /// file is there; the indexes combined, the copied one under the folder
    /// it came from, its links to renamed files following them, and an
    /// index the target has already not added again. What couldn't be
    /// copied, a line each; the rest is copied all the same.
    func mergeMemory(_ key: String, folder: String, into target: URL) -> [String] {
        let manager = FileManager.default
        let source = claudeMemory(key)
        do { try manager.createDirectory(at: target, withIntermediateDirectories: true) } catch {
            return ["The memory wasn't copied to \(target.path): \(Self.words(error))"]
        }
        var problems: [String] = []
        let renames = memoryRenames(key, folder: folder, into: target)
        var renamed: [String: String] = [:]
        for name in ((try? manager.contentsOfDirectory(atPath: source.path)) ?? []).sorted() where name != "MEMORY.md" {
            let newName = renames["\(key)/memory/\(name)"] ?? name
            let destination = target.appendingPathComponent(newName)
            if newName != name { renamed[name] = newName }
            // The same file already there.
            guard !manager.fileExists(atPath: destination.path) else { continue }
            do { try manager.copyItem(at: source.appendingPathComponent(name), to: destination) } catch {
                problems.append("The memory file \(name) wasn't copied to \(target.path): \(Self.words(error))")
            }
        }
        let targetIndex = target.appendingPathComponent("MEMORY.md")
        if var text = try? String(contentsOf: source.appendingPathComponent("MEMORY.md"), encoding: .utf8) {
            for (old, new) in renamed { text = text.replacingOccurrences(of: "(\(old))", with: "(\(new))") }
            var combined = (try? String(contentsOf: targetIndex, encoding: .utf8)) ?? ""
            if combined.isEmpty {
                combined = text
            } else if !combined.contains(text) {
                if !combined.hasSuffix("\n") { combined += "\n" }
                combined += "\n## From \(folder)\n\n" + text
            }
            do { try combined.write(to: targetIndex, atomically: true, encoding: .utf8) } catch {
                problems.append("The memory's index wasn't written to \(targetIndex.path): \(Self.words(error))")
            }
        }
        return problems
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

    /// One folder's entry copied to `destination` where it has none, and
    /// kept where it was: the file read just before it's written, as other
    /// Claude Code processes write it too. What was written (the keys), or
    /// nil where nothing was; throws where the file is there but can't be
    /// read as Claude Code's, or written.
    func carryClaudeConfig(from folder: String, to destination: String) throws -> String? {
        guard let data = FileManager.default.contents(atPath: claudeConfig.path) else { return nil }
        guard var config = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw FolderMoveError.unreadable(claudeConfig.path)
        }
        guard var projects = config["projects"] as? [String: Any],
              let key = [folder, Self.claudeFolder(folder)].first(where: { projects[$0] != nil }), let entry = projects[key],
              projects[destination] == nil else { return nil }
        projects[destination] = entry
        config["projects"] = projects
        // Its mode kept (Claude Code makes it its owner's alone): an atomic
        // write would put it back at the default 0644, readable by anyone.
        let mode = PrivateFile.mode(of: claudeConfig) ?? 0o600
        try PrivateFile.save(JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes]), to: claudeConfig, mode: mode)
        return ".claude.json: projects[\"\(key)\"] copied to projects[\"\(destination)\"]"
    }

    /// An error in words for a person.
    static func words(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
