# Switcher: Progress & Roadmap

Last updated: 2026-11-19. This is the single place to pick work back up.

**Ground rule for all future work: no speed regressions.** Before and after every change, run the benchmarks in [Testing](#how-we-test) and compare them with the [baseline numbers](#performance-baseline).

---

## Next up (approved, not started)

Do them in this order. Each one is independent of the others.

### 1. Setting: show apps with no open windows
Like native Cmd-Tab, which lists Finder even when it has no window.

- **Setting:** Settings → under "Show windows from", a checkbox *"Also show apps with no open windows (like the built-in switcher)"*. Also add it to the menu bar menu. **Off by default.** Applies instantly, with no restart (every setting works this way today).
- **Scope:** ⌘Tab / ⌥Tab (app mode) only. ⌘` / ⌥` (window mode) is unchanged.
- **Placement:** after all apps that have windows, ordered by last activation (AltTab does the same). Full brightness, because they aren't minimized.
- **Selecting one:** activate the app with no window, same as native. Finder then shows its menu bar and the desktop.
- **⌘Q / ⌘H** (Command mode) work on these entries too.
- **Current Space mode:** an app whose windows are all on other Desktops counts as "no windows here" and appears in this group. Selecting it lets macOS move to that app's Desktop, as native does.
- **Exclude** Switcher itself and non-`.regular` apps (match the Dock).
- **Implementation notes:**
  - `SwitchItem` assumes a window (`windowID`, `element`). Allow an app-only item: no window ID, with the app's AX element. In `focus()`, an app-only item → `NSRunningApplication.activate()`.
  - Track `lastActivated[pid]` from `NSWorkspace.didActivateApplicationNotification` (in `SwitchController`) to order this group.
  - In `buildItems(mode: .apps)`: after the windowed apps, append each tracked app with no item yet.
- **Tests:**
  - Finder with no windows appears at the end; selecting it activates Finder.
  - TextEdit with its window closed appears, and ⌘Q from the panel quits it.
  - Combined with All Spaces, Current Space, Option mode and Command mode.
  - Toggling live.
  - Benchmarks unchanged.

### 2. ↓ in the app panel opens the selected app's windows
Makes app switching and window switching one gesture. Native does this with ↓ (App Exposé); DockDoor shows the highlighted app's windows.

- While the ⌘Tab / ⌥Tab panel is open: **↓** switches the panel in place to the *selected app's* windows, the same view as ⌘`. **↑** goes back to the app row with the same app selected. Releasing the modifier switches to the selected window.
- **Today ↓/↑ act as "next/previous"** in `HotkeyTap` (`Key.down`, `Key.up`). Change them to emit new events, e.g. `.drillDown` / `.drillUp`, and keep ←/→ and Tab for moving.
- **Controller:** store the app-level items, rebuild `items` as `windowList().filter { $0.pid == selectedPid }`, and call `view.prepare(…, style: .windows)` + `view.show()` (re-layout while visible). Remember the app selection so ↑ can restore it.
- **Decide when building:** should ` (backtick) while the app panel is open also drill down? Native Cmd-Tab uses ` to move backwards (we verified this). Recommendation: keep ` as "backwards" for familiarity, and use ↓ for drilling down.
- **Tests:**
  - ↓ / ↑ / release on an app with 2–3 windows, including a window on another Desktop in All Spaces mode.
  - Screenshots of both states.
  - Benchmarks unchanged.

### 3. Dock badges on icons
E.g. the red "1" on System Settings, as native Cmd-Tab and BetterCmdTab show.

- **Source:** the Dock's accessibility tree. Each Dock item (`AXDockItem`) exposes its badge text via the `AXStatusLabel` attribute. Read it on the AX background thread, never in the hotkey path.
- **Keeping it fresh:** refresh on app activation and on a slow timer (~2 s), or observe the Dock's AX notifications if they fire for badge changes (check when building). Cache `[bundleID: badgeText]`.
- **UI:** a red capsule at the icon's top-right, sized and placed like native. Measure it from a native ⌘Tab screenshot the same way we measured the panel.
- **Tests:**
  - The badge matches the Dock's badge for System Settings or Mail.
  - The badge disappears when cleared.
  - Benchmarks unchanged.

### 4. Cache Desktop names (small speed win)
After the Mac is idle, building the list took ~16 ms instead of ~4 ms. `PrivateAPI.spaceNames()` runs on every ⌘Tab in All Spaces mode.

- Compute it once at launch, then again on `NSWorkspace.activeSpaceDidChangeNotification` (and on screen-parameter changes). `windowList()` reads the cache.
- **Test:** the `[timing] built … items` log (with `SWITCHER_DEBUG=1`) after idle should drop to a few ms.

---

## Done so far

**Core**
- Swift / AppKit menu-bar app (`LSUIElement`), built with SwiftPM and `build.sh` (`--install` copies it to /Applications and launches it).
- Hotkeys come from a HID-level `CGEventTap` on its own thread. Sequoia blocks Option-only `RegisterEventHotKey`, so the tap is required.
- The window list is kept in memory by a background AX thread using AX observers. The hotkey path only reads memory, plus one public `CGWindowListCopyWindowInfo` call.
- Focusing uses the private SkyLight calls (`_SLPSSetFrontProcessWithOptions` + make-key-window event) plus `AXRaise`, with `NSRunningApplication.activate` as a fallback.
- Every private API is looked up at runtime with `dlsym`, and the app falls back if one is missing.

**Switcher behaviour**
- **App mode (⌘/⌥ Tab):** one icon per app, ordered most recent first. Selecting an app raises only its most recently used window (Pop!_OS behaviour).
- **Window mode (⌘/⌥ `):** the front app's windows, shown as icon + title, with the app name stripped from titles.
- **Keys:** Tab / ⇧Tab / arrows move the selection. Releasing the modifier or Return switches. Esc cancels. Hover selects and click switches. A quick tap switches straight to the previous app without showing the panel.
- **⌘Q / ⌘H / ⌘W** while the panel is open (Command mode only): quit or hide the selected app, or close the selected window.
- Minimized windows and hidden apps are shown faded at the end. Apps with no windows are hidden (see item 1 above to make this optional).

**Look**
- Horizontal panel measured from native Cmd-Tab on macOS 15: 128 pt icons, a 136 pt dark selection square, 133 pt pitch, ~20 pt panel radius.
- Follows light/dark mode.
- Shrinks to fit when there are many apps, and scrolls if still too many.

**Settings** (Settings window plus the menu bar menu; all apply instantly)
- **Shortcut key:** Option (⌥Tab / ⌥`, default) or Command (⌘Tab / ⌘`, replacing native).
- **Show windows from:** Current Space (default) or All Spaces. In All Spaces mode, windows on other Desktops get a "Desktop N" capsule tag above the tile, and selecting one moves to that Desktop.
- **Launch at login** (`SMAppService`).
- Settings also opens by launching Switcher again from Spotlight. This is needed on notched MacBooks, where the menu bar icon can be hidden behind the notch (confirmed on the user's MacBook).

**Polish**
- First-run welcome window that walks through the Accessibility permission and updates itself once it's granted.
- App icon (`scripts/make-icon.swift`), About panel, README.

---

## Key research findings (verified on this Mac, macOS 15.3)

- **Command mode never disables native Cmd-Tab.** The HID-level tap swallows ⌘Tab / ⌘` before macOS sees them (native symbolic hotkeys: 1 = ⌘Tab, 2 = ⌘⇧Tab, 27 = ⌘`). If Switcher quits or crashes, native works again immediately; this was verified by force-killing it. In password fields (Secure Input), taps are blind, so native ⌘Tab is used there.
- **The AX window list misses windows on other Spaces.** All Spaces mode finds them with `CGWindowListCopyWindowInfo(.optionAll)` + `SLSCopySpacesForWindows`, then recovers their AX elements with `_AXUIElementCreateWithRemoteToken` (the AltTab technique, ~15–40 ms per app, background only, each window looked up once).
- **Switching to another Desktop needs an AX raise and app activation.** SLPS with only a window ID makes the app frontmost but doesn't move Desktops. The move takes ~450 ms, mostly macOS's slide animation; Reduce Motion makes it faster.
- **Inside native Cmd-Tab, ` moves the selection backwards** (verified with screenshots).
- **"Automatically rearrange Spaces based on most recent use" is on** (macOS default), so Desktop numbers change as you use them. The tags follow Mission Control's current order.
- **Tailscale's window on Desktop 2 is a real window,** not junk, so the switcher is right to list it.

## Performance baseline

Measured with `scripts/dev-tools/bench.swift` on the external 1920×1080 display, with the benchmark warmed up first.

| Metric | Native Cmd-Tab | Switcher |
|---|---|---|
| Panel appears after ⌘Tab | ~170 ms | **~72 ms** (50 ms of this is a deliberate delay, so quick taps don't flash the panel) |
| Panel appears, first press after 45 s idle | ~185 ms | **~75 ms** |
| Quick tap: chosen window visibly on top | 57 ms | **55 ms** |
| Extra latency per typed key (tap overhead) | – | ~0.2 ms |
| Building the item list (debug log) | – | ~2–4 ms warm, ~16 ms after idle (→ item 4) |

Ruled out as causes of slowness: App Nap, and window-server surface reuse (prototype: no change).

## How we test

Build the tools once: `scripts/dev-tools/build-tools.sh` (output in `scripts/dev-tools/bin/`).

- **Run the dev build without re-granting permission:** run `build/Switcher.app/Contents/MacOS/Switcher` from Terminal, which uses Terminal's Accessibility permission. Stop the installed copy first (`pkill -x Switcher`), and relaunch it afterwards (`open /Applications/Switcher.app`).
- **Flags and environment variables:**
  - `--command` / `--option` force the shortcut key.
  - `--all-spaces` forces All Spaces.
  - `--list` prints the lists and exits.
  - `SWITCHER_DEBUG=1` logs timings.
  - `SWITCHER_APPEARANCE=light|dark` forces the panel appearance.
  - `SWITCHER_SHOW_SETTINGS=1` / `SWITCHER_SHOW_WELCOME=1` open those windows at launch.
- **`keypost`:** synthetic keys and mouse, e.g. `keypost cmd+ tab sleep:400 shot:/path.png esc cmd-` (steps: `opt± cmd± shift±`, `tab grave esc q h w ret left right`, `sleep:MS`, `shot:PATH`, `move:X,Y`, `click:X,Y`).
- **`bench`:**
  - `bench panel cmd Switcher 7` / `bench panel cmd Dock 7`: panel latency for ours vs native. The native Cmd-Tab panel is a Dock-owned layer-20 window.
  - `bench idlepanel cmd Switcher 45`: first press after 45 s idle.
  - `bench tapwin cmd "" 10`: focus change and visible window change.
  - `keylat 60 50`: per-keystroke latency (run with and without Switcher).
- **Spaces:**
  - `activespace`: current Space ID.
  - `goto.sh <spaceID> left|right`: Ctrl-arrow until there (the first synthetic Ctrl-arrow sometimes doesn't take).
  - `spaces`: Mission Control order.
  - `spacecheck`: AX vs window-server windows per app.
- **Other:**
  - `focustitle`: focused window.
  - `appstate <App>`: running / hidden.
  - `findwin`: Switcher's window frames.
  - `screens`: display points and scale.
  - `symhot`: system shortcut IDs.
- **Before testing:** check the display (`screens`), because the user moves between the MacBook screen (1280×832 pt @2x) and an external monitor (1920×1080 @1x), and screenshot crops depend on it.
- **After testing:** restore the user's saved settings (`defaults read local.switcher.app` before testing), close test windows, delete test files, and reinstall.

## Known issues / notes

- **Accessibility permission resets on every rebuild** because builds are signed ad-hoc. Fix once: Xcode → Settings → Accounts → add Apple ID → Manage Certificates → **+ Apple Development**. `build.sh` then signs with it automatically.
- **Not tested yet:** full-screen apps, multiple monitors at once, and the menu bar menu on screen (its icon was hidden behind the notch).
- **The user's current settings** (2026-11-19): Command mode, All Spaces on.
