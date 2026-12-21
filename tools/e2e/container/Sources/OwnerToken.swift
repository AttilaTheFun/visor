// `--owner-token-stdin`: the owner's GitHub token for GitHubCheck, read from
// standard input alone. Piped in (a terminal is refused, so it's never typed
// where it's echoed or kept in a shell's history), one line, held in this
// process's memory: never put in an argument, the environment, a file or a
// line of output.

import Foundation

enum OwnerToken {
    static func read() -> String {
        guard isatty(STDIN_FILENO) == 0 else {
            ContainerCheckOptions.fail("--owner-token-stdin takes the token piped in, never from a terminal")
        }
        let data = FileHandle.standardInput.readData(ofLength: 16 << 10)
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.count == 1, let token = lines.first.map({ $0.trimmingCharacters(in: .whitespaces) }), !token.isEmpty,
              !token.contains(" ") else {
            ContainerCheckOptions.fail("--owner-token-stdin takes one line on standard input: the token alone")
        }
        return token
    }
}
