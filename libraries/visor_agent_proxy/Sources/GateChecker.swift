import Foundation

/// The reads the proxy makes before a write goes on (docs/github-gate-rules.md,
/// §4.2): GitHubGate says which (GateCheck), and these read GitHub with the
/// session's token and decide, in gh_mcp's order and words. The first that
/// fails is the answer.
struct GateChecker: Sendable {
    let rules: GateRules
    let github: any GitHubReading
    /// The GitHub App's bot, whose issues and pull requests an agent may
    /// close (GateChecker+Close); nil when the token isn't the App's.
    var bot: GitHubAppIdentity? = nil
    /// The gate's count of dispatches on main (GitHubGate's `throttle`).
    var throttle = DispatchThrottle()

    func run(_ check: GateCheck) async -> CheckOutcome {
        switch check {
        case .merge(let repository, let number, let sha, let method):
            return await merge(repository, number, sha: sha, method: method)
        case .graphQLMerge(let id, let method, let variable, let expected):
            return await graphQLMerge(id, method: method, variable: variable, expected: expected)
        case .updateBranch(let repository, let number):
            return await pullToUpdate(repository, number)
        case .graphQLUpdateBranch(let id):
            switch await pullRequest(node: id) {
            case .failure(let outcome): return outcome
            case .success(let (repository, number)): return await pullToUpdate(repository, number)
            }
        case .rerun(let repository, let run, let failedOnly):
            return await rerun(repository, run, failedOnly: failedOnly)
        case .cancel(let repository, let run):
            return await cancel(repository, run)
        case .dispatch(let repository, let workflow, let branch, let inputs):
            return await dispatch(repository, workflow, branch: branch, inputs: inputs).outcome
        case .releaseEdit(let repository, let release, let proposal):
            return await releaseEdit(repository, release, proposal: proposal)
        case .graphQLNodes(let nodes):
            return await resolve(nodes)
        case .push(let repository, let branches):
            return await push(repository, branches)
        case .close(let repository, let number):
            return await close(repository, number)
        case .graphQLClose(let id, let kind):
            return await close(node: id, kind: kind)
        }
    }

    /// A path segment as GitHub's paths take it.
    static func encoded(_ segment: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    /// A branch's path: each of its segments encoded.
    static func encodedBranch(_ branch: String) -> String {
        branch.split(separator: "/").map { encoded(String($0)) }.joined(separator: "/")
    }

    static func short(_ sha: String) -> String { String(sha.prefix(12)) }

    // MARK: A draft's edit, nodes, a push

    /// What a draft was proposed with: its tag, and the commit Logan's Release
    /// makes it on.
    static let proposalFields: Set<String> = ["tag_name", "target_commitish"]

    /// [RL6], [RL7]: a draft only, and it keeps the tag and commit it was
    /// proposed with: what the request says of them is the draft's own, and
    /// both are sent on, since GitHub resets a draft's tag when an edit leaves
    /// it out.
    private func releaseEdit(_ repository: String, _ release: Int, proposal: [String: GateJSON]) async -> CheckOutcome {
        let answer = await github.get("/repos/\(repository)/releases/\(release)")
        guard answer.ok else { return .fail("GitHub didn't give release \(release) of \(repository) (\(answer.status))") }
        guard answer["draft"]?.bool == true else {
            let tag = answer["tag_name"]?.string ?? ""
            return .refuse("release \(release) (\(tag)) is published; the agent proxy edits drafts only")
        }
        var own: [String: GateJSON] = [:]
        for field in Self.proposalFields.sorted() {
            guard let value = answer[field]?.string, !value.isEmpty else {
                return .fail("GitHub didn't give the \(field) of release \(release) of \(repository)")
            }
            // Byte for byte: String's == takes two spellings of a letter as one.
            if let sent = proposal[field], !(sent.string?.utf8.elementsEqual(value.utf8) ?? false) {
                return .refuse("a draft keeps the tag and commit it was proposed with: its \(field) stays \(value); "
                    + "leave it out, and edit the name or the body")
            }
            own[field] = .string(value)
        }
        return .pass(.bodyFields(own))
    }

    /// [R2] for a mutation's nodes: each what it may be, in an allowed
    /// repository.
    private func resolve(_ nodes: [GateCheck.GraphQLNode]) async -> CheckOutcome {
        let query = """
            query($ids: [ID!]!) { nodes(ids: $ids) { __typename \
            ... on Repository { nameWithOwner } \
            ... on PullRequest { repository { nameWithOwner } } \
            ... on Issue { repository { nameWithOwner } } \
            ... on PullRequestReview { repository { nameWithOwner } } \
            ... on PullRequestReviewThread { repository { nameWithOwner } } } }
            """
        let answer = await github.graphQL(query, variables: ["ids": .array(nodes.map { .string($0.id) })])
        guard answer.ok, let found = answer["data", "nodes"]?.array, found.count == nodes.count else {
            return .fail("GitHub didn't resolve the mutation's nodes (\(answer.status))")
        }
        for (node, resolved) in zip(nodes, found) {
            guard let kind = resolved.object?["__typename"]?.string else { return .refuse("\(node.id) is no node the agent proxy can see") }
            guard node.kinds.contains(kind) else { return .refuse("\(node.id) is a \(kind), not a \(node.kinds.joined(separator: " or "))") }
            let object = resolved.object ?? [:]
            guard let repository = object["nameWithOwner"]?.string ?? object["repository"]?.object?["nameWithOwner"]?.string else {
                return .fail("GitHub gave \(node.id) no repository")
            }
            guard rules.allows(repository) else {
                return .refuse("\(repository) is not among the repositories the agent proxy allows (\(rules.named))")
            }
        }
        return .pass(nil)
    }

    /// [G3c]: none of the branches is the repository's default.
    /// A push: never to the default branch (while the rules protect it),
    /// and, with the auth token rather than the App's (`bot` nil), only
    /// where GitHub says that token can't change workflows. The App's token
    /// is minted without `workflows` (GateRules), so GitHub refuses a push
    /// that adds or edits a file under .github/workflows; a classic token
    /// without the `workflow` scope is refused the same way. GitHub lets a
    /// push that deletes one through all the same (seen 21 Dec 2026), and
    /// the pack, which would say which files a push touches, isn't read
    /// here: a deletion on a branch is caught where it would take effect,
    /// by the merge's own check, which refuses a pull request whose diff
    /// touches .github/workflows unless it's allowed for that pull request.
    /// A token with the `workflow` scope, or a fine-grained token (whose
    /// scopes GitHub doesn't say), could change workflows: its pushes are
    /// refused, so the bot's limits never hang on which credential is kept.
    private func push(_ repository: String, _ branches: [String]) async -> CheckOutcome {
        let answer = await github.get("/repos/\(repository)")
        guard answer.ok, let defaultBranch = answer["default_branch"]?.string else {
            return .fail("GitHub gave \(repository) no default branch (\(answer.status))")
        }
        if bot == nil, let refusal = Self.tokenMayChangeWorkflows(scopes: answer.scopes) {
            return .refuse(refusal)
        }
        if rules.protectDefaultBranch, let pushed = branches.first(where: { rules.protects($0, defaultBranch: defaultBranch) }) {
            return .refuse("\(pushed) is \(repository)'s default branch; push a branch of your own and open a pull request")
        }
        return .pass(nil)
    }

    /// Why the auth token's pushes are refused, from its scopes as GitHub
    /// said them; nil when it can't change workflows.
    static func tokenMayChangeWorkflows(scopes: String?) -> String? {
        guard let scopes else {
            return "pushes go through with the GitHub App's token (which can't change workflows), or a classic auth token without the "
                + "workflow scope: this auth token's scopes aren't known (a fine-grained token?), so it's refused"
        }
        let said = scopes.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !said.contains("workflow") else {
            return "pushes go through with the GitHub App's token, or a classic auth token without the workflow scope: this one "
                + "has the workflow scope, which could change .github/workflows, so it's refused"
        }
        return nil
    }
}
