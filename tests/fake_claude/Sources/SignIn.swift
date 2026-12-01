import Foundation

/// Claude Code's sign-in, played: `claude auth login` as Claude Code 2.1.333
/// says it (recorded with no credentials), then the code read from stdin.
/// A code signs it in: a file in its config folder says so, and a turn is
/// played from the recording then, not the signed-out one
/// (FAKE_CLAUDE_SIGNED_OUT_RECORDING). No code, and it is not signed in.
enum SignIn {
    /// The file that says it is signed in, in its config folder.
    static func marker(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        ClaudeProjectFolder.configFolder(environment: environment).appendingPathComponent("fake-claude-signed-in")
    }

    static var signedIn: Bool { FileManager.default.fileExists(atPath: marker().path) }

    /// The page it asks the user to open: no real one.
    static let page = "https://claude.ai/oauth/authorize?fake-claude=1"

    /// `auth login [options]`: its status.
    static func login(log: (String) -> Void) -> Int32 {
        let out = FileHandle.standardOutput
        out.write(Data("Opening browser to sign in…\nIf the browser didn't open, visit:\n\(page)\nPaste code here if prompted > ".utf8))
        guard let code = readLine(strippingNewline: true)?.trimmingCharacters(in: .whitespaces), !code.isEmpty else {
            out.write(Data("\nLogin failed: no code was given.\n".utf8))
            log("auth login: no code")
            return 1
        }
        let marker = marker()
        do {
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(code.utf8).write(to: marker)
        } catch {
            out.write(Data("\nLogin failed: \(error)\n".utf8))
            return 1
        }
        out.write(Data("Login successful.\n".utf8))
        log("auth login: signed in with code \(code)")
        return 0
    }
}
