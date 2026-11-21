# Switcher

A fast, minimal app and window switcher for macOS, styled like the built-in Cmd-Tab.

| Shortcut | What it does |
|---|---|
| **⌥ Tab** | Switch apps: one icon per app, most recently used first. Picking an app brings forward its most recently used window. |
| **⌥ `** | Switch between the current app's windows, each shown with its title. |
| Tab / ⇧Tab, ← → | Move the selection while holding ⌥ |
| ↓ / ↑ (in ⌥ Tab) | Show the selected app's windows / back to the apps |
| Release ⌥, or Return | Switch to the selection |
| Mouse hover / click | Select / switch |
| Esc | Cancel |
| ⌘Q / ⌘H (while open, Command mode) | Quit / hide the selected app |
| ⌘W (while open, Command mode) | Close the selected window (⌘ `, or after ↓) |

**Shortcut key** (Settings): **Option** gives ⌥ Tab / ⌥ ` (default), and **Command** gives ⌘ Tab / ⌘ `, replacing the built-in switcher. Every ⌥ above becomes ⌘ in Command mode. Quit, hide and close from the panel are Command-mode only, as in native Cmd-Tab. In Command mode you can also turn on **Use the built-in macOS switcher for ⌘ Tab**: ⌘ Tab then opens the standard macOS app switcher and Switcher handles only ⌘ ` for windows.

- **Show windows from: Current Space** (default) lists only this Desktop's windows. **All Spaces** also lists windows on your other Desktops. Each one gets a small "Desktop 2"-style tag above its tile, and choosing it moves you to that Desktop. Change this in Settings.
- Apps with no open windows (e.g. Finder with no windows) are hidden unless you turn on **Also show apps with no open windows** in Settings; they then appear after the other apps, like the built-in switcher.
- App icons show their Dock badge (unread counts and the like), as in the built-in switcher.
- Minimized windows and hidden apps appear faded at the end.
- A quick ⌥ Tab tap switches straight to the previous app without showing the panel.

## Build and install

```sh
./build.sh            # builds build/Switcher.app
./build.sh --install  # also copies to /Applications and launches it
```

**Settings:** use the menu bar icon → Settings…, or open Switcher again from Spotlight. On a MacBook with a notch and a crowded menu bar, the icon can be hidden behind the notch, and Spotlight always works. You can also hide the icon yourself in Settings (or ⌘-drag it off the menu bar); open Switcher from Spotlight to get back to Settings.

On first launch, Switcher asks for **Accessibility** access (System Settings → Privacy & Security → Accessibility). That is the only permission it needs.

**Keeping the permission across rebuilds:** with no signing certificate, `build.sh` signs ad-hoc, and macOS treats every rebuild as a new app. Add your Apple ID once in Xcode → Settings → Accounts → Manage Certificates → **+ Apple Development**, and `build.sh` will use that certificate automatically.

## Debugging

```sh
build/Switcher.app/Contents/MacOS/Switcher --list                 # print what ⌥ Tab would show
build/Switcher.app/Contents/MacOS/Switcher --list --all-spaces    # same, including other Desktops
build/Switcher.app/Contents/MacOS/Switcher --list --windowless    # also list apps with no windows
build/Switcher.app/Contents/MacOS/Switcher --command --native-apps # ⌘Tab goes to macOS, Switcher keeps ⌘`
build/Switcher.app/Contents/MacOS/Switcher --hide-icon                       # start with the menu bar icon hidden
SWITCHER_DEBUG=1 build/Switcher.app/Contents/MacOS/Switcher        # log timings
SWITCHER_TEST_APPS=TextEdit,Xcode build/Switcher.app/Contents/MacOS/Switcher   # test mode: only these apps exist
SWITCHER_APPEARANCE=light build/Switcher.app/Contents/MacOS/Switcher   # force light/dark panel
```

## How it works

- **Hotkeys:** a `CGEventTap` on its own thread. Sequoia blocks Option-only `RegisterEventHotKey` shortcuts, so a tap is required.
- **Command mode:** the tap sits at the HID level, ahead of the system's own shortcut handling. Swallowing ⌘ Tab and ⌘ ` there means macOS never sees them, so the built-in switcher (symbolic hotkeys 1, 2 and 27) is **never disabled**. If Switcher quits or crashes, native ⌘ Tab works again immediately. In password fields (Secure Input), macOS hides keys from taps, so native ⌘ Tab is used there.
- **Window list:** kept in memory and updated by Accessibility notifications on a background thread. Pressing ⌥ Tab only reads memory, plus one public `CGWindowListCopyWindowInfo` call to filter to the current Space and order by recency (about 2 ms).
- **Focusing:** uses the private SkyLight calls that AltTab and yabai use, with `NSRunningApplication.activate` as a fallback.
- **All Spaces:** the Accessibility API only reports windows on the current Space. Windows elsewhere are found through the window server (`CGWindowListCopyWindowInfo` + `SLSCopySpacesForWindows`), and their Accessibility elements are recovered with `_AXUIElementCreateWithRemoteToken`, the same technique AltTab uses. This runs in the background, and each window is looked up only once. Order across Spaces is most-recently-focused first.
- **Private APIs:** `_AXUIElementGetWindow`, `_AXUIElementCreateWithRemoteToken`, `_SLPSSetFrontProcessWithOptions`, `SLPSPostEventRecordTo`, `GetProcessForPID`, `SLSCopySpacesForWindows`, `SLSCopyManagedDisplaySpaces`. They are looked up at runtime, and if a future macOS removes one, the app falls back instead of crashing.
- **App icon:** regenerate it with `swift scripts/make-icon.swift` (see the comments in that file).
