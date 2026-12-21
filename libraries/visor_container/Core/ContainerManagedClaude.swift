// The admin container's Claude, configured by Visor alone (docs/containers.md,
// "The admin area"): its settings and instructions are Claude Code's managed
// ones, written fresh at each boot into the container's own folder on the
// Visor volume (`Containers/admin/claude-code/`) and shared read-only at
// /etc/claude-code, where Claude reads its managed settings and CLAUDE.md
// first, over the user's. No session in the guest can change them (the
// share is read-only, root or not), and the managed settings let no hook
// run but those they name (none). Nothing in them is copied from another
// Claude folder.
//
// Its own Claude folder (CLAUDE_CONFIG_DIR, on the Admin volume) is
// Claude's to write (its state, its transcripts), so at each boot what could
// steer it is taken out of it: the user's settings and CLAUDE.md, and its
// commands, agents, hooks, skills, plugins and output styles; its MCP
// servers are rewritten to Visor's alone (ContainerClaudeMCP, strict).

import Foundation

public struct ContainerManagedClaude: Equatable, Sendable {
    /// Where Claude Code reads its managed settings on Linux.
    public static let inGuest = "/etc/claude-code"

    /// managed-settings.json: no hooks, and none but managed ones allowed.
    public var settings: String
    /// The managed CLAUDE.md.
    public var instructions: String
    /// The container's own Claude folder (CLAUDE_CONFIG_DIR), scrubbed at
    /// each boot; nil: left as it is.
    public var userFolder: String?

    public init(instructions: String, userFolder: String?) {
        settings = Self.settingsJSON
        self.instructions = instructions
        self.userFolder = userFolder
    }

    static let settingsJSON = """
    {
      "disableAllHooks": true,
      "allowManagedHooksOnly": true,
      "hooks": {}
    }

    """

    /// What's taken out of its own Claude folder at each boot.
    public static let scrubbed = ["settings.json", "settings.local.json", "CLAUDE.md", "commands", "agents", "hooks", "skills", "plugins",
                                  "output-styles"]

    /// The managed files written afresh into `folder` (whatever was there
    /// removed first; read-only files), and the user's folder scrubbed.
    public func write(into folder: URL, log: (String) -> Void) throws {
        let files = FileManager.default
        try? files.removeItem(at: folder)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        for (name, text) in [("managed-settings.json", settings), ("CLAUDE.md", instructions)] {
            let file = folder.appendingPathComponent(name)
            guard files.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o444]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
            }
        }
        if let userFolder {
            let base = URL(fileURLWithPath: userFolder, isDirectory: true)
            var removed: [String] = []
            for name in Self.scrubbed {
                let path = base.appendingPathComponent(name).path
                // Not followed: a link is removed as a link.
                if (try? files.attributesOfItem(atPath: path)) != nil {
                    try? files.removeItem(atPath: path)
                    removed.append(name)
                }
            }
            if !removed.isEmpty { log("container: \(removed.joined(separator: ", ")) taken out of \(userFolder): Visor's config alone steers it") }
        }
        log("container: its Claude's managed settings and CLAUDE.md written afresh, read-only at \(Self.inGuest)")
    }
}
