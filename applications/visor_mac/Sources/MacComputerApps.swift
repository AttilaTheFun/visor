// The Mac's apps for an admin session's mac_app (VisorServer+AdminApps):
// seen, opened and asked to quit through NSWorkspace, as any app may, with
// no entitlement of its own. Never Visor itself, whose agents would end
// with it.

import AppKit
import VisorLaunchAgent
import VisorServer

struct MacComputerApps: ComputerApps {
    func state(of bundle: String, agent: String?) async -> ComputerAppState {
        var agentRunning: Bool?
        if let agent { agentRunning = await Launchctl.runningState(label: agent) }
        let app = await running(bundle, agent: agent)
        let place = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
        return ComputerAppState(version: place.flatMap(Self.version), running: app != nil, since: app?.launchDate, agentRunning: agentRunning)
    }

    func open(_ bundle: String) async -> String? {
        guard let place = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return "it isn't installed" }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: place, configuration: configuration)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func quit(_ bundle: String, agent: String?) async -> Bool {
        guard bundle != Bundle.main.bundleIdentifier, let app = await running(bundle, agent: agent) else { return false }
        return app.terminate()
    }

    func published(_ repository: String) async throws -> String {
        try await OwnerGitHub.publishedVersion(of: repository)
    }

    /// The app's own process: its background agent may be a program of the
    /// same bundle, and isn't it.
    private func running(_ bundle: String, agent: String?) async -> NSRunningApplication? {
        var background: Int32?
        if let agent { background = await Launchctl.pid(label: agent) }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first { !$0.isTerminated && $0.processIdentifier != background }
    }

    /// The version in the bundle on disk, read afresh (Bundle keeps what it
    /// read first).
    private static func version(_ place: URL) -> String? {
        guard let data = try? Data(contentsOf: place.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }
}
