# Visor on the Mac: a menu bar app, its window opened from the menu (design, 14 Dec 2026)

**The direction (14 Dec 2026):** Visor.app runs in the menu bar and shows its window only when the menu bar icon is
clicked and "Open Visor" chosen. It has no Dock icon and no window at launch; closing the window leaves it running;
it starts at login. Shireworks and Nimbus follow the same pattern, so the wording and behaviour match theirs.

## What Visor does already

Most of this has been true since 0.72.1 (docs/sandboxed.md, section 2):

- **No Dock icon:** Visor.app is an LSUIElement app. It has a Dock icon only while one of its windows is open, and
  none once the last one closes (AppDelegate.followWindows).
- **The menu:**
  - "Open Visor" (⌘O);
  - "Report a Bug…";
  - the server's items;
  - "Settings…";
  - "Start at Login";
  - "Quit Visor".
- **Closing leaves it running:** closing the window, or ⌘Q in the window, closes the windows and leaves Visor in the
  menu bar. Only "Quit Visor" in the menu quits.
- **Start at login:** Visor's own launchd agent starts it at login and again after a crash, never after Quit. The
  agent is registered with SMAppService. "Start at Login" is on by default and is a toggle in the menu and in
  Settings.
- **Launchd's starts:** a start at login, or after a crash, shows no window.

## What changes

| When | Now | From this design |
|---|---|---|
| A person opens Visor from the Finder, Spotlight or Launchpad, and it isn't running | the window shows | the menu bar alone |
| Opened again while it runs (the Finder, `open -a Visor`, a second instance) | the window shows | nothing more: Visor is already in the menu bar |
| The first run, with no password yet | the window, with Settings over it | the menu bar alone. The icon is the crossed-out eye, and the menu's first server item is "Set a password in Settings…" (as now) |
| A notification clicked, a `visor://` link | the window, at what it's about | the same: an explicit act that needs the window |
| An update's relaunch with the window open | the window again | the same: it isn't a launch to the person, and the window they had open comes back |

So the window opens only from:
- "Open Visor" and "Settings…" in the menu;
- a notification or a link;
- an update reopening the window that was open.

## In the code

- **The launch:** `defaultLaunchBehavior` becomes `.suppressed` at every launch except an update's relaunch with a
  window open. That relaunch keeps its present marker (AppRelauncher, `AppAgentJob.presentMarker`).
- **A person's open:** an open handed to launchd no longer writes the present marker, and
  `AppAgentJob.showsWindow(fromAgent: false, …)` is false.
- **A second instance:** it still ends at once, but asks the first for nothing.
  `applicationShouldHandleReopen` shows no window either. The `showWindow` distributed notification stays only for a
  `visor://` link that reached the second instance.
- **Asking for a password:** `askForPasswordIfNeeded` runs only when the window first shows, as now. A first run
  therefore opens nothing until "Open Visor" or "Settings…" is chosen.
- **Tests:** AppAgentJobTests and AppRelaunchWatchTests are updated to match. The proof's macOS shot opens the window
  through the fixture, as it does now.

## Open questions

- **First run:** should a fresh install's first launch show something, or keep to the menu bar? Opening Settings at a
  first launch with no password would be the one exception. This follows whatever Shireworks and Nimbus do.
- **Wording:** "Open Visor", "Start at Login" and "Quit Visor" change to Shireworks' names where those differ.
