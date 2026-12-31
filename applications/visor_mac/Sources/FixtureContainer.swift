// The proof's pictures of a container's restart that waits for its sessions
// (Settings › Containers): the section itself, over a stand-in for the
// server's answers that takes its buttons' calls. Nothing runs a container.
//
//   -visor.fixture.screen container-waiting   asked for, two sessions at work
//   -visor.fixture.screen container-gave-up   not idle in time
//
// Opened by hand on either, Restart When Idle, Cancel, Restart Now and Try
// Again go from one to the other as they do on a server.

import SwiftUI
import Synchronization
import VisorClient
import VisorProtocol
import VisorServices

@MainActor
struct FixtureContainer: View {
    static var shown: Bool { service != nil }
    /// The stand-in, on one of those screens.
    static let service: Answers? = switch VisorFixture.screen {
    case "container-waiting": Answers(waiting)
    case "container-gave-up": Answers(gaveUp)
    default: nil
    }

    nonisolated private static let since: Double = 1_790_000_000
    nonisolated fileprivate static let waiting = ContainerIdleRestart(phase: .waiting, since: since, until: since + 3600, working: [
        .init(name: "Release notes", what: "at work"),
        .init(name: "Website", what: "in the background: Watching the build"),
    ], held: 1)
    nonisolated fileprivate static let gaveUp = ContainerIdleRestart(phase: .gaveUp, since: since, until: since + 3600, why: "after an hour, still not idle: "
        + "Release notes (at work). What was sent meanwhile has gone to its sessions.")

    nonisolated fileprivate static let programs = JSONValue.object(["programs": .array([(AgentKind.claude, "2.1.0"), (.codex, "0.140.0")].map {
        ContainerAgentProgram(agent: $0.0, programs: AgentPrograms(image: $0.1, fetched: [], chosen: nil), tested: $0.1).json
    })])

    private let client = VisorAgentServer(record: AgentServerRecord(id: "fixture", name: "Snapshot Mac", address: "snapshot.local"))

    var body: some View {
        var settings = ServerControls.Settings()
        settings.containerEnabled = true
        return Form { ContainerSettingsSection(settings: settings, client: client, send: { _ in }) }
            .formStyle(.grouped)
            .textFieldStyle(.roundedBorder)
            // The restart's row is the section's last.
            .defaultScrollAnchor(.bottom)
            .preferredColorScheme(VisorFixture.appearance == "dark" ? .dark : .light)
    }

    /// `/api/container` as a server answers it.
    final class Answers: VisorHTTPService {
        private let restart: Mutex<ContainerIdleRestart?>

        init(_ restart: ContainerIdleRestart?) { self.restart = Mutex(restart) }

        func request(method: String, url: String, body: String, authorization: String) async throws -> String {
            let asked = url.split(separator: "/").last
            if asked == "programs" { return FixtureContainer.programs.encoded() }
            switch asked {
            case "restart-idle": restart.withLock { $0 = FixtureContainer.waiting }
            case "cancel-restart", "restart": restart.withLock { $0 = nil }
            default: break
            }
            var status = ContainerStatus(state: .running, enabled: true, canRun: true, cpus: 8, memoryGiB: 32, since: 1_790_000_000,
                                         processes: 6, claudeSignedIn: true)
            status.idleRestart = restart.withLock { $0 }
            return status.json.encoded()
        }
    }
}
