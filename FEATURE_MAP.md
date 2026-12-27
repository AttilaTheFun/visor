# Visor's feature map

What a person can reach in Visor, and how, drawn so that an
agent or a UI test can walk the same graph through Isomer's driver
protocol (isomer's `shared/wire/headless.proto`) on the iPhone and on
Android. Every screen below is a node; every arrow is the driver command
that takes it. The client is one SwiftUI tree, `VisorRootView`
(libraries/visor_ui), on every platform: Apple's SwiftUI on the iPhone,
iPad and Mac, Isomer's on Android and the web.

Visor Disk Utility (applications/visor_disk_utility), the Mac app that
creates the Sessions, Sources and Visor volumes and checks them, is a
separate app with a window of its own, outside that tree: it isn't mapped
here.

Visor.app shows this tree on iOS and on macOS alike (Logan, 24 Nov 2026:
there's no separate client app for the Mac). Settings' `settings-forget-everything`
(Forget Everything…) shows only where a host offers it
(VisorHost.forgetEverything), which none does today. In a browser alone
(VisorHost.inBrowser) Settings has `settings-keep-messages` and
`settings-remove-data`, and no voice models, and a sheet asks for a
computer's password each time the page opens.

How to read it:

- **Arrows** are driver commands: `tap <target>`, `type <target> <text>`,
  `set`, `select`, `longpress <target>` (a context menu, its items then
  the screen's buttons), `swipe <row> left|right` (a row's swipe actions),
  `back`, `dismiss`, `wait <text>`, `scene background|active` (leaving the
  app and coming back). A target is an
  accessibility identifier (written as is, e.g. `add-computer`) or a
  label (in quotes, e.g. `"Send"`; “curly” in the diagram).
- **Dotted arrows** are steps that happen by themselves (a question
  arriving), not commands.
- `‹id›`, `‹name›`, `‹option›`, `‹file›` stand for a session's id, a
  computer's name, an answer's label and an attachment's file name.
- Leaving any sheet is `dismiss` (or its Done/Cancel); leaving a pushed
  page, or the chat on a phone, is `back`.

```mermaid
flowchart TD
    Launch(["Launch"])
    Onboarding["Welcome to Visor<br/>(onboarding)"]
    SignIn["Sign in to Visor<br/>(account gate)"]
    Sessions["Sessions<br/>(computers and their sessions)"]
    Search["Search results"]
    Archived["Archived Sessions"]
    Project["Project settings"]
    Migrate["Migrate sheet"]
    AdminMove["Admin move<br/>(how long)"]
    AddComputer["Add Computer"]
    NewSession["New Session"]
    Restore["Restore a session<br/>(New Session's Restore)"]
    NewInContainer["New Session in the container<br/>(New Session, run in ‹computer›'s Container)"]
    Export["Export a session"]
    SuperCompact["Super Compact<br/>(ready to start)"]
    SCRunning["Super Compact running"]
    SCReview["Super Compact review<br/>(HANDOFF.md)"]
    SCEdit["Edit HANDOFF.md"]
    SCDone["Super Compact done<br/>(continued)"]
    Folder["Choose a folder"]
    Chat["Session chat"]
    Approval["Approval controls<br/>(in the chat)"]
    Question["Question sheet"]
    SignInCode["Sign-in code prompt"]
    Model["Model sheet"]
    AllModels["All Models"]
    Details["Session details<br/>(inspector)"]
    WorkingDir["Working Directory"]
    ToolCalls["Tool calls"]
    Preview["Attachment preview"]
    SubPage["Fork, Branch,<br/>Side Questions, Subagent"]
    Settings["Settings"]
    Computer["Computer settings"]
    ClaudeSignIn["Sign In to Claude<br/>(the Sessions container's credential)"]

    Launch -->|"no computer yet"| Onboarding
    Launch -->|"account not signed in"| SignIn
    Launch -->|"otherwise"| Sessions

    Onboarding -->|"tap add-computer"| AddComputer
    Onboarding -->|"tap settings"| Settings
    SignIn -->|"tap account-sign-in"| Sessions

    Sessions -->|"tap add-computer"| AddComputer
    Sessions -->|"type “Search sessions” ‹text›"| Search
    Sessions -->|"tap “New session”"| NewSession
    Sessions -->|"tap session-‹id›"| Chat
    Sessions -->|"tap archived-‹name›"| Archived
    Sessions -->|"tap settings"| Settings
    Sessions -->|"longpress session-‹id›, tap “Project Settings”"| Project
    Sessions -->|"longpress session-‹id›, tap “Pin” or “Unpin”"| Sessions
    Sessions -->|"longpress session-‹id›, tap “Migrate…”, tap ‹another computer›"| Migrate
    Sessions -->|"longpress session-‹id›, tap “Migrate…”, tap “‹computer›'s Container” (or, in it, “‹computer›”)"| Sessions
    Sessions -->|"longpress session-‹id›, tap “Migrate…”, tap “‹computer›'s Admin Container…”"| AdminMove
    AdminMove -->|"tap admin-stay-‹time› (or admin-move-cancel)"| Sessions
    Sessions -->|"longpress session-‹id›, tap “Export…”"| Export
    Export -->|"tap export-done"| Sessions
    Sessions -->|"longpress session-‹id›, tap “Super Compact…”"| SuperCompact
    SuperCompact -->|"tap super-compact-start"| SCRunning
    SCRunning -->|"tap super-compact-cancel"| SuperCompact
    SCRunning -.->|"the job runs to its end"| SCReview
    SCReview -->|"tap super-compact-edit"| SCEdit
    SCEdit -->|"type super-compact-editor ‹text›, tap super-compact-save"| SCReview
    SCReview -->|"tap super-compact-discard, “Discard”"| SuperCompact
    SCReview -->|"tap super-compact-cutover"| SCDone
    SCDone -->|"tap super-compact-open or super-compact-done"| Chat
    Chat -->|"tap continued-from or continued-as"| Chat
    Search -->|"tap session-‹id› or message-hit"| Chat
    Archived -->|"swipe archived-session-‹id› left, “Unarchive”"| Sessions

    AddComputer -->|"type host, type password, tap connect"| Sessions

    NewSession -->|"tap project"| Folder
    Folder -->|"tap choose-folder"| NewSession
    NewSession -->|"type first-message, tap start"| Chat
    NewSession -->|"select conversation “Restore”"| Restore
    NewSession -->|"select compose-place “‹computer›'s Container”"| NewInContainer
    NewInContainer -->|"select compose-place “‹computer›”"| NewSession
    NewInContainer -->|"tap start"| Chat
    NewInContainer -->|"tap start, refused: start-error"| NewInContainer
    Restore -->|"tap restore-‹id›, tap start"| Chat

    Chat -->|"tap session-title"| Details
    Details -->|"tap details-folder"| WorkingDir
    WorkingDir -->|"type folder-edit-path ‹folder›, tap folder-edit-move (or tap folder-edit-cancel; after warnings, tap folder-edit-done)"| Details
    Chat -->|"tap model (no approval waiting)"| Model
    Model -->|"tap all-models"| AllModels
    Chat -.->|"the agent asks for a tool"| Approval
    Approval -->|"tap allow or deny"| Chat
    Approval -->|"tap answer"| Question
    Chat -.->|"the agent asks a question"| Question
    Question -->|"tap approval-‹option›, tap question-send"| Chat
    Chat -.->|"the turn moves on: one line under the thread (Sending…, Thinking…, Responding…, Running ‹tool›, Waiting for ‹what›), then the reply's row as it syncs"| Chat
    Chat -.->|"the agent asks for Claude's sign-in"| SignInCode
    SignInCode -->|"tap sign-in-send or tap sign-in-cancel"| Chat
    Chat -->|"scene background, then active (the code still awaited)"| SignInCode
    Chat -->|"tap “Made N tool calls”"| ToolCalls
    Chat -->|"tap attachment-‹file›"| Preview
    Chat -->|"type /fork, /branch or /btw, tap “Send”"| SubPage
    SubPage -->|"back"| Chat

    Settings -->|"tap settings-computer-‹name›"| Computer
    Settings -->|"tap settings-add-computer"| AddComputer
    Computer -->|"tap container-sign-in"| ClaudeSignIn
    ClaudeSignIn -->|"type container-claude-name ‹name›, container-claude-token ‹token›, tap container-claude-save"| Computer
    ClaudeSignIn -->|"tap container-claude-save, refused: container-claude-error"| ClaudeSignIn
    Settings -->|"tap settings-done or settings-back"| Sessions
```

## Screens

How to tell where you are (`ls` lists a screen's texts and elements, and
any sheet or alert in `presented`), what's on it, and the fixture screen
that opens it directly (see "Driving it" below).

| Node | You're there when | Elements (identifier, or "label") | Fixture screen |
|---|---|---|---|
| Onboarding | text "Welcome to Visor" | `add-computer`, `settings` | `onboarding` |
| Sign in to Visor | text "Sign in to Visor" | `account-sign-in` | none: launch with the setting `account=fixture` and no `fixture` (the fixture skips the account) |
| Sessions | the navigation title "Sessions", and the rows "Snapshot Mac", "Offline sync" (`computer-‹name›` and `session-‹id›`); `add-computer` too, but on the iPhone on its side, or after an account's sign-in, it can be below the fold | `session-‹id›` (its `place-` — labelled "In the Sessions container" for one placed in its computer's container, "On macOS" on the Mac itself — `pinned-‹id›` ("Pinned"), `goal-‹id›` ("Goal: ‹goal›", while it works toward one) and `activity-‹id›` ("Waiting for your approval", a raised hand; "Asking you a question", a question; "Working", a spinner, while the agent thinks, writes or runs a tool call of its own; "Waiting", a clock, while it waits on anything else: a sign-in, a subagent, a monitor, work in the background) inside; a row is its title, those marks and its latest message's first lines, its markdown as the thread reads it (AgentUI's MarkdownPreview: bold, italic, code styled, a link by its words; headings, list items, quotes and code a line each without their marks: the fixture's widget reads "Laying out the medium widget in WidgetView."): what it waits on, its subagents and its sub-sessions are its chat's, and its folder its details', not the row's), `computer-‹name›`, `archived-‹name›`, `add-computer`, `settings`, "New session", the "Search sessions" field. The computers' sections are in their names' order, as Finder sorts names; in each, the pinned sessions first, then the rest, each by title, the same way (nothing that happens in a session moves its row). A row's context menu's "Pin" (to the top, among those pinned) or "Unpin", from a computer that keeps pins (0.73 or later; an older one's rows offer neither); its "Migrate…", an alert of the places it can go: "‹computer›" (back from its Sessions container), "‹computer›'s Container" (while the container takes sessions), then any other computer that migrates | `sessions` (the release notes pinned, over the chat), `machines` (the release notes in the container) |
| Search results | text "Messages" or `message-hit` | `message-hit`, `session-‹id›` | `search` (types "sync") |
| Archived Sessions | text "Archived Sessions" | `archived-session-‹id›` | none (the fixture has no archived sessions) |
| Project settings | the project's page, titled by its name: "Copy folder path" listed | "Rename in Visor…", "Copy folder path", "Archived Sessions (‹n›)", "Remove Project" | none: `longpress session-fixture-chat` on `sessions`, then tap "Project Settings" (not on the iPhone yet: see "Not wired yet") |
| Add Computer | a sheet; `host` and `connect` listed | `host`, `paste-code`, `password`, `authentication`, `connect`, `provider-‹id›` (several providers), `copy-ssh-key`, `show-key-qr` (an SSH address) | `connect` |
| New Session | a sheet; text "New Session" | `computer` (several computers), `compose-place` (where it runs, "‹computer›" or "‹computer›'s Container": only while the computer's Sessions container takes sessions, for a new conversation), `choice`, `project`, `project-chosen`, `conversation` (New, Resume, Restore), `resume-id`, `title`, `first-message`, `start-error`, `start` | `new-session`; `new-session-no-container` (the computer's Sessions container off: no `compose-place`) |
| New Session in the container | New Session's sheet with `compose-place-note` listed (`compose-place` on "‹computer›'s Container") | `compose-place`, `compose-model` ("Default" or one of Claude Code's models), `compose-effort` (the model's efforts, where it has them), `compose-place-note` ("Claude Code only…": no `project`, the agent fixed to Claude Code, its folder the server's, `<Sessions>/Claude/‹id›`), `title`, `start`, `start-error` (the computer's refusal; the sheet stays open) | none: `new-session`, then `select compose-place "Snapshot Mac's Container"`; `start` opens `fixture-container` ("Claude Code (container)"), its row's `place-fixture-container` "In the Sessions container". On `new-session-container-refused`, `start` is refused: "The Sessions container has no egress (its check failed): Check Again in Settings." |
| Restore a session | New Session's sheet with `import-archive` listed (`conversation` on Restore) | `restore-‹id›` (each imported or backed-up session; one still on the computer is disabled, "remove it first"), `import-archive` ("Import…": a session archive, `.visorsession`, from the system's file picker), `import-error`, `start` ("Restore"), `start-error` | `restore` (the fixture's computer keeps `fixture-imported`, "Field notes", imported from "Mini", and a backup of `fixture-chat`, which is here) |
| Export a session | a sheet; `export-progress`, `export-save` or `export-error` listed | `export-progress`, `export-save` ("Save…": the save panel, opened at once on the Mac), `export-share` ("Share…", the iPhone's share sheet), `export-said`, `export-error`, `export-done` | none: `longpress session-fixture-chat` on `sessions`, then tap "Export…" (the fixture's archive is "Offline sync-2026-11-20.visorsession") |
| Migrate's places | a sheet; `migrate-cancel` listed | `migrate-to-back`, `migrate-to-container`, `migrate-to-admin`, `migrate-to-out-of-admin`, `migrate-to-‹another computer›`, `migrate-cancel` | none: `longpress session-fixture-chat` on `sessions` or `sessions-admin`, then tap "Migrate…" |
| Admin move | a sheet; `admin-stay-hour` and `admin-stay-untilMovedOut` listed | `admin-stay-hour`, `admin-stay-eightHours`, `admin-stay-day`, `admin-stay-untilMovedOut`, `admin-move-cancel` | none: on `sessions-admin` (the sessions, on a computer with an admin container), `longpress session-fixture-chat`, tap "Migrate…", tap "Snapshot Mac's Admin Container…" |
| Super Compact | a sheet; `super-compact-start` listed ("Start", or "Carry On" after a failed job; "The last one was cancelled." or "The last handoff was discarded." under it) | `super-compact-start`, `super-compact-error`, `super-compact-done` ("Done") | none: `longpress session-fixture-chat` on `sessions`, then tap "Super Compact…" (Claude's sessions only) |
| Super Compact running | a sheet; `super-compact-progress` and `super-compact-cancel` listed | `super-compact-progress` (the phase: "Summarizing chunk n of N", the merge, "Writing HANDOFF.md"), `super-compact-cancel`, `super-compact-warnings`, `super-compact-done` | `super-compact-running` (the map at chunk 12 of 40, where it stays); a job started in the fixture runs to its end in about ten seconds |
| Super Compact review | a sheet; `super-compact-cutover`, `super-compact-edit` and `super-compact-discard` listed | `super-compact-secrets-note` ("This summary was written from the session's transcript. It may include secrets…"), `super-compact-warnings` (the check's), `super-compact-cutover` ("Start New Session"), `super-compact-edit`, `super-compact-discard` (then the alert's "Discard"), HANDOFF.md drawn as markdown ("Handoff: Offline sync" in the fixture) | `super-compact-review` |
| Edit HANDOFF.md | a sheet; `super-compact-editor` and `super-compact-save` listed | `super-compact-editor` (a text editor), `super-compact-save` ("Save"), `super-compact-edit-cancel` ("Cancel") | none: `super-compact-review`, then tap `super-compact-edit` |
| Super Compact done | a sheet; `super-compact-continued` listed ("Continued as “Offline sync (continued)”.") | `super-compact-continued`, `super-compact-open`, `super-compact-done` | `super-compact-done` (the chat carried on already: `fixture-chat` archived, `fixture-continued` "Offline sync (continued)" open behind the sheet). The chats show `continued-as` ("Continued as “…”", on the old session) and `continued-from` ("Continued from “…”", on the new), each opening the other |
| Choose a folder | text "Choose a folder" | `folder-path`, `choose-folder` | none |
| Session chat | `session-title` and "Send" listed (on the iPhone, with the composer empty, "Dictate" stands where "Send" is); in `commands` the iPhone shows the slash commands in a popover over the chat, and the driver lists only the popover | `session-title` ("Session Details"), `attach`, `model` and `goal` (not while an approval or question waits: Approval controls take their place), `loop`, `queued`, `unsent` (only after a send the computer didn't take: send it again or discard it), "Send", `busy-actions`, `dictate`, `copy-message`, `branch-message`, `share-message`, `attachment-‹file›`, `new-rows-pill`, `suggestion-/‹command›` | `chat` (its row in Sessions "Waiting for your approval"; on `question`, "Asking you a question"), `goal`, `earlier`, `calls` (a prompt and 1,500 tool calls after it, a page at a time), `commands`, `turn` (a turn going through its states, the line under the thread changing every second and a half: "Thinking…", "Responding…", "Running Bash: swift test --filter SyncTests", "Waiting for 2 subagents", "Responding…"; then the turn's end and, a second on, the reply's row, with none of its words before), `turn-tool`, `turn-subagents`, `turn-background` (the chat held waiting: on the tests, on two subagents, or between turns on a monitor, "Waiting on CI checks on PR #92"; in Sessions only its row's mark, `activity-fixture-chat` "Working" for the tests, "Waiting" for the others) |
| Approval controls | `allow` and `deny`, or `answer`, listed | `allow`, `deny`, `answer` | `chat` (a Bash approval is pending) |
| Question sheet | a sheet; `question-skip` listed (`question-send` enabled only once every question has an answer) | `approval-‹option›`, `question-own`, `question-skip` ("Skip"), `question-send` ("Send") | `question` |
| Sign-in code prompt | a sheet; text "Paste the code Claude showed after you signed in." or `sign-in-paste` listed | `sign-in-code` (the "Code from the sign-in page" field), `sign-in-paste` ("Paste"), `sign-in-send` ("Send", listed once a code is typed), `sign-in-cancel` ("Cancel") | `sign-in-code` opens the chat with its Claude Code waiting on a sign-in, under the "Sign In to Claude" alert: tap "Open Sign-In Page", and the prompt opens when Visor is back in front (where nothing says it left for the page, as headless, a second later). It opens again on each return while the code is awaited (`scene background`, then `scene active`), not once it's sent or the sign-in has ended. The code goes as the composer sends it, which still takes it ("Later", then type it there); the fixture's computer answers a code with the notice "Signed in to Claude again with the code ‹code›." |
| Model sheet | a sheet; `all-models` or `approval-Auto Approve` listed | `approval-Auto Approve`, `approval-Manually Approve`, `all-models`, `compact`, `model-note` (the session isn't on the model chosen: why) | `models`, `model-refused` (Sonnet chosen, refused, and Opus running) |
| All Models | `model-search` listed | `model-search` | none (`all-models` appears only for a long catalog; the fixture's catalogs are short) |
| Session details | text "About" | `details-title`, `details-notifications` (the session's notifications, a switch: `set details-notifications 0` mutes it on every device), `details-notify-turn`, `-goal`, `-failed`, `-permission`, `-question`, `-custom` (each kind, shown while it's on), `details-copy-resume`, `details-folder` ("Working Directory…": only for a session on its computer, not archived; never one in the Sessions container, which always runs from its own folder there), `stop-agent`, `start-agent`, `restart-agent`, `details-archive`, `details-end`, `details-done` (a phone's sheet) | `inspector`; `inspector-container` (the chat's session in the Sessions container: no `details-folder`) |
| Working Directory | a sheet with `folder-edit-path` and `folder-edit-move` | `folder-edit-path` (the folder, on the session's computer: one that exists there), `folder-edit-move`, `folder-edit-cancel`, `folder-edit-error` (what the computer refused the move for, in its words: mid-turn, not a full path, the folder it's in), `folder-edit-warnings` (a move that went ahead, and what didn't come along, such as the memory; then `folder-edit-done` in place of Cancel and Move) | none: `inspector`, then `tap details-folder` |
| Tool calls | text "Tool calls" | "Done" | none |
| Attachment preview | a sheet with "Done"; on the iPhone it is Quick Look, whose button is "close" | "Done" ("close" on the iPhone), "Share" | none (the `chat` fixture's two attachments are both labelled "Open the attachment": tap them by `attachment-‹file›`) |
| Fork, Branch, Side Questions, Subagent | its title: "Fork of …", "Branch of …", "Side Questions", or the subagent's description | the chat's | none |
| Settings | `settings-appearance` listed | `settings-computer-‹name›`, `settings-add-computer`, `settings-notifications` (this device's notifications, a switch), `settings-appearance`, `account-sign-out`, `settings-done` (a sheet) or `settings-back` (a pane) | `settings` (Mac's proof) |
| Computer settings | `share-log` or "Network paths" listed | `use-ssh`, `relay-toggle`, `back-up-sessions`, `show-qr`, `qr-code`, `copy-http-code`, `copy-https-code`, `copy-ssh-code`, `share-log`, `copy-ssh-key`, `show-key-qr`, `forget-device` (reached over SSH); its Sessions container's `container-claude-state` ("Claude sign-in": "Set" or "Not set", the credential's presence alone), `container-sign-in` ("Sign In to Claude…", "Add a Claude Account…" once there's one), each account's `container-claude-account-<name>` ("Active", "In reserve" or "In use", and "at its limit for …" or "refused by Claude"), `container-claude-use-<name>` ("Use This One", on one not active), `container-claude-remove-<name>` ("Remove"), `container-claude-failover` ("Switch Accounts at a Limit", with two or more); from a server before 0.73, `container-claude-sign-out` (while set) | none |
| Sign In to Claude | a sheet; `container-claude-token` and `container-claude-save` listed | `container-claude-token` (a secure field: the token `claude setup-token` printed), `container-claude-save` ("Save"), `container-claude-cancel` ("Cancel"), `container-claude-error` (the computer's refusal: one that isn't `sk-ant-oat…`; the sheet stays open) | none: `sessions`, tap `settings`, `settings-computer-Snapshot Mac`, then `container-sign-in`. The fixture's computer keeps no credential at first; one that begins `sk-ant-oat` is kept (the state "Set", never the token), anything else refused |

The fixture's canned data: one computer, "Snapshot Mac", with the sessions
`fixture-chat` ("Offline sync", Claude, a goal and a pending Bash
approval), `fixture-busy` ("Widget layout", Codex, mid-turn),
`fixture-docs` ("Release notes", a goal and a loop) and `fixture-api`
("Rate limits"). So `tap session-fixture-chat` opens a chat from the
`sessions` screen. Its computer gives a session the folder typed in
Working Directory (any full path), and refuses, as a server does, a path
not from the root, the folder it's in, and `fixture-busy`, mid-turn. To start a walk from the chat with the model pill
showing, use the `goal` fixture (the `chat` fixture has an approval
waiting).

## By size

The graph is the same everywhere; what a node is differs with the width:

- **Phone (compact: iPhone, an Android phone):** one column at a time.
  Sessions, the chat and a pushed page are a stack (`back` returns);
  Settings and Session details are sheets (`dismiss`, or their Done);
  search and "New session" sit in the bottom bar.
- **Regular (iPad, the Mac, a wide window):** the sessions list and the
  chat side by side; Settings and Session details are a pane beside them.
  Session details closes by tapping `session-title` again, Settings by
  tapping `settings` again; from a computer's page, `settings-back`
  returns to Settings. "New session" is in the toolbar (`new-session`).
  Android on its side (1080×2400 at 420 dpi, the proof's and the
  suite's emulator) is regular width too: the list sits beside the chat,
  and `back` from the chat has nothing to go back from.
- **Narrowest (320 points: an iPad app's narrowest in Stage Manager, the
  Mac window's least):** as a phone's, one column at a time headless
  (FeatureMapTests' Narrowest width). On the Mac the window goes down to
  320 with the sidebar hidden (620 while it shows: showing it widens a
  narrower window), and a detail column too narrow for the pane beside
  the content makes Settings and Session details sheets (NarrowWindow);
  the proof pictures the chat and Session details in a window 320 points
  wide (`chat-320`, `inspector-320`: `-visor.fixture.width 320`, which
  opens it with the sidebar hidden).
- **The Mac only:** the menu bar's Visor menu and this Mac's server's
  Settings window (password, network paths, push, the Sessions
  Container with its own `container-sign-in` and its CPUs and memory,
  `container-cpus` and `container-memory`, Where it runs with Start at
  Login: the server's API at its socket file, the server in the app's own
  process) are outside this graph:
  neither is part of `VisorRootView`. The window's File menu has
  **Export…** (the session on screen: Export a session) and **Import…**
  (Restore a session, its file picker open): the same nodes the session's
  menu and New Session's Restore reach, which the suite takes.

Outside the app: `visor://connect?code=…` adds a computer (the Add
Computer sheet's end state), `visor://sign-in?computer=…` opens that
computer's page in Settings, and opening a push notification opens its
session's chat. There is no link to a session, and the iPhone's widget
only opens the app.

## Driving it

The protocol is Isomer's `isomer.wire.Command` / `Answer`
(isomer `shared/wire/headless.proto`): `cmd` is one of `ls`, `info`,
`inspect`, `tap`, `type`, `set`, `select`, `swipe`, `longpress`, `back`,
`dismiss`, `scene`, `wait`, `quit`, and every answer carries the settled `Screen` (its
`texts`, its `elements` with `role`, `label`, `id`, `value`, and what's
`presented`). A `target` is matched, in order, as a screen name
(`button-3`), an element's `id` (its `accessibilityIdentifier`), a label
(the last exact match), then a label containing it. Identifiers are the
only exact, language-independent targets: prefer them; labels are
written above where there's no identifier.

The suite that walks this map is `//tests/feature_map_tests`
(`bazel test --config=headless //tests/feature_map_tests/...`, in a
Linux container, nothing drawn): every node is reached and checked as in
the table, and every solid arrow is taken, except where the fixture
hasn't what it needs (Archived Sessions, the Migrate sheet, All Models, a fork):
those, and the dotted ones, are disabled tests that say why. It drives the headless client,
`//applications/visor_headless` (`VisorRootView` on Isomer's headless
host, offline, its settings from the environment). docs/DEVELOPMENT.md,
"Driving the client", has the whole recipe.

From a shell, with Isomer's `iso` (`bazel build @isomer//xplat/iso`),
or from Swift with `HeadlessApp` (`@isomer//headless/isomer_headless`).
The headless client, serving the driver on a socket:

```sh
bazel build --config=headless //applications/visor_headless
root="$(bazel info execution_root)"
visor="$root/$(bazel cquery --config=headless --output=files //applications/visor_headless)"
env fixture=snapshot fixture.screen=sessions \
    ISO_DRIVE_LISTEN=unix:/tmp/visor.sock ISO_HEADLESS_PROTOCOL=serve "$visor" &
iso --url unix:/tmp/visor.sock ls
```

Then, against it or a headful build (`--config=drive`) attached to `iso hub`:

```sh
iso ls                                    # where am I?
iso tap "Offline sync"                    # Sessions → Session chat
iso wait "Message Claude Code"
iso tap session-title                     # → Session details
iso tap details-done                      # (a phone's sheet)
iso back                                  # → Sessions
iso tap settings                          # → Settings
```

Launching a headful build (`--config=drive`) into a fixture screen, with
the app dialling the driver's hub (`iso hub`, `ws://127.0.0.1:7710`):

- **Android** (emulator or the device lab's phone):
  `adb reverse tcp:7710 tcp:7710`, then
  `adb shell am start -n com.loganshire.visor/.MainActivity --es fixture snapshot --es fixture.screen chat -e ISO_DRIVER ws://127.0.0.1:7710 -e ISO_DRIVER_NAME android`.
  Every launch setting is an extra (`--es account fixture`,
  `--es fixture.appearance dark`, `--es fixture.orientation landscape`, …).
- **iPhone simulator:** the app reads its launch settings from its
  environment as `visor.<key>` (a bare `fixture` or `account` is left
  alone), so simctl's `SIMCTL_CHILD_` prefix passes them, as Isomer's
  `ios_launcher.sh` does:
  `env SIMCTL_CHILD_ISO_DRIVER=ws://127.0.0.1:7710 SIMCTL_CHILD_visor.fixture=snapshot SIMCTL_CHILD_visor.fixture.screen=chat xcrun simctl launch <udid> com.LoganShire.Visor`
  (`env`, because a shell won't take a name with a dot as an
  assignment); or as launch arguments, after the bundle id:
  `-visor.fixture snapshot -visor.fixture.screen chat`.

The launch settings are `fixture`, `fixture.screen`,
`fixture.appearance`, `fixture.orientation`, `fixture.go`, `account` and
`probe.open` (libraries/visor_services, `VisorLaunchSettings`); the
headless client takes the same list under the bare names, as
Android's extras do. The suite runs headful on the
iPhone and Android through Isomer's launchers
(`//tests/feature_map_tests:feature_map_headful_{ios,android,macos}_test`,
manual), and the iPhone's and Android's release proofs walk this map
through the driver (`//tests/feature_map_tests:feature_map_proof_‹platform›`).

## Not wired yet

What this map assumes that Visor doesn't do yet. (Isomer's driver lists
every identifier above, on Isomer's runtime and through its Apple driver
on the iPhone, and its `dismiss` closes Visor's sheets and Quick Look,
since isomer#228 and #231; the suite takes them all by identifier.)

- **What the iPhone lists is what is on its screen:** a control below the
  fold (the onboarding's `add-computer`, Computer settings' `relay-toggle`
  and `share-log`) isn't in `ls` until it is scrolled to, though `tap`
  finds it.
- **`back` in a sheet:** on Isomer, `back` on a page pushed inside a
  sheet (Settings → a computer's page) closes the whole sheet.
- **The system's file pickers:** Restore's `import-archive` (an open
  panel, Files, a file input) and Export's `export-save` (a save panel)
  ask the system where, and the driver has no command to answer either;
  the Mac's File menu likewise (no host draws a menu bar). Their tests are
  disabled; the server's export and import are SessionArchiveTests'.
- **Elements without an identifier:** the composer's text field, which
  lives in AgentUI (found by its "Message ‹Agent›…" placeholder).
- **Not in the fixture:** Archived Sessions (and so Unarchive), the Migrate
  sheet (a second computer that migrates; Migrate…'s own places, the
  computer and its Sessions container, are), All Models, a fork, a branch and a
  subagent can't be reached in fixture mode; their tests are disabled
  until it has them.
- **The rest of the tests don't use the driver yet:** the iPhone's and
  Android's proofs and the suite headful on both do, but the Mac's proof
  still opens each fixture screen with a fresh launch
  (tools/ci/proof_mac.sh), the iPhone's UI tests are XCUITest
  (tests/ios_probe), and Android's use UI Automator
  (tools/isomer/uitests/android_flow.py).

When a screen, a way between screens or an identifier above changes,
change this map with it.
