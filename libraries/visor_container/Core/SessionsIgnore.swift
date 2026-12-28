// What a search over a session's folder leaves out: a `.ignore` file at the
// top of the Sessions folder, which ripgrep reads for every folder below it.
//
// Claude Code lists every file of its session's folder as it starts (`rg
// --files --hidden`), the insides of each clone's .git among them, and each
// file listed is one the VM keeps open on the Mac (HostOpenFiles). Nothing
// in .git is wanted there. A search that names a .git folder still looks in
// it: only a walk down to one leaves it out.

import Foundation

public enum SessionsIgnore {
    static let text = """
        # Made by Visor, which never writes over it. Searches with ripgrep below
        # this folder leave these out, as each agent's listing of its folder does.
        .git/

        """

    /// The file made in `folder` (the Sessions folder, on the Mac), when
    /// there's none; one there is left as it is.
    public static func write(in folder: String, log: (String) -> Void) {
        let file = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(".ignore")
        do {
            try Data(text.utf8).write(to: file, options: .withoutOverwriting)
            log("container: \(file.path) made, for .git folders to be left out of searches")
        } catch CocoaError.fileWriteFileExists {
        } catch {
            log("container: \(file.path) couldn't be made: \(error.localizedDescription)")
        }
    }
}
