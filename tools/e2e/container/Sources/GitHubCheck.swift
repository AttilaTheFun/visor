// `--github <owner/repository> --owner-token-stdin`: GitHub as the owner,
// checked on real guests booted from this build (docs/containers.md,
// "GitHub as the owner"), against a scratch repository of the owner's:
//
// 1. The admin guest (visor-admin, its own lease's relay token, the owner's
//    token attached by this process's agent-proxy on its streams alone):
//    with real git and curl, a clone; a commit on a fresh branch
//    (`e2e-<run>`) pushed; a pull request of it opened, then commented on.
//    Read back here with the owner's token: the commit's author is the
//    owner's noreply identity (the one Visor gives the admin container's
//    agents), the pull request and the comment are the owner's login's; and
//    each write (the push and its ref, the pull request, the comment) is a
//    write agent-proxy gave the trail.
// 2. A Sessions guest (the Sessions lease, no bot token configured): the
//    same push and comment refused, and never the owner's (its branch isn't
//    on GitHub; the pull request has the admin guest's comment alone).
// 3. No token in any guest's output, the egress log, or a line said here.
// Then the pull request is closed. The branch is left: no ref is deleted.

import Foundation
import Synchronization
import VisorAgentProxyHost
import VisorContainer
import VisorContainerCore
import VisorProtocol
import VisorServer

extension ContainerCheck {
    func githubChecks(repository: String, token: String, relayPort port: Int, secrets: MemorySecrets, places: AgentProxyHost.Places,
                      driverPort: Int, _ checks: inout Checks) async throws {
        let api = GitHubAPI(token: token)
        guard let owner = await api.owner() else { throw CheckError("GitHub didn't say whose the token is (GET /user)") }
        Self.say("the owner: @\(owner.login), committing as \(owner.identity.name) <\(owner.identity.email)>")
        let branch = "e2e-\(scratch.id)"
        let images = ContainerizationBackend()
        let authorities: @Sendable () -> [URL] = { [URL(fileURLWithPath: places.caCertificate)] }
        let area = adminArea.appendingPathComponent("visor-e2e-\(scratch.id)", isDirectory: true)
        try FileManager.default.createDirectory(at: area, withIntermediateDirectories: true)
        defer { if !options.keep { try? FileManager.default.removeItem(at: area) } }
        var outputs: [String] = []

        // 1. The admin guest.
        let adminToken = secrets.get(AgentProxySettings.secretKey(AgentProxySettings.relayTokenName(lease: AgentProxySettings.adminLease)))
        let adminLayout = ContainerLayout(root: scratch.layout.root, container: ContainerLayout.admin)
        let claudeFolder = VisorServer.containerClaudeFolder(sessions: area.path)
        let adminConfiguration = ContainerEngineConfiguration(enabled: true, cpus: options.cpus, memoryGiB: options.memoryGiB, idleMinutes: 30,
                                                              image: options.image, relayPort: port,
                                                              claudeMCP: ContainerClaudeMCP(folder: claudeFolder, servers: [:], strict: true))
        let admin = ContainerEngine(context: ContainerEngine.Context(
            name: ContainerEngine.adminName, host: .current, locate: { adminLayout }, linuxPrograms: options.linux,
            version: "e2e-\(scratch.id)", sessions: area.path,
            relaySocket: scratch.root.appendingPathComponent("run/relay-a.sock"), relayToken: { adminToken },
            driverSocket: scratch.root.appendingPathComponent("run/driver-a.sock"), driverPort: driverPort, authorities: authorities,
            assets: images, backend: ContainerizationMachines(images: images), configuration: { adminConfiguration }, log: { Self.say($0) }))
        defer { if !options.keep { try? FileManager.default.removeItem(at: adminLayout.ownFolder) } }
        let adminStatus = await admin.start()
        checks.record("the admin guest boots", adminStatus.state == .running)
        guard adminStatus.state == .running else { return }
        // As Visor gives the admin container's agents: the owner's identity, gh's placeholder.
        let environment = VisorServer.adminGitEnvironment.merging(owner.identity.environment) { $1 }
            .merging(["GH_TOKEN": "visor-agent-proxy"]) { $1 }
        let clone = area.appendingPathComponent("clone").path
        let push = await exec(admin, "admin-push", ["/bin/sh", "-c", """
            set -e
            git clone -q https://github.com/\(repository).git \(clone) && cd \(clone)
            git checkout -q -b \(branch)
            echo "visor e2e \(scratch.id)" > e2e-\(scratch.id).txt && git add e2e-\(scratch.id).txt
            git commit -q -m "visor e2e: GitHub as the owner (\(scratch.id))"
            git push -q origin \(branch) 2>&1 && echo pushed
            """], environment: environment)
        outputs.append(push.output)
        checks.record("1. the admin guest clones the scratch repository and pushes a fresh branch \(branch): \(push.output)",
                      push.status == 0 && push.output.hasSuffix("pushed"))
        let opened = await exec(admin, "admin-pr", ["/bin/sh", "-c",
            "curl -sS -X POST -H 'Authorization: token visor-agent-proxy' -H 'Accept: application/vnd.github+json' "
                + "https://api.github.com/repos/\(repository)/pulls "
                + "-d '{\"title\":\"visor e2e \(scratch.id)\",\"head\":\"\(branch)\",\"base\":\"main\",\"body\":\"GitHub as the owner, end to end.\"}' "
                + "| grep -o '\"number\": *[0-9]*' | head -1 | grep -o '[0-9]*$'"], environment: environment)
        outputs.append(opened.output)
        let number = Int(opened.output.trimmingCharacters(in: .whitespaces))
        checks.record("1. the admin guest opens a pull request of it: #\(opened.output)", number != nil)
        var comment = (status: Int32(-1), output: "")
        if let number {
            comment = await exec(admin, "admin-comment", ["/bin/sh", "-c",
                "curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'Authorization: token visor-agent-proxy' "
                    + "https://api.github.com/repos/\(repository)/issues/\(number)/comments -d '{\"body\":\"From the admin guest.\"}'"],
                environment: environment)
            outputs.append(comment.output)
            checks.record("1. the admin guest comments on it: \(comment.output)", comment.output == "201")
        }
        _ = await admin.stop()

        // Read back as the owner.
        let author = await api.commitAuthor(repository, ref: branch)
        checks.record("1. the commit's author is the owner's identity: \(author ?? "none")",
                      author == "\(owner.identity.name) <\(owner.identity.email)>")
        if let number {
            let opener = await api.login(of: "/repos/\(repository)/pulls/\(number)")
            checks.record("1. the pull request is the owner's: @\(opener ?? "none")", opener == owner.login)
            let commenters = await api.logins(of: "/repos/\(repository)/issues/\(number)/comments")
            checks.record("1. the comment is the owner's: \(commenters)", commenters == [owner.login])
        }
        let trail = writes.withLock { $0 }
        Self.say("the trail's writes: \(trail)")
        checks.record("1. the push and its ref are a write in the trail", trail.contains { $0.hasPrefix("push \(repository):") && $0.contains("refs/heads/\(branch)") })
        checks.record("1. the pull request is a write in the trail", trail.contains { $0.hasPrefix("POST api.github.com/repos/\(repository)/pulls ") })
        if let number {
            checks.record("1. the comment is a write in the trail",
                          trail.contains { $0.hasPrefix("POST api.github.com/repos/\(repository)/issues/\(number)/comments ") })
        }

        // 2. A Sessions guest: no bot token, never the owner.
        let sessionsToken = secrets.get(AgentProxySettings.secretKey(AgentProxySettings.relayTokenName))
        let plain = ContainerEngineConfiguration(enabled: true, cpus: options.cpus, memoryGiB: options.memoryGiB, idleMinutes: 30,
                                                 image: options.image, relayPort: port)
        let sessionsLayout = scratch.layout
        let sessions = ContainerEngine(context: ContainerEngine.Context(
            host: .current, locate: { sessionsLayout }, linuxPrograms: options.linux, version: "e2e-\(scratch.id)", sessions: scratch.sessions.path,
            relaySocket: scratch.relaySocket, relayToken: { sessionsToken }, driverPort: driverPort, authorities: authorities, assets: images,
            backend: ContainerizationMachines(images: images), configuration: { plain }, log: { Self.say($0) }))
        let sessionsStatus = await sessions.start()
        checks.record("2. a Sessions guest boots", sessionsStatus.state == .running)
        if sessionsStatus.state == .running {
            let local = scratch.sessions.appendingPathComponent("e2e-github").path
            let theirs = branch + "-sessions"
            let tried = await exec(sessions, "sessions-push", ["/bin/sh", "-c", """
                git init -q \(local) && cd \(local)
                git -c user.name=e2e -c user.email=e2e@example.invalid commit -q --allow-empty -m "from a Sessions guest"
                git push -q https://github.com/\(repository).git HEAD:refs/heads/\(theirs) 2>&1 && echo pushed || echo refused
                """], environment: ["GH_TOKEN": "visor-agent-proxy"])
            outputs.append(tried.output)
            checks.record("2. a Sessions guest's push is refused: \(tried.output)", tried.output.hasSuffix("refused"))
            if let number {
                let said = await exec(sessions, "sessions-comment", ["/bin/sh", "-c",
                    "curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'Authorization: token visor-agent-proxy' "
                        + "https://api.github.com/repos/\(repository)/issues/\(number)/comments -d '{\"body\":\"From a Sessions guest.\"}'"],
                    environment: ["GH_TOKEN": "visor-agent-proxy"])
                outputs.append(said.output)
                checks.record("2. a Sessions guest's comment is refused: \(said.output)", said.output != "201")
                let commenters = await api.logins(of: "/repos/\(repository)/issues/\(number)/comments")
                checks.record("2. nothing of the Sessions guest's on GitHub as the owner: the comments are \(commenters)", commenters == [owner.login])
            }
            let landed = await api.commitAuthor(repository, ref: theirs)
            checks.record("2. its branch isn't on GitHub", landed == nil)
        }
        _ = await sessions.stop()
        checks.record("2. the trail has no write of the Sessions guest's", writes.withLock { $0 }.count == trail.count)

        // 3. No token anywhere it could show.
        let egress = (try? String(contentsOfFile: places.egressLog, encoding: .utf8)) ?? ""
        let lines = Self.said.withLock { $0 }.joined(separator: "\n")
        for (where_, text) in [("the guests' output", outputs.joined(separator: "\n")), ("the egress log", egress), ("this run's lines", lines)] {
            checks.record("3. no token in \(where_)", !text.contains(token))
        }

        // Closed: the run leaves an open pull request behind it nowhere.
        if let number {
            let closed = await api.close(repository, number: number)
            checks.record("the pull request #\(number) closed", closed)
        }
    }
}

/// GitHub's REST API as the owner, from this process alone (never a guest).
struct GitHubAPI {
    let token: String

    struct Owner {
        let login: String
        let identity: ContainerGitIdentity
    }

    func call(_ method: String, _ path: String, body: [String: Any]? = nil) async -> (status: Int, json: Any?) {
        var request = URLRequest(url: URL(string: "https://api.github.com" + path)!)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let body { request.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return (0, nil) }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, try? JSONSerialization.jsonObject(with: data))
    }

    /// The owner, and the identity Visor gives the admin container's agents
    /// (its name, else its login; its noreply email).
    func owner() async -> Owner? {
        let (status, json) = await call("GET", "/user")
        guard status == 200, let user = json as? [String: Any], let login = user["login"] as? String,
              let id = (user["id"] as? NSNumber)?.intValue else { return nil }
        let name = (user["name"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? login
        return Owner(login: login, identity: ContainerGitIdentity(name: name, email: "\(id)+\(login)@users.noreply.github.com"))
    }

    /// A ref's commit's author, "Name <email>"; nil when there's no such ref.
    func commitAuthor(_ repository: String, ref: String) async -> String? {
        let (status, json) = await call("GET", "/repos/\(repository)/commits/\(ref)")
        guard status == 200, let author = ((json as? [String: Any])?["commit"] as? [String: Any])?["author"] as? [String: Any],
              let name = author["name"] as? String, let email = author["email"] as? String else { return nil }
        return "\(name) <\(email)>"
    }

    func login(of path: String) async -> String? {
        let (status, json) = await call("GET", path)
        guard status == 200 else { return nil }
        return ((json as? [String: Any])?["user"] as? [String: Any])?["login"] as? String
    }

    func logins(of path: String) async -> [String] {
        let (status, json) = await call("GET", path)
        guard status == 200, let items = json as? [[String: Any]] else { return [] }
        return items.compactMap { ($0["user"] as? [String: Any])?["login"] as? String }
    }

    func close(_ repository: String, number: Int) async -> Bool {
        await call("PATCH", "/repos/\(repository)/pulls/\(number)", body: ["state": "closed"]).status == 200
    }
}
