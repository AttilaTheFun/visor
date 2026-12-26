// The owner's GitHub, for the admin container alone (docs/containers.md,
// "GitHub as the owner"): the token of the GitHub sign-in the owner's apps
// share (shireworks_kit's GitHubSharedSignIn: one OAuth sign-in by device
// flow, kept in the data protection keychain's group that Visor.app's
// entitlements already list, its place in the GitHubShared… keys of its
// Info.plist, stamped by CI: tools/shared_sign_in). Visor never signs in or
// out of it; a token that's about to run out is renewed as every app of the
// sign-in renews it (under its shared lock). Signing out where it was signed
// in signs the admin container out within a minute. Taken only when its
// scopes cover `repo workflow`. Given to agent-proxy for the admin
// container's streams alone (AdminGitHub), never written anywhere, never
// logged: what's said of it is "present, scope ok" or why not.
// A personal access token the owner pasted in Settings on this Mac
// (PersonalGitHubTokenStore) goes in its place for as long as it's kept,
// ended or not.

import Foundation
import GitHubAuth
import Synchronization
import VisorAgentProxy
import VisorAgentProxyHost
import VisorProtocol
import VisorServer

enum OwnerGitHub {
    /// The scopes the admin container needs: its pushes, pull requests,
    /// merges and `.github/` files.
    static let wanted = "repo workflow"

    /// What was read, and when: read again after a minute.
    private static let held = Mutex<(at: Date, read: Result<String, AdminGitHub.Unavailable>)?>(nil)

    /// The owner's personal token, where one was pasted.
    static let personal = MacSecrets.personalGitHubToken()

    /// What the admin container's GitHub goes on with now, or why nothing.
    static func credential() async throws -> AdminGitHub.Credential {
        try await personal.credential { try await token() }
    }

    /// The shared sign-in's token now, or why there's none.
    static func token() async throws -> String {
        let now = Date()
        if let held = held.withLock({ $0 }), now.timeIntervalSince(held.at) < 60 { return try held.read.get() }
        let read = await read(GitHubSharedSignIn.main)
        held.withLock { $0 = (now, read) }
        return try read.get()
    }

    /// As Settings and the log say it: never the token, its length or its start.
    static func status() async -> String {
        do {
            _ = try await token()
            return "present, scope ok"
        } catch {
            return "\(error)"
        }
    }

    static func read(_ signIn: GitHubSharedSignIn?) async -> Result<String, AdminGitHub.Unavailable> {
        guard let signIn else { return .failure(.init("this build of Visor has no shared GitHub sign-in")) }
        guard let kept = signIn.store.token(for: signIn.clientID) else {
            return .failure(.init("no one is signed in to GitHub in the owner's apps (Shireworks)"))
        }
        return await judged(kept) { try await renewed(signIn) }
    }

    /// Its token renewed as the sign-in's apps renew it: under their lock.
    @MainActor
    private static func renewed(_ signIn: GitHubSharedSignIn) async throws -> String {
        guard let credentials = signIn.credentials(scope: wanted) else {
            throw AdminGitHub.Unavailable("the shared GitHub sign-in's renewal lock can't be reached")
        }
        return try await credentials.access()
    }

    /// The kept token taken, or why not: its scopes, then (renewed first if
    /// it's about to run out) its access token.
    static func judged(_ kept: GitHubToken, renew: () async throws -> String) async -> Result<String, AdminGitHub.Unavailable> {
        guard kept.covers(wanted) else {
            return .failure(.init("the shared GitHub sign-in doesn't cover the repo and workflow scopes: sign in again in Shireworks"))
        }
        guard kept.expiresSoon(), kept.refresh != nil else { return .success(kept.access) }
        do {
            return .success(try await renew())
        } catch {
            return .failure(.init("the shared GitHub sign-in's token couldn't be renewed: open Shireworks to sign in again"))
        }
    }

    /// The newest version `repository` has published (its latest release's
    /// tag, never a draft or a prerelease), read with the shared sign-in,
    /// which follows no redirect: a renamed repository's isn't known.
    static func publishedVersion(of repository: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.setValue("Bearer " + (try await token()), forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.visorEphemeral.data(for: request, delegate: NoRedirects())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let release = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = release["tag_name"] as? String else { throw AdminGitHub.Unavailable("GitHub answered \(status)") }
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    // MARK: Who the admin container commits as

    /// The owner's account as GitHub says it with the token: its login and
    /// the git identity it commits as.
    struct Account: Equatable, Sendable {
        let login: String
        let id: Int
        let identity: ContainerGitIdentity
    }

    /// The owner's account, kept for the token it was asked with (held in
    /// memory, never written or logged).
    private static let accountHeld = Mutex<(for: String, account: Account)?>(nil)

    /// The owner's account: nil without the token or an answer from GitHub.
    /// What is held already is said while GitHub turns the token down, too;
    /// GitHub isn't asked then.
    static func ownerAccount() async -> Account? {
        guard let known = await personal.known(signIn: { try await token() }) else { return nil }
        return await account(of: known.credential.token, asking: !known.turnedDown)
    }

    /// The account `token` is of, as GitHub says, or said before; not
    /// `asking`, only the latter.
    private static func account(of token: String, asking: Bool = true) async -> Account? {
        if let kept = accountHeld.withLock({ $0 }), kept.for == token { return kept.account }
        guard asking else { return nil }
        guard let (data, response) = try? await user(token) else { return nil }
        // Counted with the proxy's requests, where it is the personal token.
        personal.answered(AdminGitHub.Credential(token: token, name: PersonalGitHubToken.name), status: response.statusCode)
        guard response.statusCode == 200,
              let found = account(fromUser: data) else {
            ServerPlatform.current.log("agent-proxy: github: the owner's account couldn't be read: the admin container commits with no identity")
            return nil
        }
        accountHeld.withLock { $0 = (token, found) }
        return found
    }

    /// GitHub's `/user` with `token`, which goes to no other address: a
    /// redirect isn't followed.
    private static func user(_ token: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: "https://api.github.com/user")!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.visorEphemeral.data(for: request, delegate: NoRedirects())
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    // MARK: The personal token, from Settings on this Mac

    /// `pasted` checked with GitHub and kept, or why not. The account it
    /// has to be of is the shared sign-in's.
    static func keepPersonal(_ pasted: String, end: Date?) async throws(PersonalGitHubToken.Refusal) {
        let token = try PersonalGitHubToken.classic(pasted)
        guard let signedIn = try? await self.token(), let owner = await account(of: signedIn) else {
            throw .init(description: "Sign in to GitHub in Shireworks first: the token is checked to be of that account.")
        }
        guard let (data, response) = try? await user(token) else { throw .init(description: "GitHub can't be reached. Try again.") }
        try personal.keep(PersonalGitHubToken.checked(token, status: response.statusCode, header: { response.value(forHTTPHeaderField: $0) },
                                                      body: data, owner: owner.id, typed: end))
        ServerPlatform.current.log("admin: a personal GitHub token was set for the admin container, from Settings on this Mac")
    }

    /// The personal token removed: the shared sign-in again.
    static func removePersonal() -> Bool {
        let done = personal.remove()
        ServerPlatform.current.log("admin: the admin container's personal GitHub token " + (done ? "was removed" : "couldn't be removed"))
        return done
    }

    /// The admin container's git identity: the owner's name (else login)
    /// and the noreply email of the account.
    static func gitIdentity() async -> ContainerGitIdentity? {
        await ownerAccount()?.identity
    }

    /// As Settings says it: acting as the account, or why not.
    static func standing() async -> OwnerGitHubStanding {
        if let personal = personal.standing() { return personal }
        let said = await status()
        guard said == "present, scope ok" else { return OwnerGitHubStanding(acting: false, said: said) }
        return OwnerGitHubStanding(acting: true, login: await ownerAccount()?.login, said: said, credential: PersonalGitHubTokenStore.signInName)
    }

    /// From GitHub's `/user`: the login, the name (else the login), and
    /// `<id>+<login>@users.noreply.github.com`.
    static func account(fromUser data: Data) -> Account? {
        guard let user = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let login = user["login"] as? String, !login.isEmpty, let id = (user["id"] as? NSNumber)?.intValue else { return nil }
        let name = (user["name"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? login
        return Account(login: login, id: id, identity: ContainerGitIdentity(name: name, email: "\(id)+\(login)@users.noreply.github.com"))
    }
}
