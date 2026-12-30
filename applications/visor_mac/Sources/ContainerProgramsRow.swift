// Settings › Sessions Container's Claude Code and Codex: the versions its
// agents run, a newer one installed without a new image, the way back, and
// the idle agents restarted onto it, each by a click here alone
// (docs/containers.md, "Updating Claude Code and Codex").

import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct ContainerProgramsRow: View {
    var status: ContainerStatus?
    var client: VisorAgentServer
    @State private var programs: [ContainerAgentProgram] = []
    @State private var problem: String?
    @State private var busy = false
    @State private var installing: ContainerAgentProgram?
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading) {
            ForEach(programs) { program in
                if program.id != programs.first?.id { Divider() }
                row(program)
            }
            if let problem { Text(problem).font(.caption).foregroundColor(.red).textSelection(.enabled) }
        }
        .task(id: status?.state) {
            while !Task.isCancelled {
                if status?.state == .running { await look() } else { programs = [] }
                try? await Task.sleep(for: .seconds(programs.contains { $0.installing != nil || $0.restarting } ? 2 : 10))
            }
        }
        .confirmationDialog("Install \(installing?.agent.title ?? "") \(installing?.newest ?? "")?", isPresented: $asking, presenting: installing) { program in
            Button("Install") { act(program, "install", version: program.newest) }
            Button("Cancel", role: .cancel) {}
        } message: { program in
            Text(Self.installNote(program))
        }
    }

    private func row(_ program: ContainerAgentProgram) -> some View {
        VStack(alignment: .leading) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.words(program)).accessibilityIdentifier("container-program-\(program.id)")
                Spacer()
                if program.installing != nil || program.restarting {
                    ProgressView().controlSize(.small)
                } else {
                    if let newest = Self.offered(program) {
                        Button("Install \(newest)…") {
                            installing = program
                            asking = true
                        }
                        .accessibilityIdentifier("container-program-\(program.id)-install")
                    }
                    if program.idle > 0 {
                        Button("Restart Idle Agents") { act(program, "restart") }
                            .help("Tries it first in a short session of its own, which uses a little of the account's limits, then restarts the idle "
                                  + "agents one at a time. One at work moves when its turn ends.")
                            .accessibilityIdentifier("container-program-\(program.id)-restart")
                    }
                    if program.previous != nil || program.programs.chosen != nil {
                        Menu("Change Version") {
                            if let previous = program.previous { Button("Use \(previous)") { act(program, "previous") } }
                            if program.programs.chosen != nil {
                                Button("Use the Image's" + (program.programs.image.map { " (\($0))" } ?? "")) { act(program, "image") }
                            }
                        }
                        .fixedSize()
                        .accessibilityIdentifier("container-program-\(program.id)-back")
                    }
                }
            }
            .disabled(busy)
            Text(Self.note(program)).font(.caption).foregroundColor(.secondary)
            if let problem = program.problem {
                Text(problem).font(.caption).foregroundColor(.red).textSelection(.enabled)
                    .accessibilityIdentifier("container-program-\(program.id)-problem")
                if let trial = program.trial, LocalServer.shared.canOpenSessions {
                    Button("Open Its Session") { LocalServer.shared.openSession(trial) }
                        .help("Opens the session the version was tried in, in Visor's window.")
                        .accessibilityIdentifier("container-program-\(program.id)-trial")
                }
            }
        }
    }

    private func look() async {
        do {
            programs = try await client.containerPrograms()
            problem = nil
        } catch {
            problem = VisorAgentServer.problem(error)
        }
    }

    private func act(_ program: ContainerAgentProgram, _ action: String, version: String? = nil) {
        busy = true
        Task {
            do {
                programs = try await client.containerProgram(program.agent, action, version: version)
                problem = nil
            } catch {
                problem = VisorAgentServer.problem(error)
            }
            busy = false
        }
    }

    /// The newest version, where it's another than what's in use, and not
    /// older than it.
    static func offered(_ program: ContainerAgentProgram) -> String? {
        guard let newest = program.newest, newest != program.programs.chosen, !program.programs.fetched.contains(newest),
              isNewer(newest, than: program.inUse) else { return nil }
        return newest
    }

    static func words(_ program: ContainerAgentProgram) -> String {
        let title = program.agent.title
        if let installing = program.installing { return "\(title): installing \(installing)…" }
        guard let inUse = program.inUse else { return "\(title): version not known" }
        return "\(title) \(inUse)" + (program.programs.chosen == nil ? ", the image's" : ", installed here") + (program.restarting ? ": restarting agents…" : "")
    }

    static func note(_ program: ContainerAgentProgram) -> String {
        var parts = ["This Visor was tested with \(program.tested)."]
        if let newest = offered(program) {
            parts.append("\(newest) is out" + (isNewer(newest, than: program.tested) ? ", newer than Visor was tested with." : "."))
        }
        let others = program.idle + program.working
        if others > 0 {
            parts.append("\(others) agent\(others == 1 ? " still runs" : "s still run") another version"
                         + (program.working > 0 ? ", \(program.working) of them at work." : "."))
        }
        return parts.joined(separator: " ")
    }

    static func installNote(_ program: ContainerAgentProgram) -> String {
        let newer = program.newest.map { isNewer($0, than: program.tested) } == true
        return (newer ? "It's newer than Visor was tested with. " : "")
            + "Visor downloads it from npm's registry and checks npm's signature. Agents started from then on run it; those that run keep the "
            + "version they have until they're restarted. You can go back at any time."
    }

    /// Whether `version` is newer than `other`, both MAJOR.MINOR.PATCH.
    static func isNewer(_ version: String, than other: String?) -> Bool {
        guard let other else { return true }
        return other.compare(version, options: .numeric) == .orderedAscending
    }
}
