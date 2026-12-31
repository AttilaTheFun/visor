# Visor, for agents

Read README.md for the parts, docs/protocol.md for the wire format, and
docs/DEVELOPMENT.md for the setup, the architecture as built, the deploy
loop, probes, gotchas and open items. docs/isomer.md is blue Visor's (the
client on Isomer: the web, Android, the iPhone as WebAssembly): its apps,
its rules, and its local CI, end-to-end and snapshot harnesses
(tools/isomer).

## Changes

This repo is public. Every change to `main` goes through a pull request:
`main` is protected, direct pushes are rejected, and CI's required check
must pass on main's head before a pull request can merge.

CI is two jobs, each in one of Nimbus' containers that has every platform
(juicebox for macOS and iOS, Waydroid for Android, Chromium for the web).
Neither leases a machine, and nothing runs on GitHub's runners or after a
merge:

- `pr` (pr.yml), on every pull request: the rules, the Linux client and the
  Android app built, the Linux tests, the client's screens walked headless
  through Isomer's driver (FEATURE_MAP.md's `//tests/feature_map_tests`),
  and the iPhone and Mac apps and the Mac's tests built, not run.
- `release` (release.yml), by hand: `run: verify` for the Mac's tests, the
  web client in Chromium and the proof; `run: release` for those and the
  signed draft; `run: site` for the site, once a release is published.

What a container can't do yet is fixed in Juicebox or Nimbus, not moved to
another machine. docs/DEVELOPMENT.md, CI, has the details.

Run the tests that touch your change before you push. Keep each pull
request to one focused change, and say in it how the change was verified.

## Rules

CI's rules step (tools/check_rules.py, in the `pr` job) checks the ones that must hold:
signing material, the strict Swift copts, `nonisolated(unsafe)` and
`@unchecked Sendable`, Combine, networking in visor_client and visor_ui,
platform checks in the server library, scripts that lost their executable
mode, and attribution lines in a pull request's commits. A rule that matters
and can be checked goes there too.

- No attribution lines in commits.
- A script that starts with `#!` stays executable in git (100755): an edit on
  a mounted checkout can drop the mode, so check `git diff --cached --summary`.
- No Apple team ids, certificates, provisioning profiles or device UDIDs in
  the repository: the team comes from the builder's own `.bazelrc.user`
  (tools/signing), which is not checked in.
- Dependencies: BCR versions in MODULE.bazel; agent_ui and swift_sql by
  version in third_party/swift_packages/Package.swift + Package.resolved
  (re-resolve with `swift package resolve`, delete `.build`), swift_sql in
  the root Package.swift too (the SwiftPM server). Versions are
  `MAJOR.MINOR.BUILD` (from 0.38; no point releases), and the committed
  version is the next release's, exactly (from 0.81.1, as Isomer's): a
  new line's commit sets `x.y.1`, each further proposal on that line moves
  it on (`x.y.2`, …) in a small commit of its own, merged before its run,
  and a release builds what's committed, so its tag's MODULE.bazel says
  its version. Every place (MODULE.bazel, each app's Info.plist, Android's
  version_name and versionCode MAJOR×1,000,000 + MINOR×1,000 + BUILD, the
  web client's) is moved with `bazel run //tools/ci/bump_version --
  <version>` and checked with `-- --check` (the `pr` job runs it,
  and it fails once the committed version is published, naming the next
  line's `.1`, so the first change after a publish says so at once);
  a proposal of a version already released or tagged at another commit
  fails before anything is built (tools/ci/version_from_tags.sh). What
  makes each proposal's builds newer to Applications at the same version
  is their build number, the run's (GITHUB_RUN_NUMBER): CFBundleVersion,
  and Android's versionCode MAJOR×100,000,000 + MINOR×100,000 + run
  (stamp_android.sh), stamped in the checkout, never committed.
  A branch in development may pin a revision of something not yet
  released; a release may not: its job stops at its pins step
  (tools/released_pins.sh) until every pin is a released version.
- What the server keeps on disk (server.sqlite, each session's JSON,
  settings.json and the smaller files StateFormatTests lists) has a format,
  `StateFormat.current`, said in a release's builds.json for whoever puts an
  older build back: raise it in the same change as anything an older build
  would misread or refuse. A new optional field raises it too if passing over
  it or losing it would give anyone more access, or lose something the person
  set to protect data (an older build drops what it doesn't know when it next
  writes the file). StateFormatTests fails on a change to what it lists until
  its list is brought up to date.
- Every Swift target is built in the Swift 6 language mode with warnings
  as errors: `copts = STRICT_SWIFT` (tools/swift/defs.bzl), which a new
  target takes too. (It holds for Apple builds against Apple's SwiftUI;
  a build against Isomer's — the web, Android, Linux, or a
  compiled feature — compiles it by Isomer's rules.) No `nonisolated(unsafe)`, no `@unchecked Sendable`, no lock
  where an actor or the main actor is what is meant; shared state that
  truly is shared across threads sits in a `Mutex`. A callback the system
  makes on a queue of its own is built outside the main actor (a
  `nonisolated` function), or it traps when called.
- One public or internal type per file, named after it; only nested types
  (`Foo.Bar`) and `private`/`fileprivate` helpers share a file. What a
  large type does is split by topic into `Type+Topic.swift` extensions,
  and a long `switch` over routes or commands dispatches to one small
  method per case.
- Never use Combine; async/await only. The protocol encodes over its own
  `JSONValue` and the client reaches the host only through
  libraries/visor_services and an `AgentServer` — no Foundation
  networking or UserDefaults in visor_client or visor_ui, so the same code
  builds on Isomer (the web, Android) as it does on Apple's platforms.
- Visor depends on Isomer (from 0.37): isomer, and the rules_swift fork it
  needs, come from the project's Bazel registry by version. `//:swift_ui`
  defaults to isomer's label, which is Apple's own on Apple's platforms and
  Isomer's elsewhere (on Android the Swift SDK gives it to every target).
  Foundation needs no dependency: the platform's, or Isomer's Swift SDK's.
  A file that uses Foundation imports it, even where another module has
  loaded it.
- The server library (libraries/visor_server) has no conditional
  compilation and no platform checks: what differs between systems is a
  protocol in its `ServerPlatform`, implemented per system
  (libraries/visor_server_apple, …_posix, …_linux) and given
  by the binary that runs it. A new need of the system is a new member
  there, never an `#if os(…)`. The same holds for libraries/visor_system,
  below it (the tools, processes, folders and this computer the server and
  the agents' code share): its `SystemPlatform` is the part of
  `ServerPlatform` it needs, installed whenever `ServerPlatform.current`
  is set. And for libraries/visor_agent, between the two (the agents'
  processes, harnesses, transcripts and catalogs), which takes what it needs of the system from that
  `SystemPlatform` too.
- Apple-only SwiftUI (swipe actions, context menus, item sheets,
  SecureField) goes through libraries/visor_ui/Sources/Compat.swift.
  Views that touch the @MainActor models are marked @MainActor. AgentUI's
  look is the package's; do not copy views.
- Never send test turns into a real session: start a throwaway session
  over the protocol and end it.
- Verify a server restart by counting agent processes per session id:
  exactly one `claude --resume <id>` (or codex) per session id, parented to
  its `agent-wrapper` (a session leader of its own, which outlives the
  restart and redials the new launch's driver).
