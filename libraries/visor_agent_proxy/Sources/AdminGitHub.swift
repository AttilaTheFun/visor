// GitHub as the computer's owner, for the admin container alone
// (docs/containers.md, "GitHub as the owner"). A stream whose lease is the
// admin container's (`visor-admin`, proven by the relay: the PROXY header
// written on this computer and that lease's own relay token) is sent on to
// GitHub's hosts with the owner's credential, which the host gives
// (`credential`: on the Mac, the personal access token the owner pasted
// there, else the shared sign-in's token, both from the data protection
// keychain),
// past every gate rule: whatever the token's scopes allow (the owner's
// decision, 6 Dec 2026). No other lease ever gets it. Without it the admin
// container's requests are refused, saying why, and never sent with the
// gate's token (the bot's) instead. Each write it makes (a REST call other
// than a read, a GraphQL mutation, a push's ref updates) is given to
// `wrote` once GitHub has answered, for the admin trail: never a header, a
// body or the token.

import Foundation

/// The owner's GitHub, for the admin container's streams.
public struct AdminGitHub: Sendable {
    /// The admin container's lease, as its relay names it.
    public static let lease = "visor-admin"

    /// A token of the owner's, and what the trail calls it ("shireworks",
    /// "personal token"; empty: not said).
    public struct Credential: Sendable {
        public let token: String
        public let name: String

        public init(token: String, name: String) {
            self.token = token
            self.name = name
        }
    }

    /// The owner's credential now, or why there is none (thrown: said to
    /// the client and in the log; never the token, its length or its start).
    public let credential: @Sendable () async throws -> Credential
    /// Each write the admin container made, once GitHub has answered it.
    public let wrote: @Sendable (AdminGitHubWrite) -> Void
    /// Each answer of GitHub's to a request that went on with a credential:
    /// its status (401: GitHub turned the token down).
    public let answered: @Sendable (Credential, Int) -> Void

    public init(credential: @escaping @Sendable () async throws -> Credential, wrote: @escaping @Sendable (AdminGitHubWrite) -> Void,
                answered: @escaping @Sendable (Credential, Int) -> Void = { _, _ in }) {
        self.credential = credential
        self.wrote = wrote
        self.answered = answered
    }

    /// One token, not named in the trail.
    public init(token: @escaping @Sendable () async throws -> String, wrote: @escaping @Sendable (AdminGitHubWrite) -> Void) {
        self.init(credential: { Credential(token: try await token(), name: "") }, wrote: wrote)
    }

    /// Why the owner's token can't be had.
    public struct Unavailable: Error, CustomStringConvertible, Sendable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }
}

/// A write the admin container made through GitHub's hosts.
public struct AdminGitHubWrite: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case rest, graphQL, push
    }

    /// A ref a push updated.
    public struct RefUpdate: Equatable, Sendable {
        public var ref: String
        public var old: String
        public var new: String

        public init(ref: String, old: String, new: String) {
            self.ref = ref
            self.old = old
            self.new = new
        }
    }

    public var kind: Kind
    public var method: String
    public var host: String
    /// Its path, without its query.
    public var path: String
    /// `owner/name`, where the path names one; empty for GraphQL's.
    public var repository: String
    /// A GraphQL write's root fields (`mergePullRequest`); empty when its
    /// document couldn't be read (logged all the same).
    public var mutations: [String] = []
    public var refs: [RefUpdate] = []
    /// The credential it went on with, by name (AdminGitHub.Credential).
    public var credential = ""
    /// GitHub's answer's status.
    public var status: Int = 0

    public init(kind: Kind, method: String, host: String, path: String, repository: String, mutations: [String] = [],
                refs: [RefUpdate] = [], status: Int = 0) {
        self.kind = kind
        self.method = method
        self.host = host
        self.path = path
        self.repository = repository
        self.mutations = mutations
        self.refs = refs
        self.status = status
    }

    /// As the trail says it, in one line.
    public var summary: String {
        let what: String
        switch kind {
        case .rest:
            what = "\(method) \(host)\(path)"
        case .graphQL:
            what = "GraphQL " + (mutations.isEmpty ? "mutation (unreadable)" : mutations.joined(separator: ", "))
        case .push:
            let updates = refs.map { update -> String in
                if Self.isZero(update.new) { return "\(update.ref) deleted" }
                if Self.isZero(update.old) { return "\(update.ref) created at \(update.new.prefix(7))" }
                return "\(update.ref) \(update.old.prefix(7))..\(update.new.prefix(7))"
            }
            what = "push \(repository): " + (updates.isEmpty ? "no refs" : updates.joined(separator: ", "))
        }
        return what + " → \(status)" + (credential.isEmpty ? "" : " (\(credential))")
    }

    static func isZero(_ sha: String) -> Bool { !sha.isEmpty && sha.allSatisfy { $0 == "0" } }

    /// The write a request is, if it's one: nil for a read (GET, HEAD,
    /// OPTIONS; a fetch's upload-pack; an LFS batch; a GraphQL query).
    static func of(method: String, host: String, uri: String, body: Data?) -> AdminGitHubWrite? {
        let method = method.uppercased()
        guard !["GET", "HEAD", "OPTIONS"].contains(method) else { return nil }
        let path = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? uri
        let host = host.lowercased()
        let repository = repository(host: host, path: path)
        if host == "github.com" {
            if path.hasSuffix("/git-upload-pack") || path.hasSuffix("/info/lfs/objects/batch") { return nil }
            if path.hasSuffix("/git-receive-pack") {
                var refs: [RefUpdate] = []
                if let body, case .list(let list, _) = GitPushCommands.read(Array(body)) {
                    refs = list.commands.map { RefUpdate(ref: $0.ref, old: $0.old, new: $0.new) }
                }
                return AdminGitHubWrite(kind: .push, method: method, host: host, path: path, repository: repository, refs: refs)
            }
        }
        if host == "api.github.com", path == "/graphql" {
            guard let mutations = graphQLMutations(body) else { return nil }
            return AdminGitHubWrite(kind: .graphQL, method: method, host: host, path: path, repository: "", mutations: mutations)
        }
        return AdminGitHubWrite(kind: .rest, method: method, host: host, path: path, repository: repository)
    }

    /// A GraphQL request's mutation's root fields; nil for a query (or a
    /// subscription); empty for a body that can't be read (taken for a write).
    static func graphQLMutations(_ body: Data?) -> [String]? {
        guard let body, let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let query = object["query"] as? String, let document = GraphQLDocument.parse(query) else { return [] }
        let named = object["operationName"] as? String
        let operation = named.flatMap { name in document.operations.first { $0.name == name } } ?? document.operations.first
        guard let operation else { return [] }
        guard operation.kind == "mutation" else { return nil }
        return operation.root.compactMap { selection in
            if case .field(let name, _, _) = selection { return name }
            return nil
        }
    }

    /// `owner/name` from a path of GitHub's hosts: `/repos/<owner>/<name>/…`
    /// on the API's and uploads', `/<owner>/<name>(.git)/…` on github.com's.
    static func repository(host: String, path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        if host == "github.com" {
            guard parts.count >= 2 else { return "" }
            let name = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
            return "\(parts[0])/\(name)"
        }
        guard parts.count >= 3, parts[0] == "repos" else { return "" }
        return "\(parts[1])/\(parts[2])"
    }
}
