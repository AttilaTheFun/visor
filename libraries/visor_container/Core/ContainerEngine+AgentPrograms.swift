// Newer versions of the agents' programs in the container, without a new
// image (docs/containers.md, "Updating Claude Code and Codex"): those Visor
// fetched (AgentPackageStore) shared read-only at /opt/visor/agents, each
// tried there once before it can be chosen, and the one in use first on the
// PATH of all that runs in it. An agent keeps the one it started with.

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// Where the versions Visor fetched are in the guest.
    public static let agentsInGuest = "/opt/visor/agents"
    /// How long a program has to say its version.
    static let versionLimit = 60

    /// The versions fetched for this container, or nil where it has none of
    /// its own.
    func agentPackages(_ layout: ContainerLayout) -> AgentPackageStore? {
        if let packages { return packages }
        packages = context.agentPackages?(layout.agents)
        return packages
    }

    /// Their folder shared read-only, tidied first: nothing runs from it yet.
    func shareAgentPackages(_ layout: ContainerLayout, _ configuration: ContainerEngineConfiguration) async throws -> [ContainerBootSpec.Share] {
        guard let packages = agentPackages(layout) else { return [] }
        try FileManager.default.createDirectory(at: layout.agents, withIntermediateDirectories: true)
        await tidyAgentPackages(packages, configuration)
        return [ContainerBootSpec.Share(source: layout.agents.path, destination: Self.agentsInGuest, readOnly: true)]
    }

    /// Removes the versions no one chose, had before, or runs; not while
    /// another is on its way.
    func tidyAgentPackages(_ packages: AgentPackageStore, _ configuration: ContainerEngineConfiguration) async {
        guard fetching == nil else { return }
        for package in AgentPackage.allCases {
            let choice = configuration.agentPrograms[package]
            let run = programsRun.values.compactMap { $0[package] }
            await packages.tidy(package, keeping: Set([choice?.version, choice?.previous, fetched[package]].compactMap { $0 } + run))
        }
    }

    /// The newest version of `package` published.
    public func newestVersion(of package: AgentPackage) async throws -> String {
        guard let packages = try agentPackages(context.locate()) else { throw AgentPackageError.notHere }
        return try await packages.newest(package)
    }

    /// Fetches `version` and tries it in the container, which runs: there to
    /// be chosen once this returns. One at a time.
    public func fetchProgram(_ package: AgentPackage, _ version: String) async throws {
        guard machine != nil, state == .running, let layout else { throw ContainerEngineError.notRunning }
        guard let packages = agentPackages(layout), sharesAgents else { throw AgentPackageError.notHere }
        guard fetching == nil else { throw AgentPackageError.another }
        fetching = package
        defer { fetching = nil }
        context.log("container: fetching \(package.rawValue) \(version)")
        try await packages.fetch(package, version) { path in
            try await self.versionSaid(by: Self.agentsInGuest + "/" + path)
        }
        fetched[package] = version
        context.log("container: \(package.rawValue) \(version) is there and has said its version")
    }

    /// What's there of each program: the image's version, those fetched, and
    /// the one an agent started now would run.
    public func programs() async -> [AgentPackage: AgentPrograms] {
        guard sharesAgents, let packages else { return [:] }
        let images = await imageVersions()
        let choices = context.configuration().agentPrograms
        return Dictionary(uniqueKeysWithValues: AgentPackage.allCases.map { package in
            let there = packages.versions(package)
            let programs = AgentPrograms(image: images[package], fetched: there, chosen: choices[package]?.inUse(over: images[package], of: there))
            return (package, programs)
        })
    }

    /// The versions Visor fetched that what starts now is to run; the
    /// image's is any other's. Nothing is asked where no one chose any.
    func programsInUse() async -> [AgentPackage: String] {
        guard sharesAgents, let packages, context.configuration().agentPrograms.values.contains(where: { $0.version != nil }) else { return [:] }
        let images = await imageVersions()
        // Read after the wait: a choice made meanwhile counts.
        let choices = context.configuration().agentPrograms
        var inUse: [AgentPackage: String] = [:]
        for (package, choice) in choices {
            inUse[package] = choice.inUse(over: images[package], of: packages.versions(package))
        }
        return inUse
    }

    /// The program in the guest.
    static func programInGuest(_ package: AgentPackage, _ version: String) -> String {
        "\(agentsInGuest)/\(package.rawValue)/\(version)/\(package.program)"
    }

    /// The image's own versions, asked once for each start of the container,
    /// and again where one didn't say.
    private func imageVersions() async -> [AgentPackage: String] {
        guard machine != nil else { return [:] }
        if let said = imageSaid, said.generation == generation { return await said.versions.value }
        let asking = generation
        let versions = Task { () -> [AgentPackage: String] in
            var versions: [AgentPackage: String] = [:]
            for package in AgentPackage.allCases {
                guard let said = try? await self.versionSaid(by: package.rawValue) else { continue }
                versions[package] = said.split(whereSeparator: \.isWhitespace).map(String.init).first(where: AgentPackage.isVersion)
            }
            return versions
        }
        imageSaid = (asking, versions)
        let said = await versions.value
        if said.count < AgentPackage.allCases.count, imageSaid?.generation == asking { imageSaid = nil }
        return said
    }

    /// What `program` prints for `--version` in the container, the image's
    /// own programs alone on its PATH.
    func versionSaid(by program: String) async throws -> String {
        // Never what starts it.
        guard machine != nil else { throw ContainerEngineError.notRunning }
        var request = ContainerExec(id: "version-" + UUID().uuidString.lowercased(), arguments: Self.askingVersion(of: program))
        request.imagesProgramsOnly = true
        let execution = try await exec(request)
        defer { try? FileManager.default.removeItem(at: execution.log) }
        guard await execution.wait() == 0 else { return "" }
        return String(decoding: (try? Data(contentsOf: execution.log)) ?? Data(), as: UTF8.self)
    }

    /// `program --version` with an empty home of its own, nothing of the
    /// container's environment but its PATH, and `limit` seconds.
    static func askingVersion(of program: String, limit: Int = versionLimit) -> [String] {
        let script = """
        home=$(mktemp -d) || exit 1
        trap 'rm -rf "$home"' EXIT
        cd "$home" || exit 1
        env -i HOME="$home" TMPDIR="$home" PATH="$PATH" timeout -k 5 "$2" "$1" --version < /dev/null 2> /dev/null
        """
        return ["/bin/sh", "-c", script, "sh", program, String(limit)]
    }
}

extension AgentProgramChoice {
    /// The fetched version to run rather than the image's, `image`; nil, the
    /// image's: chosen, not there any more, or newer than one not gone back
    /// to on purpose.
    func inUse(over image: String?, of there: [String]) -> String? {
        guard let version, there.contains(version) else { return nil }
        if !kept, let image, AgentPackage.isNewer(image, than: version) { return nil }
        return version
    }
}
