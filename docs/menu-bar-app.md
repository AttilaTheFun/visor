# Visor on the Mac: a menu bar app, its window opened from the menu (design, 14 Dec 2026)

**The direction (14 Dec 2026):** Visor.app runs in the menu bar and shows its window only when the menu bar icon is
clicked and "Open Visor" chosen. It has no Dock icon and no window at launch; closing the window leaves it running;
it starts at login. Shireworks and Nimbus follow the same pattern: the shared part is Shireworks' docs/MENU_BAR.md
(shireworks#684), and Visor matches it.

## The pattern

- **The menu, in order:**
  1. Open Visor (⌘O)
  2. the app's own lines (this Mac's server: what is serving, the connection codes, the password, clients and sessions)
  3. —
  4. Report a Bug…
  5. Settings… (⌘,)
  6. Check for Updates, for an app that checks its own (Visor's updates come through Applications: it has none)
  7. Start at Login (a checkmark)
  8. —
  9. Quit Visor (⌘Q)
- **Start at Login:** the same name in the menu and in Settings. It's Visor's own launchd agent, registered with
  SMAppService, which also starts Visor again after a crash, never after Quit. On by default at the first launch;
  after that, the person's choice is kept.
- **The Dock icon** shows only while a window is open.
- **Closing:** closing the window, or ⌘Q in it, leaves Visor in the menu bar. Only the menu's Quit Visor quits.

| When | Visor now | From this design |
|---|---|---|
| (a) A launch by hand: the Finder, Spotlight, Launchpad | the window shows | **no window**: the menu bar item alone |
| A start by launchd: at login, after a crash | the menu bar alone | the same |
| (b) Opened again while it runs (`applicationShouldHandleReopen`, a second instance) | the window shows | the same, as Open Visor |
| (c) A first run that can't serve yet (no password) | the window, with Settings over it | **Settings alone**, once, at that launch |
| (d) A notification clicked, a `visor://` link | the window, at what it names | the same |
| An update's relaunch with the window open | the window again | the same: it comes back as it was |

## What changes in the code

- **(a) A launch by hand:**
  - `defaultLaunchBehavior` is `.suppressed`, except at an update's relaunch with the window open, which keeps its
    present marker (AppRelauncher, `AppAgentJob.presentMarker`).
  - A person's open that is handed to launchd no longer writes the marker.
  - `AppAgentJob.showsWindow(fromAgent: false, …)` is false.
- **(c) A first run:** `askForPasswordIfNeeded` is asked once the app has launched, rather than when the window first
  shows (SceneOpeners). With no password, Settings opens alone (AppDelegate.openSettings), and the window doesn't.
- **The menu:** VisorMenu and ServerMenu put their lines in the order above. Report a Bug… moves down beside Settings…,
  and Start at Login moves after Settings….
- **Tests:** AppAgentJobTests and AppRelaunchWatchTests are updated to match. The proof's macOS shot opens the window
  through its fixture, as it does now.
