// swift-tools-version: 5.9

// The SwiftPM dependencies Visor consumes through rules_swift_package_manager:
// AgentUI (the agent chat page and the navigation containers), swift-nio-ssh,
// swift_sql (SQLite for the message cache, on every host). rspm reads
// Package.resolved for the pinned graph and generates one `@swiftpkg_<name>`
// repo per package.
import PackageDescription

let package = Package(
    name: "visor_swift_packages",
    platforms: [.iOS("18.0"), .macOS("15.0")],
    dependencies: [
        // Isomer's Swift (SwiftUI and the frameworks beneath it off Apple's
        // platforms; Foundation is in Isomer's Swift SDKs since 0.56).
        .package(url: "https://github.com/AttilaTheFun/isomer.git", exact: "0.80.1"),
        .package(
            url: "https://github.com/AttilaTheFun/agent_ui.git",
            // 0.60.1: a conversation with pictures stays there on the web and
            // Android (agent_ui#134);
            // 0.60.0: the conversation's scrolling and paging rewritten: it
            // holds its end or the row being read, whatever comes in
            // (agent_ui#133);
            // 0.59.1: the conversation stays at the row being read when rows
            // far from it come or go (agent_ui#132);
            // 0.59.0: rows far below the reader let go of and loaded again
            // (agent_ui#131);
            // 0.58.0: a holdAnimationsStill environment switch holds the
            // working spinner (and other never-ending animations) on one
            // fixed frame, so a proof catches the same picture each run
            // (agent_ui#130); off by default, set by Visor's proof fixture;
            // 0.57.7: the message box keeps the keyboard after a send on a
            // Mac (agent_ui#129);
            // 0.57.6: the picture viewer scrolls when zoomed, its bar clear of
            // the picture (agent_ui#124), and the messages on a Mac stay whole as the
            // box grows by a line (agent_ui#125);
            // 0.57.5: the transcript stays in sight on Android beside a
            // sidebar (agent_ui#123);
            // 0.57.4: the transcript follows a tool call that joins the
            // agent's last message (agent_ui#122);
            // 0.57.3: the transcript rises with the keyboard, its last
            // rows no longer under the composer as it comes (agent_ui#114);
            // 0.57.2: Quick Look on Apple's platforms alone, so AgentUI
            // builds for the web and Android under isomer 0.72 (agent_ui#113);
            // 0.57.1: the composer's busy menu (send now, queue, stop) takes
            // taps around its circle, as stop and send do (agent_ui#112);
            // 0.57.0: push-to-talk dictation, for voice input (agent_ui#111,
            // docs/voice-input.md); 0.56.1: the composer's whole box focuses its field, a tap in
            // the room around the message as on its words (agent_ui#110,
            // visor#694); 0.56.0's transcript column centred in the pane, with the
            // composer's width and centre, on a Mac whose scrollers take room
            // (agent_ui#109); 0.55.0's AgentView catchUp, so history caught
            // up on goes to the thread's end in one jump (agent_ui#108), on
            // 0.54.0's
            // MarkdownPreview for the sidebar's previews (agent_ui#102,
            // visor#560), the composer's suggestions in a 320 pt window
            // (agent_ui#106) and the composer centred in its pane on a Mac
            // (agent_ui#107).
            exact: "0.60.1"
        ),
        // agent_protocol: its services' Swift (VisorDriver, the native
        // runner) and agent-wrapper (the Mac app's Helpers), by release.
        // 0.7.0 (agent_protocol#19): the wrapper reads Claude's partial
        // messages, and EphemeralState.responding; 0.8.0 (agent_protocol#20)
        // reports context_used and context_compacted. 0.6.0's wrapper takes its token on a descriptor (AGENT_TOKEN_FD,
        // the Sessions container's standard input) or in a file it deletes,
        // and makes itself undumpable on Linux (agent_protocol#17), on
        // 0.5.0's conversation hand-back (DriverMessage.hand_back,
        // ReturnConversation, WrapperHello.protocol 2; #15) and
        // RenewResponse.token (#14), and 0.4.0's Job.token, MCP, approvals
        // and Job.skip_permissions (#9 to #13).
        // 0.9.0 (agent_protocol#21): the wrapper's codex harness. 0.10.0:
        // a turn Claude begins itself is busy, and a row's tool call with
        // its input (agent_protocol#22). 0.11.0: a turn's failure
        // (WrapperMessage.failure, agent_protocol#25).
        // 0.12.0: a model change taken live (DriverMessage.model, protocol 3,
        // agent_protocol#26). 0.13.0: what the account and conversation have
        // used, and what runs in the background (EphemeralState.spent, plan,
        // limits, background; agent_protocol#27, #28).
        // 0.14.0: a question on the side (DriverMessage.side_question,
        // protocol 4; agent_protocol#29) and the memory guard (protocol 5;
        // agent_protocol#30).
        // 0.15.0: a driver at a socket file (unix:///path, agent_protocol#31)
        // and the wrapper's version (WrapperHello.version, #32).
        // 0.16.0: forks and branches made by the wrapper
        // (AgentSpec.fork_session, fork_at; agent_protocol#33).
        // 0.17.0: a job's further MCP servers for Claude (AgentSpec.mcp_servers,
        // agent_protocol#37); 0.18.0: for Codex too, and in AGENT_JOB
        // (`mcpServers`; agent_protocol#38): Nimbus's for the Sessions
        // container's Codex; 0.19.0: Codex's goal met as a row, and its
        // command refusals as notices (agent_protocol#39); 0.20.0: Claude's
        // goal met as a row, from its log (agent_protocol#40, #41); 0.21.0:
        // Claude Code and Codex started through OpenRouter's Ori
        // (`ori-claude`, `ori-codex`; agent_protocol#47); 0.21.1: why a
        // harness failed, in its end's reason (agent_protocol#50, #51);
        // 0.21.2: a long Codex thread resumed without its whole history
        // on one line, which held up all it said next (agent_protocol#52);
        // 0.22.0: a model the harness refuses, with why
        // (WrapperMessage.model_refused, agent_protocol#53); 0.23.0:
        // Antigravity, through its own ACP agent (agent_protocol#54);
        // 0.24.0: a Codex thread refused is asked for again, and an agent's
        // end told before the wrapper exits (agent_protocol#55); 0.25.0:
        // Codex uses the session's own MCP servers without asking where
        // it acts on its own, and Claude's model is the one that wrote its
        // last message (agent_protocol#57, #58); 0.26.0: an agent in a
        // memory and CPU group of its own (`AGENT_OWN_GROUP`,
        // agent_protocol#59); 0.27.0: an agent compacting its context says
        // since when (EphemeralState.compacting_since, agent_protocol#61);
        // 0.28.0: a turn whose agent has written nothing for three minutes
        // says since when (EphemeralState.quiet_since, agent_protocol#63).
        .package(
            url: "https://github.com/AttilaTheFun/agent_protocol.git",
            exact: "0.28.0"
        ),
        // Its gRPC: the versions Isomer resolves already, and its protobuf.
        .package(url: "https://github.com/grpc/grpc-swift-2.git", from: "2.4.4"),
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport.git", from: "2.12.0"),
        .package(url: "https://github.com/grpc/grpc-swift-protobuf.git", from: "2.5.0"),
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.39.0"),
        // SSH as a road to a server: the client's own SSH connection, a
        // port forwarded to the server on its loopback (SSHAgentServer).
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.9.0"),
        // Certificates and TLS, at the versions gRPC's transport resolves.
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.21.1"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.6"),
        // SQLite for the message cache: the system's on Apple's platforms,
        // its vendored amalgamation elsewhere (WebAssembly included).
        .package(
            url: "https://github.com/AttilaTheFun/swift_sql.git",
            exact: "0.35.0"
        ),
        // Shireworks Kit (shake_kit and update_kit in one package, Logan, 24
        // Nov 2026): what an app developed through Shireworks builds in. Its
        // crashes filed as GitHub issues (ShireworksCrashes, on KSCrash), a
        // shake or Help › Report a Bug… filing one (ShireworksShake), and its
        // build written to the database it shares with Shireworks, whose
        // offers of an update it answers (ShireworksUpdates). Visor's Apple
        // apps alone (applications/visor_ios, visor_mac, visor_disk_utility),
        // at their root views and scenes: nothing portable (visor_ui,
        // visor_client) depends on it. Each capability does nothing without
        // the Info.plist keys and entitlements CI's builds to publish carry
        // (tools/signing, tools/shared_sign_in). Exactly 0.3.1: the public
        // repository's crash privacy (from 0.1.0; Visor's is public), Report
        // a Bug's sheet opening at once, and a build handed over again after
        // a failed install (or offered anew) taken without a relaunch.
        // Not 0.5.0 or later before a release that comes after 0.118: from
        // 0.5.0 Shireworks may offer to put the version before back, and the
        // versions before 0.118 don't say which format they keep Visor's data
        // in (StateFormat), so one that would drop a limit the person set
        // could come back unnoticed. The release that takes it also declines
        // an offer to roll back that asks for the older version's data
        // (`restoreState`), unless Visor can really put that back.
        .package(
            url: "https://github.com/AttilaTheFun/shireworks_kit.git",
            exact: "0.3.1"
        ),
        // Apple's Containerization (docs/containers.md): the Sessions
        // container's image store, ext4 unpacking and init filesystem, and,
        // from the container engine on, its VM. The Mac's alone
        // (libraries/visor_container, macOS only): nothing Linux builds
        // depends on it. Its vminit initfs is the same version's
        // (ContainerPins). It asks for swift-collections 1.2 or later, and
        // brings async-http-client and zstd.
        .package(url: "https://github.com/apple/containerization.git", exact: "0.57.0"),
        // build_tools (AttilaTheFun/build_tools): its `sign`, which CI's
        // signing job (tools/ci/sign_builds.sh, //tools/ci:sign) signs the
        // Apple apps with, stamping the build settings they were built
        // without (`sign apple --add-infoplist`, `--add-groups`: 0.7.0,
        // build_tools#18 and #20; 0.8.0 fills `$(AppIdentifierPrefix)` in them from
        // each app's profile, build_tools#22). It brings swift-subprocess.
        // 0.16.0: its `icons`, which puts Xcode's own images of the app icon
        // into a release's builds (build_tools#43; //tools/ci:icons).
        .package(url: "https://github.com/AttilaTheFun/build_tools.git", exact: "0.16.0"),
    ]
)
