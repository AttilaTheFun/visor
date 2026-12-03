// The command-line server: `visor-server` and what follows it. A Visor
// server for a computer without the menu bar app — Linux — run in
// a terminal, where it says what it is doing as it does it, or in the
// background, where it says it to a log file.

import Foundation
import VisorProtocol
import VisorServer

public struct ServerCommand {
    let system: any CommandLineSystem
    let arguments: [String]
    /// Called with the server once it is made, before it serves: what the
    /// binary adds beside it (agent_protocol's driver and runner).
    let onServer: (@MainActor (VisorServer) -> Void)?
    /// Called once this computer's system is set and the server this one
    /// replaces has gone, before the server is made (its sessions read):
    /// what should listen as early as it can (agent_protocol's driver,
    /// which wrappers and runners redial after a restart).
    let beforeServer: (@MainActor () -> Void)?
    /// `agent-proxy …`, the binary's where it has agent-proxy (Linux's):
    /// given what follows and the server's secrets, the exit status.
    let agentProxy: (@MainActor ([String], any SecretStore) -> Int32)?

    /// `arguments` without the program's own name.
    public init(system: any CommandLineSystem, arguments: [String] = Array(CommandLine.arguments.dropFirst()),
                beforeServer: (@MainActor () -> Void)? = nil, onServer: (@MainActor (VisorServer) -> Void)? = nil,
                agentProxy: (@MainActor ([String], any SecretStore) -> Int32)? = nil) {
        self.system = system
        self.arguments = arguments
        self.beforeServer = beforeServer
        self.onServer = onServer
        self.agentProxy = agentProxy
    }

    static let usage = """
        Usage: visor-server [command] [options]

          run      Runs the server here, saying what it does (the default).
          start    Runs it in the background, logging to a file.
          stop     Stops the one running in the background.
          status   Whether it is running, and where clients reach it.
          password Shows the password (making one if there is none);
                   `password <new>` sets it.
          code     Shows the connection code a client adds this computer with.
          lan      `lan on` lets the LAN reach the server's port; `lan off`
                   (the default) does not.
          vpn      `vpn on` lets a VPN (a tailnet) reach the port; `vpn off`
                   (the default) does not.
          network  `network on|off`: the LAN and a VPN both at once. Off, only
                   this computer reaches the port, with a reverse proxy or
                   a tunnel in front, or SSH.
          ssh      `ssh on` (the default) also serves a socket file only this
                   user can open, for clients that come through the
                   computer's own SSH: no password; `ssh off` leaves them
                   the port, with the password.
          auth     `auth password` (the default) asks clients for the
                   password; `auth none` lets in anyone who reaches the
                   server — the path being the proof (a LAN or VPN of your
                   own, SSH alone, a front that signs users in).
          address  Shows the reverse proxy's or tunnel's address, the one
                   clients are told first; `address <url>` sets it and turns
                   that path on, `address -` turns it off. The server takes
                   it when started again.
          standalone
                   `standalone on`: reached only at the address each client
                   added it at (behind a front of its own), its other
                   addresses shared with no one, and out of the relay
                   between computers; `standalone off` (the default)
                   shares them. Also
                   VISOR_STANDALONE=1.
          front    Shows the paths a front reaches this server at (in a
                   container, behind Visor Runner); `front <url>…` sets them
                   (the computer's loopback, LAN and VPN, e.g.
                   http://192.168.1.20:7440), given to clients in place of
                   this container's own addresses; `front -` clears them.
          keep-messages
                   `keep-messages on` (the default) lets clients keep the
                   sessions' messages on their disk; `keep-messages off`
                   asks them to hold only the pages they show, in memory,
                   and to ask again for those they let go of.
          admin-token
                   Asked of the running server over its socket: `admin-token`
                   makes the first one where the server keeps it (the
                   menu bar app's) and there is none, shown once;
                   `admin-token rotate` replaces $VISOR_ADMIN_TOKEN, shown
                   once; `admin-token generate` prints a fresh one and keeps
                   it nowhere, for this server's VISOR_ADMIN_TOKEN.
          keys     `keys rotate` makes a new signing key for the agents'
                   tokens, keeping the one before for a day; `keys rotate
                   --drop-previous` drops every other key at once, and every
                   agent's token with it (on a Mac, the menu bar's alone).
          agent-proxy
                   `agent-proxy secret-set <name>` keeps one of agent-proxy's
                   secrets (docs/agent-proxy.md), its value piped in on
                   standard input (never a terminal): github-token,
                   github-app/key (a PEM), github-app/id,
                   github-app/installation, mcp/token, or
                   mcp/<upstream>/<header>;
                   `agent-proxy secret-remove <name>` removes it. Linux's.
          move-folder --to <folder> [--from <folder>…|--session <id>] [--home <folder>] [--data <folder>] [--dry-run]
                   Gives sessions another working directory, with the server
                   stopped: each session's (or those in each --from folder),
                   and its agent's conversation with it. Claude Code's
                   projects are merged into the new folder's (their memory
                   too, a clashing file renamed), its prompt history and
                   ~/.claude.json follow, and Codex's rollouts and the
                   OpenRouter CLI's sessions are given the folder. With
                   --session, that session alone: its conversation moves,
                   and what it shares with sessions left in its folder is
                   copied. --dry-run says what it would do.

        Options for run and start:
          --port <n>   The port, for the socket and the REST side alike (7433).
          --listen all|loopback
                       Every interface (the LAN and a VPN), or this computer alone.
          --password-file <file>
                       The password, read from a file (a container's secret).
          --admin-token-file <file>|-
                       The admin token, read from a file or (run only) standard
                       input; never on the command line. Its hash is held in
                       memory alone. Without it (or VISOR_ADMIN_TOKEN), there
                       is none: admin REST takes the password and the socket.
          --sessions-dir <folder>
                       A folder of its own for each session, new or moved
                       here: <folder>/Claude/<id> (or Codex/), whatever
                       folder a client asks for. (--sources-dir is
                       taken and not used since 0.61: a moved session brings
                       no repositories.)
          --proxy <url> --proxy-token-file <file> --mcp <name>,…
                       The proxy its pushes go through (<url>/apns/…) and the
                       MCP servers of it its agents are given (<url>/mcp/<name>),
                       with its token for the proxy; kept from then on.
        Each also from the environment, the arguments winning: VISOR_PORT,
        VISOR_LISTEN, VISOR_PASSWORD_FILE, VISOR_ADMIN_TOKEN (the token
        itself), VISOR_FRONT, VISOR_PROXY,
        VISOR_PROXY_TOKEN_FILE, VISOR_MCP, VISOR_SESSIONS_DIR, VISOR_SOURCES_DIR. GET /api/health answers without
        credentials while the server does.
          --log <file> Where its lines go (start: visor-server.log in its folder).
        Settings for this server, kept as the command of the same name keeps
        them, before it runs (for a server a script or a sandbox starts):
          --password <word>          --auth password|none
          --lan on|off  --vpn on|off  --ssh on|off
          --address <url>|-          --standalone on|off
          --front <url>,…|-
          --keep-messages on|off
        In its environment:
          VISOR_RUNTIME_DIR=<folder>
                       Its sockets (the SSH socket, each agent host's) there,
                       not in the home: a home that can't hold a socket, such
                       as a folder shared into a container.
          VISOR_IN_CONTAINER=1
                       This server runs in a container, its agents with it
                       (a co-tenant container): its sessions say so, and
                       clients mark them with a container rather than the
                       system. (Docker's and Podman's containers are found
                       without it.)
          VISOR_DETACH_AGENT_HOST=0|1
                       1 (the default): each session's agent runs under
                       visor-agent-host, beside this program, apart from the
                       server, so a restart leaves it working; an agent that
                       cannot be is not started. 0: agents are the server's
                       own children.
          VISOR_NATIVE_AGENTS_DIAL_IN=0|1
                       1: each native session's agent, from its next start,
                       runs under agent-wrapper (beside this program, or
                       VISOR_AGENT_WRAPPER), which dials the driver
                       (VISOR_AGENT_PROTOCOL_PORT) as a container's does.
                       0: under visor-agent-host. Unset: settings.json's
                       nativeAgentsDialIn (on unless set off).
        """

    /// Runs the command; what it returns is the process's exit status.
    @MainActor
    public func main() async -> Int32 {
        // A command first, or none (options alone): `run`.
        let named = arguments.first.map { !$0.hasPrefix("-") } ?? false
        let command = named ? arguments[0] : "run"
        let rest = Array(arguments.dropFirst(named ? 1 : 0))
        // What a command keeps is in the system's data folder, which the
        // platform says: set first (run and start set their own, with
        // their log). Without it a setting's command stopped the program.
        if command != "run", command != "start" { _ = quietPlatform() }
        do {
            switch command {
            case "run": try await run(ServerOptions(rest, environment: ProcessInfo.processInfo.environment))
            case "start": try start(ServerOptions(rest, environment: ProcessInfo.processInfo.environment))
            case "stop": try await stop()
            case "status": await status()
            case "password": password(rest.first)
            case "code": try code()
            case "network": try network(rest.first)
            case "lan": try path(.lan, rest.first)
            case "vpn": try path(.vpn, rest.first)
            case "ssh": try ssh(rest.first)
            case "auth": try auth(rest.first)
            case "address": address(rest.first)
            case "standalone": try standalone(rest.first)
            case "front": front(Array(rest))
            case "keep-messages": try keepMessages(rest.first)
            case "admin-token": try await adminToken(rest)
            case "keys": try await keys(rest)
            case "agent-proxy":
                guard let agentProxy else { throw CommandLineError.usage("this visor-server has no agent-proxy") }
                return agentProxy(rest, ServerPlatform.current.secrets)
            case "move-folder": try moveFolder(rest)
            case "help", "-h", "--help": print(Self.usage)
            default: throw CommandLineError.usage("unknown command \(command)")
            }
            return 0
        } catch CommandLineError.usage(let problem) {
            FileHandle.standardError.write(Data("visor-server: \(problem)\n\n\(Self.usage)\n".utf8))
            return 2
        } catch CommandLineError.failed(let problem) {
            FileHandle.standardError.write(Data("visor-server: \(problem)\n".utf8))
            return 1
        } catch {
            FileHandle.standardError.write(Data("visor-server: \(error)\n".utf8))
            return 1
        }
    }

    /// The file that says which process runs the server, and on which
    /// port: "<pid> <port>".
    var pidFile: URL { system.dataDirectory.appendingPathComponent("visor-server.pid") }

    /// Removes the pid file if it is this process's. One naming another
    /// process is left: the server already running, which a run refused
    /// for it must not leave without its file.
    static func removePidFile(_ file: URL, ownPID: Int32 = ProcessInfo.processInfo.processIdentifier) {
        let named = (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isWhitespace).first.flatMap { Int32($0) }
        guard named == nil || named == ownPID else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// The process running the server, if one is.
    func runningProcess(_ platform: ServerPlatform) -> Int32? {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = text.split(whereSeparator: \.isWhitespace).first.flatMap({ Int32($0) }),
              pid != ProcessInfo.processInfo.processIdentifier, platform.processes.isRunning(pid) else { return nil }
        return pid
    }

    /// The platform for a command that does not run the server: what it
    /// says goes nowhere.
    func quietPlatform() -> ServerPlatform {
        let platform = system.platform(log: { _ in }, lifecycle: CommandLineLifecycle(system: system, options: ServerOptions(), cleanUp: {}))
        ServerPlatform.current = platform
        return platform
    }
}
