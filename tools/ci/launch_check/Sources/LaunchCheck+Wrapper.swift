import Foundation

/// The app's agent-wrapper (Contents/Helpers/agent-wrapper), which every
/// native session's agent runs under from 0.75 (nativeAgentsDialIn on by
/// default): a release without it would keep its sessions on the host path,
/// so the check fails it. Its version, as `agent-wrapper --version` says
/// it (agent_protocol 0.15.0 and later), is reported.
extension LaunchCheck {
    /// Why the app's agent-wrapper fails, or nil when it's there to run.
    static func wrapperProblem(_ app: VisorApp) -> String? {
        let wrapper = app.url.appendingPathComponent("Contents/Helpers/agent-wrapper")
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: wrapper.path, isDirectory: &folder), !folder.boolValue else {
            return "\(app.url.lastPathComponent) has no Contents/Helpers/agent-wrapper: its native sessions couldn't run under a wrapper"
        }
        guard FileManager.default.isExecutableFile(atPath: wrapper.path) else {
            return "\(app.url.lastPathComponent)'s Contents/Helpers/agent-wrapper isn't executable"
        }
        let asked = Process()
        asked.executableURL = wrapper
        asked.arguments = ["--version"]
        let out = Pipe()
        asked.standardOutput = out
        asked.standardError = Pipe()
        do {
            try asked.run()
        } catch {
            return "\(app.url.lastPathComponent)'s agent-wrapper doesn't run: \(error.localizedDescription)"
        }
        asked.waitUntilExit()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if asked.terminationStatus == 0, said.hasPrefix("agent-wrapper ") {
            say("\(said), in Contents/Helpers")
        } else {
            say("Contents/Helpers/agent-wrapper runs, older than agent_protocol 0.15.0 (no --version)")
        }
        return nil
    }
}
