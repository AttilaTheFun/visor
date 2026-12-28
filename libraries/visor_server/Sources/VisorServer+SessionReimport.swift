// An older build's sessions.json imported again (VisorServer+SessionImport)
// three ways: a session the store and the file both have takes from the
// file only what the older build changed. The base is the file the store
// last imported, kept beside sessions.json (the store's note `importedAs`):
// an older build writes back what it read for every session it didn't
// touch, and that, taken as it is, would undo what this build did since
// (a rename, a turn's rows, a queued message). For each of the session's
// keys, and each of its info's: the file's where it isn't the base's (the
// older build's change, taken: it ran last), else the store's. The queue is
// one key of three (info's `queued`, `queuedImages`, `queuedOrigins`, lined
// up by place): all three the file's, or all three the store's, never mixed.
// With no base to go by (its file gone, or a session it hasn't), the
// store's whole, and said in the log.
//
// Where both builds changed a key, and not alike (upgraded, used, put back
// to 0.73, used there, upgraded again): the transcript's rows (`entries`)
// and the mailbox's messages are joined, by id, the store's first and then
// what only the file has, each in its order (a row or a message both have
// is the file's where the older build changed it); any other key is the
// file's, and the session and the key are logged and said in lastError,
// with the copy of the store taken before the import, which has the
// store's. What every load sets by itself (`loadStamped`) is no conflict.
//
// A session the base has and the store hasn't was ended here since: the
// older build wrote back what it read, so it is left out, ended, unless the
// older build changed something of it beyond what a load sets by itself
// (it was used there), when it comes back.

import Foundation

extension VisorServer {
    /// The rows an import is to merge in, those the store has made three
    /// ways; one kept as the store has it is left out (the merge leaves a
    /// row it isn't given as it is), and so is one ended here since that
    /// the older build only read. `aside` is the copy of the store made
    /// before the import, named where a conflict is said.
    func reconciled(_ rows: [SessionStore.Row], file: Data?, base baseFile: (name: String?, data: Data?), store: SessionStore,
                    aside: String? = nil) throws -> [SessionStore.Row] {
        var here: [String: SessionStore.Row] = [:]
        for row in try store.rows() where here[row.id] == nil { here[row.id] = row }
        let theirs = file.map(Self.sessionObjects) ?? [:]
        let baseName = baseFile.name
        let base = baseFile.data.map(Self.sessionObjects)
        if base == nil {
            Self.log("sessions.json is imported again without the file imported before (\(baseName ?? "none noted")): the sessions both have keep the store's")
        }
        var out: [SessionStore.Row] = []
        var kept: [String] = []
        var ended: [String] = []
        var conflicts: [(session: String, key: String)] = []
        for row in rows {
            guard let mine = here[row.id] else {
                // Ended here since the import, and only read by the older
                // build: still ended.
                if let was = base?[row.id], let now = theirs[row.id], Self.alike(Self.essence(now), Self.essence(was)) {
                    ended.append(row.id)
                    continue
                }
                out.append(row)
                continue
            }
            guard let was = base?[row.id], let now = theirs[row.id],
                  let ours = (try? JSONSerialization.jsonObject(with: Data(mine.stored.utf8))) as? [String: Any] else {
                kept.append(row.id)
                continue
            }
            var clashes: [String] = []
            var merged = Self.merged(ours: ours, theirs: now, base: was, within: ["info"], skipping: Self.queueKeys, conflicts: &clashes)
            let (myQueue, theirQueue, baseQueue) = (Self.queue(of: ours), Self.queue(of: now), Self.queue(of: was))
            if !Self.alike(theirQueue, baseQueue) {
                if !Self.alike(myQueue, baseQueue), !Self.alike(myQueue, theirQueue) { clashes.append("queued") }
                Self.takeQueue(of: now, into: &merged)
            }
            guard let data = try? JSONSerialization.data(withJSONObject: merged),
                  var session = try? JSONDecoder().decode(StoredSession.self, from: data) else {
                kept.append(row.id)
                continue
            }
            // What's unread, as the mailbox joined has it.
            session.info.unreadMail = session.mailbox?.unread ?? 0
            conflicts += clashes.map { (row.id, $0) }
            out.append(try SessionStore.Row(session, position: row.position))
        }
        if !kept.isEmpty, base != nil {
            Self.log("sessions.json imported again: \(kept.count) session\(kept.count == 1 ? "" : "s") the file imported before hadn't keep the store's (\(kept.joined(separator: ", ")))")
        }
        if !ended.isEmpty {
            Self.log("sessions.json imported again: \(ended.count) session\(ended.count == 1 ? "" : "s") ended here since, which the older build left as it read \(ended.count == 1 ? "it" : "them"), stay ended (\(ended.joined(separator: ", ")))")
        }
        if !conflicts.isEmpty {
            let copy = aside.map { "the database before the import is \($0)" } ?? "the database wasn't copied before the import"
            for conflict in conflicts {
                Self.log("sessions.json imported again: the session \(conflict.session) changed its \(conflict.key) on both builds; the older build's is taken (\(copy))")
            }
            let listed = conflicts.map { "\($0.session)'s \($0.key)" }.joined(separator: ", ")
            lastError = "Sessions changed on this build and on an older one since the upgrade: the older build's \(listed) taken. The rows and the mail were joined; \(copy), beside sessions.json."
        }
        return out
    }

    /// What every load sets by itself, whatever the session holds, so that
    /// a file an older build only read and wrote back differs in these
    /// from the one it read (loadSessions, SessionRecord's init, and what
    /// the server sets on a session as it starts): info's `busy`, `ended`,
    /// `agentState`, `background`, `subagents` (their running), `turn`,
    /// `delivered`, `container`, `skipPermissions` (withPermissions),
    /// `system`, `inContainer`, `placement`, `resumeCommand`
    /// (refreshResume), `preview` and `updated` (primePreview),
    /// `unreadMail` and `mailChanged` (the mailbox's set), `mcp`
    /// (VisorServer+MCPProxy) and `pinned` (the store's, never the file's);
    /// and the session's `agentPID` and `host` (its agent's, this life's),
    /// `interrupted` (set as the app goes), `shape` (the current one),
    /// `moreBefore` and `follows` (where the rows kept begin) and `fork`
    /// (carried out once loaded).
    nonisolated static let loadStamped: Set<String> = [
        "busy", "ended", "agentState", "background", "subagents", "turn", "delivered", "container", "skipPermissions",
        "system", "inContainer", "placement", "adminContainer", "adminPlacement", "resumeCommand", "preview", "updated", "unreadMail", "mailChanged", "mcp",
        "pinned", "agentPID", "host", "interrupted", "shape", "fork",
        "moreBefore", "follows",
    ]

    /// The keys whose values two builds' changes are joined in, by the ids
    /// of their items, rather than one taken.
    nonisolated static let joinedKeys: Set<String> = ["entries", "mailbox"]

    /// A session as it stands but for what a load sets by itself: the keys
    /// of `loadStamped` (its info's too) gone, and a row's image sizes
    /// (read once by a load, for rows from before they were kept).
    nonisolated static func essence(_ session: [String: Any]) -> [String: Any] {
        var out = session.filter { !loadStamped.contains($0.key) }
        if let info = session["info"] as? [String: Any] { out["info"] = info.filter { !loadStamped.contains($0.key) } }
        if let entries = session["entries"] as? [[String: Any]] {
            out["entries"] = entries.map { $0.filter { $0.key != "imageSizes" } }
        }
        return out
    }

    /// Whether two JSON values are alike: the same, once what's empty (a
    /// null, false, 0, "", [] or {}, which one build writes and another
    /// leaves out) is left out of both.
    nonisolated static func alike(_ a: Any?, _ b: Any?) -> Bool {
        same(pruned(a), pruned(b))
    }

    /// A JSON value without what's empty in it, all the way down; nil when
    /// it is empty itself.
    nonisolated static func pruned(_ value: Any?) -> Any? {
        switch value {
        case nil, is NSNull: return nil
        case let object as [String: Any]:
            let kept = object.compactMapValues { pruned($0) }
            return kept.isEmpty ? nil : kept
        case let array as [Any]:
            return array.isEmpty ? nil : array.map { pruned($0) ?? NSNull() }
        case let text as String: return text.isEmpty ? nil : text
        default:
            // False, or a count of none (a number, as JSON has it, and a
            // flag both, on Apple's systems).
            if let number = value as? NSNumber, number.doubleValue == 0 { return nil }
            if let flag = value as? Bool, !flag { return nil }
            return value
        }
    }

    /// A file's sessions as JSON objects, by id.
    nonisolated static func sessionObjects(_ data: Data) -> [String: [String: Any]] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [:] }
        var found: [String: [String: Any]] = [:]
        for case let object as [String: Any] in list {
            guard let id = (object["info"] as? [String: Any])?["id"] as? String, found[id] == nil else { continue }
            found[id] = object
        }
        return found
    }

    /// The keys of a session's queue: info's `queued`, and beside it the
    /// files and origins of each (StoredSession), taken together.
    nonisolated static let queueKeys: Set<String> = ["queued", "queuedImages", "queuedOrigins"]

    /// A session's queue, its three keys as one value (none for a key it
    /// hasn't).
    nonisolated static func queue(of session: [String: Any]) -> [Any] {
        [(session["info"] as? [String: Any])?["queued"] ?? NSNull(), session["queuedImages"] ?? NSNull(), session["queuedOrigins"] ?? NSNull()]
    }

    /// The queue of `session`, all three keys, put in `merged`.
    nonisolated static func takeQueue(of session: [String: Any], into merged: inout [String: Any]) {
        var info = merged["info"] as? [String: Any] ?? [:]
        info["queued"] = (session["info"] as? [String: Any])?["queued"]
        merged["info"] = info
        merged["queuedImages"] = session["queuedImages"]
        merged["queuedOrigins"] = session["queuedOrigins"]
    }

    /// `ours`, with each key whose value `theirs` changed from `base`'s
    /// (not alike: written out where the other left it out isn't a change)
    /// taken from `theirs` (a key gone from theirs, gone), but those of
    /// `skipping`, left as ours; those of `within` merged the same way, a
    /// level down. Where ours changed it too, and not alike: those of
    /// `joinedKeys` joined (`joined`), any other taken from theirs and put
    /// in `conflicts` (but those of `loadStamped`).
    nonisolated static func merged(ours: [String: Any], theirs: [String: Any], base: [String: Any], within: Set<String> = [],
                                   skipping: Set<String> = [], conflicts: inout [String]) -> [String: Any] {
        var out = ours
        for key in Set(theirs.keys).union(base.keys).sorted() where !skipping.contains(key) && !alike(theirs[key], base[key]) {
            if within.contains(key), let mine = ours[key] as? [String: Any], let now = theirs[key] as? [String: Any],
               let was = base[key] as? [String: Any] {
                var inner: [String] = []
                out[key] = merged(ours: mine, theirs: now, base: was, skipping: skipping, conflicts: &inner)
                conflicts += inner.map { "\(key).\($0)" }
                continue
            }
            let bothChanged = !alike(ours[key], base[key]) && !alike(ours[key], theirs[key])
            if bothChanged, joinedKeys.contains(key) {
                out[key] = joined(ours: ours[key], theirs: theirs[key], base: base[key])
                continue
            }
            if bothChanged, !loadStamped.contains(key) { conflicts.append(key) }
            out[key] = theirs[key]
        }
        return out
    }

    /// Two builds' changes to the same rows or mail joined: a list of
    /// objects with ids (the transcript's rows) joined by id (`joinedList`);
    /// an object of such lists (the mailbox's inbox and outbox), each list
    /// joined so.
    nonisolated static func joined(ours: Any?, theirs: Any?, base: Any?) -> Any? {
        if ours is [Any] || theirs is [Any] {
            return joinedList(ours: ours as? [Any] ?? [], theirs: theirs as? [Any] ?? [], base: base as? [Any] ?? [])
        }
        let mine = ours as? [String: Any] ?? [:]
        let now = theirs as? [String: Any] ?? [:]
        let was = base as? [String: Any] ?? [:]
        var out = mine
        for key in Set(mine.keys).union(now.keys) {
            out[key] = joinedList(ours: mine[key] as? [Any] ?? [], theirs: now[key] as? [Any] ?? [], base: was[key] as? [Any] ?? [])
        }
        return out
    }

    /// Ours, in its order, then what only theirs has, in its order; one
    /// both have is theirs where theirs changed it from base's, else ours.
    nonisolated static func joinedList(ours: [Any], theirs: [Any], base: [Any]) -> [Any] {
        let id = { (item: Any) in (item as? [String: Any])?["id"] as? String }
        var was: [String: Any] = [:]
        for item in base { if let key = id(item), was[key] == nil { was[key] = item } }
        var out = ours
        var at: [String: Int] = [:]
        for (index, item) in out.enumerated() { if let key = id(item), at[key] == nil { at[key] = index } }
        for item in theirs {
            guard let key = id(item) else { continue }
            if let index = at[key] {
                if let before = was[key], !same(item, before) { out[index] = item }
            } else {
                at[key] = out.count
                out.append(item)
            }
        }
        return out
    }

    /// Whether two JSON values are the same, whatever their keys' order.
    nonisolated static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        let write = { (value: Any) in try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys]) }
        return write(a) == write(b)
    }
}
