# Switcher: Progress & Roadmap

Last updated: 2026-11-20. This is the single place to pick work back up.

**Ground rule for all future work: no speed regressions.** Before and after every change, run the benchmarks in [Testing](#how-we-test) and compare them with the [baseline numbers](#performance-baseline).

---

## Next up (approved)

Do them in this order. Each one is independent of the others. 

All four approved items are done (2026-11-19). On 2026-11-20: fixed Xcode disappearing from ⌘Tab (see below), added a test-only app allowlist, and ran a full end-to-end test pass (only test apps), including full-screen apps and the menu bar menu.

**Still open:** test with two monitors at once (needs the external monitor plugged in).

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
- **↓ in the app panel** shows the selected app's windows in place (same view as ⌘`, including Desktop tags); **↑** goes back to the app row with the same app selected; releasing the modifier switches to the selected window. In ⌘` mode ↓/↑ still move the selection. ⌘W works after ↓; closing an app's last window (or ⌘Q) goes back to the app row. ` inside the app panel still steps (kept for familiarity).
- **Dock badges** on app icons in the app row (e.g. "1" on System Settings), read from the Dock's AX tree (`AXStatusLabel` per Dock item, matched by bundle path) on a background queue at launch and at the start of every app-switcher session (~1 ms warm; the panel updates if a badge changed, normally before it appears). No timer, so no idle cost. Size, position and color measured from native: 50 pt circle on a 128 pt icon, flush with the icon's right edge, 3 pt above it, P3 (218, 73, 58); wider text becomes a capsule. Tested with a throwaway app setting 3 → 12 → none.
- **Desktop names are cached** and rebuilt on Space switches (again 1 s later, for macOS's automatic reordering), display changes, wake and the All Spaces toggle; an unknown Desktop triggers an immediate rebuild.
- **Which windows count:** standard windows, dialog windows (`AXDialog`, e.g. Xcode's Settings), and `AXUnknown` windows with a title and at least 100×100 pt (e.g. Xcode's Welcome window). Floating palettes and system alerts are excluded. Before 2026-11-20 only standard windows counted, so Xcode vanished from ⌘Tab when Settings (with the Apple ID sign-in sheet) was its only window. The other-Desktop search also requires `AXRole = AXWindow` for non-standard kinds, because parts of a window (toolbars) report the window's ID too.
- **Full-screen windows** are listed in All Spaces mode with a "Full Screen" tag; choosing one moves to that Space (tested).
- **⌘Q / ⌘H / ⌘W** while the panel is open (Command mode only): quit or hide the selected app, or close the selected window.
- Minimized windows and hidden apps are shown faded at the end.
- **Apps with no open windows** (setting, off by default; app mode only): listed after the apps with windows, most recently activated first (seeded at launch from the window server's stacking order), before the faded items. Choosing one activates the app, like native. In Current Space mode this includes apps whose windows are all on other Desktops; choosing one moves you there. ⌘Q / ⌘H work on them. Debug flag: `--windowless`.

**Look**
- Horizontal panel measured from native Cmd-Tab on macOS 15: 128 pt icons, a 136 pt dark selection square, 133 pt pitch, ~20 pt panel radius.
- Follows light/dark mode.
- Shrinks to fit when there are many apps, and scrolls if still too many.

**Settings** (Settings window plus the menu bar menu; all apply instantly)
- **Shortcut key:** Option (⌥Tab / ⌥`, default) or Command (⌘Tab / ⌘`, replacing native).
- **Use the built-in macOS switcher for ⌘Tab** (Command mode only, off by default; disabled in Option mode): the tap passes ⌘Tab through and Switcher keeps only ⌘`. While the native panel is up (from the passed ⌘Tab until ⌘ is released) the tap also passes ` through, because in the native panel ` moves the selection backwards and ours must not open on top. Debug flag: `--native-apps`.
- **Show windows from:** Current Space (default) or All Spaces. In All Spaces mode, windows on other Desktops get a "Desktop N" capsule tag above the tile, and selecting one moves to that Desktop.
- **Also show apps with no open windows** (checkbox; also "Include Apps with No Windows" in the menu).
- **Launch at login** (`SMAppService`).
- Settings also opens by launching Switcher again from Spotlight. This is needed on notched MacBooks, where the menu bar icon can be hidden behind the notch (confirmed on the user's MacBook).
- **Show Switcher in the menu bar** (setting, on by default; checkbox under "Menu bar & startup:"). Off hides the status item; Spotlight/Finder relaunch still opens Settings. The status item uses `.removalAllowed`, so ⌘-dragging the icon off the menu bar is mirrored into the setting via KVO on `isVisible`. Debug flag: `--hide-icon`.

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
| Building the item list (debug log) | – | ~2–4 ms warm; ~3 ms after idle since Desktop names are cached (was ~16 ms) |

Ruled out as causes of slowness: App Nap, and window-server surface reuse (prototype: no change).

## How we test

Build the tools once: `scripts/dev-tools/build-tools.sh` (output in `scripts/dev-tools/bin/`).

- **Run the dev build without re-granting permission:** run `build/Switcher.app/Contents/MacOS/Switcher` from Terminal, which uses Terminal's Accessibility permission. Stop the installed copy first (`pkill -x Switcher`), and relaunch it afterwards (`open /Applications/Switcher.app`).
- **Flags and environment variables:**
  - `--command` / `--option` force the shortcut key.
  - `--all-spaces` forces All Spaces.
  - `--native-apps` passes ⌘Tab to macOS (Command mode).
  - `--hide-icon` starts with the menu bar icon hidden.
  - `--list` prints the lists and exits.
  - `SWITCHER_DEBUG=1` logs timings.
  - `SWITCHER_TEST_APPS=TextEdit,Firefox,Xcode` (comma-separated app names): Switcher behaves as if no other apps exist. Always use it for UI tests; it guarantees tests can't reach the user's apps.
  - `SWITCHER_APPEARANCE=light|dark` forces the panel appearance.
  - `SWITCHER_SHOW_SETTINGS=1` / `SWITCHER_SHOW_WELCOME=1` open those windows at launch.
- **Test apps only:** run UI tests with `SWITCHER_TEST_APPS=TextEdit,Firefox,Xcode` (add Terminal only for benchmarks, which send nothing but ⌘Tab). For Firefox use a throwaway profile: `/Applications/Firefox.app/Contents/MacOS/firefox -no-remote -profile <scratch dir>`. Refresh the test copy without resetting permission: `swift build -c release --arch arm64`, copy the binary into `build/Switcher.app/Contents/MacOS/`, `codesign -f -s - build/Switcher.app` (no `build.sh`).
- **`axwins <App>`:** an app's AX windows (role, subrole, modal, sheets) next to its window-server windows. Use it when a window is missing from the switcher.
- **`keypost`:** synthetic keys and mouse, e.g. `keypost cmd+ tab sleep:400 shot:/path.png esc cmd-` (steps: `opt± cmd± shift±`, `tab grave esc q h w ret left right down up`, `sleep:MS`, `shot:PATH`, `move:X,Y`, `click:X,Y`).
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
- **Not tested yet:** multiple monitors at once. Full-screen apps and the menu bar menu were tested on 2026-11-20.
- **The user's current settings** (2026-11-19): Command mode, All Spaces on.
