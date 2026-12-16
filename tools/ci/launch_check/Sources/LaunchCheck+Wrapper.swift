import Foundation

/// The app's agent-wrapper (Contents/Helpers/agent-wrapper), which every
/// native session's agent runs under: a release without it would start no
/// agent, so the check fails it. It must answer `agent-wrapper --version`
/// (agent_protocol 0.15.0 and later; Visor pins 0.16.0): anything else, a
/// dyld abort above all (0.85.1 and 0.86.1's, 134: no LC_RPATH for its
/// Span library), fails the check with what it said.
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
        let err = Pipe()
        asked.standardOutput = out
        asked.standardError = err
        do {
            try asked.run()
        } catch {
            return "\(app.url.lastPathComponent)'s agent-wrapper doesn't run: \(error.localizedDescription)"
        }
        asked.waitUntilExit()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard asked.terminationStatus == 0, said.hasPrefix("agent-wrapper ") else {
            let complaint = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n").prefix(3).joined(separator: " / ")
            return "\(app.url.lastPathComponent)'s agent-wrapper --version ended \(asked.terminationStatus)"
                + (complaint.isEmpty ? "" : ": \(complaint)")
        }
        say("\(said), in Contents/Helpers")
        return nil
    }
}
