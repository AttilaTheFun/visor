// fake-claude: `claude -p` in stream JSON, played from a recording
// (FAKE_CLAUDE_RECORDING; README.md), for the end-to-end tests: no model,
// no account, no tokens. Or, with FAKE_CLAUDE_RECORD set, the real claude
// recorded into one (Recorder). FAKE_CLAUDE_LOG, if set, is a file it
// tells what it does (its turns, and why it ended). FAKE_CLAUDE_PACE
// scales the recorded delays (0: none, for its own tests).
// FAKE_CLAUDE_SIGNED_OUT_RECORDING, if set, is played instead until it is
// signed in with `auth login` (SignIn).

import Foundation

let environment = ProcessInfo.processInfo.environment
let arguments = Array(CommandLine.arguments.dropFirst())

func log(_ line: String) {
    FileHandle.standardError.write(Data("fake-claude: \(line)\n".utf8))
    guard let path = environment["FAKE_CLAUDE_LOG"], !path.isEmpty else { return }
    if !FileManager.default.fileExists(atPath: path) { _ = FileManager.default.createFile(atPath: path, contents: nil) }
    guard let file = FileHandle(forWritingAtPath: path) else { return }
    file.seekToEndOfFile()
    file.write(Data("[\(ProcessInfo.processInfo.processIdentifier)] \(line)\n".utf8))
    file.closeFile()
}

if let record = environment["FAKE_CLAUDE_RECORD"], !record.isEmpty {
    let real = environment["FAKE_CLAUDE_REAL"].flatMap { $0.isEmpty ? nil : $0 } ?? "claude"
    let program = real.contains("/") ? real : (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/\(real)" }
        .first { FileManager.default.isExecutableFile(atPath: $0) && ClaudeProjectFolder.realPath($0) != ClaudeProjectFolder.realPath(CommandLine.arguments[0]) }
    guard let program, let recorder = Recorder(path: record) else {
        log("can't record: no real claude (FAKE_CLAUDE_REAL), or \(record) can't be written")
        exit(2)
    }
    exit(recorder.run(program, arguments: arguments))
}

if arguments.first == "auth", arguments.dropFirst().first == "login" {
    exit(SignIn.login(log: log))
}

let options: FakeClaudeOptions
do {
    options = try FakeClaudeOptions(arguments: arguments)
} catch {
    log("\(error)")
    exit(2)
}
let signedOut = environment["FAKE_CLAUDE_SIGNED_OUT_RECORDING"].flatMap { $0.isEmpty || SignIn.signedIn ? nil : $0 }
guard let path = signedOut ?? environment["FAKE_CLAUDE_RECORDING"], !path.isEmpty else {
    log("FAKE_CLAUDE_RECORDING names no recording to play")
    exit(2)
}
do {
    let recording = try Recording(path: path)
    let cwd = FileManager.default.currentDirectoryPath
    let conversation = try Conversation(resume: options.resume, fork: options.forkSession, cwd: cwd)
    log("\(options.resume.map { "resumed \($0)" } ?? "began \(conversation.sessionID)") in \(cwd), from \(conversation.url.path)"
        + (options.partialMessages ? ", with partial messages" : ", without partial messages")
        + ", effort \(options.effort ?? "none")" + (signedOut != nil ? ", signed out" : ""))
    let pace = environment["FAKE_CLAUDE_PACE"].flatMap(Double.init) ?? 1
    try Replay(options: options, recording: recording, conversation: conversation, log: log, pace: max(0, pace)).run()
    log("stdin ended")
} catch {
    // Claude Code's words on stderr, and its status: 1.
    log("\(error)")
    exit(1)
}
