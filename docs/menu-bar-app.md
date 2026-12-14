# Visor on the Mac: a menu bar app (design, 14 Dec 2026)

**The direction (14 Dec 2026):** Shireworks, Visor and Nimbus on the Mac are menu bar apps, alike. The shared pattern is
Shireworks' docs/MENU_BAR.md (shireworks#684). This is what it means for Visor.

## 1. Launch, the Dock and Quit

- **Launch:** no window opens at any launch, whether at login, after a crash or by hand, and no setup opens either.
  The window scene is `.defaultLaunchBehavior(.suppressed)` and isn't restored. The exception is an update's relaunch
  with the window open: the window comes back, as now (the launchd agent's present marker; never a second instance).
- **Reopen:** opening the running app again from the Finder, the Dock or Spotlight (`applicationShouldHandleReopen`, or
  a second instance) opens the main window. So do a notification and a `visor://` link, at what they name.
- **Hide Dock Icon** (Settings › General, on by default):
  - On: Visor is an accessory app while no window is open, and a regular one while a window is, as now.
  - Off: Visor is a regular app throughout.
  - `LSUIElement` stays YES, and the policy is set to `.regular` at launch when the setting is off, so no icon flashes.
- **Open at Login** (Settings › General): the name "Start at Login" changes to "Open at Login". It's Visor's launchd
  agent, registered with SMAppService, which also starts Visor again after a crash, never after Quit. It's on by
  default, as now, and after that the person's choice is kept.
- **Quit Visor** (⌘Q, in the menu and in the app menu) really quits. Today ⌘Q in the window only closes it; that
  override goes. Quitting stops Visor's server and so its native sessions' agents, as the menu's Quit does now.

## 2. The menu

A compact `MenuBarExtra`, its icon Visor's glyph as a template image (the eye, as now), in four sections:

| Section | Contents |
|---|---|
| (a) Status, disabled text | "Serving on port <its port>" (or why not: "Not serving: no password (Settings › Server)"), "[N] native sessions", "[N] admin container sessions", "[N] container sessions" |
| (b) Submenus | Containers › Set Up Containers… |
| (c) Windows | Open Visor (⌘O), Settings… (⌘,), Report a Bug… |
| (d) Quit | Quit Visor (⌘Q) |

Everything else leaves the menu, and what's still needed moves to Settings:
- the connection codes, the QR code, the password and the network paths;
- the clients and the sessions;
- the admin token, the signing keys and the server's controls.

## 3. Settings: one split-view window

As Nimbus' is, with its panes in the sidebar:

1. **General:** Hide Dock Icon and Open at Login.
2. **Server:** the password, the admin token, the network paths, and the server's state (an update waiting, its last
   error).
3. **Pairing:** the connection codes and the QR code, for adding this Mac to Visor on a phone or another Mac.
4. **Containers:** the Sessions container's and the admin container's settings, as today's sections, until §4 replaces
   them.
5. **Proxy & MCP Servers:** agent-proxy's entries (today's section).
6. **Notifications:** the devices and push (today's two sections).

## 4. Containers › Set Up Containers…

There's no initial setup. Set Up Containers… opens a window for the containers:
- **Without the Visor volume:** the window says it's required and how to make it, by hand or with Visor Disk Utility,
  which it opens.
- **With it:** a list of containers. Each container is an admin one or a regular one, any number of each, made or
  deleted there. Each is shown to the clients as a computer that agents run on.

Today Visor has exactly two containers, the Sessions one and the admin one. Each has fixed settings
(`ServerSettings.container`, `.adminContainer`) and a fixed relay lease (`visor-sessions`, `visor-admin`). Any number
of them changes the server's model:
- containers become named and listed, each with a kind and its own resources;
- each gets a lease of its own;
- agent-proxy's entries say which kinds they're for (`containers: ["sessions", "admin"]` already names kinds);
- each container is a computer to the clients.

That is a design of its own. It comes after §1–3, as a separate PR, and starts with what "a computer" is for a
container to the clients.

## Order

1. **§1 and §2:** the launch, the Dock and Hide Dock Icon, Open at Login, the menu, and Quit.
2. **§3:** Settings as a split view.
3. **§4:** the multi-container design, then its code.

Each is checked on a macOS VM:
- a launch shows only the menu bar item;
- Open Visor shows the window and a Dock icon;
- closing the window removes the Dock icon (or keeps it, with Hide Dock Icon off), and Visor still runs;
- reopening from the Finder shows the window;
- after logging out and in, Visor starts in the menu bar;
- Quit Visor quits.
