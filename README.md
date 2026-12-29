# Macro Maker

A native macOS menu bar app that clicks, presses keys, clicks inside web pages, and records and replays macros.
Written in Swift and SwiftUI. Needs macOS 14 (Sonoma) or later, and runs natively on Apple Silicon and Intel.

![Macro Maker main window](docs/screenshot-main.png)

## Install (one line)

```bash
curl -fsSL https://raw.githubusercontent.com/godman4242/MacroMaker/master/scripts/install.sh | bash
```

Downloads the latest release, replaces `/Applications/Macro Maker.app`, and clears Gatekeeper's
quarantine flag so the app opens without the "cannot be opened" warning. Run the same command later
to upgrade in place. After the first launch, allow **Accessibility** and **Input Monitoring** when
macOS asks (see [First launch](#first-launch-permissions)).

Prefer clicking? Grab [`MacroMaker.zip`](https://github.com/godman4242/MacroMaker/releases/latest),
unzip, drag to Applications; on first open, right-click ▸ **Open**.

## What's new in 2.3.0

- **The app now tells you when a newer version exists.** At launch it asks GitHub for the
  latest release (once a day, ~1 s, nothing but the version number is sent) and shows a
  banner: *"Macro Maker 2.3.0 is available"* with **Update Now** — download, unpack,
  swap, relaunch — or **Download…** when the app isn't in `/Applications`.
  **Settings ▸ About** shows your version and has a **Check Now** button.
  (Copies from before 2.3.0 can't notify themselves — this is the first release with the check.)

## What's new in 2.2.0

- **Trusted input into a background browser tab.** Turn on **Web Target ▸ Send real clicks**
  or **Recorder ▸ Play into a tab** and Macro Maker drives one browser tab with *real*
  browser events (`isTrusted: true`) through the **Macro Maker Bridge** extension
  (`BrowserExtension/`, install once with Load unpacked). The tab does not need to be in
  front, and its animation loop keeps running — so a game in one tab can be clicked while
  you watch YouTube in another.
  Measured 2026-12-29 (Brave 159, macOS 26.7.3): a background tab received **111/111
  trusted clicks** while the video tab owned focus, and rendered 12 378 frames doing it.
- Why it needed a new route: the old Web Target injected JavaScript, and those events are
  `isTrusted: false` — games ignore them (measured: counted, not trusted). And a background
  tab is frozen (`visibilityState: hidden`, 0 animation frames); focus emulation unfreezes it
  without raising the tab.

## What's new in 2.0

- **Direct-app targeting:** clicks and keystrokes can go to one chosen app in the background — your cursor never moves and the app can be behind other windows.
- **Play into an app (v2.1.1):** a recorded macro can play straight into one app in the background — pick it under **Play into** in the Recorder. Clicks and keys reach that app while you use another; your cursor never moves.
- **Game route (v2.1):** for targets that ignore background clicks (games), one toggle switches delivery to real clicks — the cursor moves to the captured point, the game comes to the front, and the click lands there. See the table below.

### What background clicking can and cannot reach (measured 2026-09-20, macOS 26.5.2)

| Target | Background clicks (you keep using another app) |
|---|---|
| Normal Mac apps (AppKit) | ✅ Works — clicks, keys and typed text (macro **Play into** re-measured 2026-09-26) |
| Chrome / Brave / Edge / Electron apps (Discord, Slack, VS Code) | ✅ Works — needs the activation + primer sequence below |
| A background **browser tab** | ✅ Use **Web Target**: it runs JavaScript inside the tab, so no focus at all is needed |
| **Games** — Roblox, Unity, SDL, Metal/OpenGL surfaces | ❌ In the background: **impossible** (not a bug, not anti-cheat). ✅ With the game frontmost: switch on **"It's a game"** and every click is real |

Games read a click's position from the system cursor and only act on input while their app is
frontmost — both measured. A click posted to a backgrounded game is discarded with no error:
measured against Roblox, screenshots before and after were pixel-identical, and a posted run's
clicks landed wherever the live cursor happened to be. Every open-source project that does
background input excludes games for the same reason.

So games take the **real-input route**: with "It's a game — send real clicks that move the
cursor" on, the run brings the game to the front, then every click is posted at the HID tap like
hardware input — the cursor jumps to the captured point, the click happens there, and (with
"Move the cursor back after each click" on) the cursor jumps back. Each press holds for 15 ms —
games swallow faster ones — so delivery tops out at about 60 clicks per second no matter what
interval you set. The route is honest about focus, too: the game is raised once when the run
starts, and if it loses the frontmost spot mid-run the clicks are refused with a warning instead
of landing in whatever took its place — the run resumes counting when the game is frontmost
again, it never steals focus back. The captured spot must be
visible: a real click goes to whatever is topmost at the point, so covered spots are refused with
a warning instead of clicked blind. Keep your hands off the mouse while it runs, or switch on
"Pause when I use the mouse or keyboard".

⚠️ Auto-clicking can be against a game's rules. Roblox's enforcement on macOS is unknown in
2026 — there is no evidence of Byfron-style anti-cheat on this platform, but using this route in
a game is your own risk.

Chromium-class apps need two extra things, both measured — without either, the click is dropped
silently while the app is in the background:
1. `BackgroundPoster.activateWithoutRaise` once per run: makes the target *input-active* without
   raising its window or taking your frontmost app away.
2. Per click: a stamped `mouseMoved`, then an off-screen primer down/up at (-1, -1), then the real
   down/up. Skipping the primer on later clicks goes back to being dropped, so it runs every time.
   This puts a ~117 ms floor under a background click — about 8 clicks/second.
- **Humanize timing:** jitter the interval, speed, drifts and surprise pauses make automation look like a person.
- **Scheduled starts:** set a clock time and Macro Maker starts the feature then; it disarms itself after firing once.
- **Pause on real input:** your own clicks and keys pause the run ("Paused — you took over"), with optional auto-resume after N idle seconds.
- **Profiles:** save every feature's settings as a named profile and share them as `.macromakerprofile` files.
- **Macro Library:** keep recordings forever, star favorites, assign each its own hotkey, and edit steps right in the table — rename, re-time, move up/down, delete, insert waits of any duration, insert typed text, and fix a click's coordinates.
- **Macro chaining:** a step can run another library macro inline — chains resolve at play time, refuse loops and over-deep nesting before starting, and fail loud when a referenced macro was deleted.
- **Polish:** a sidebar layout, an always-on status line that says what's running, and a first-run onboarding sheet.

| Tab | What it does |
|---|---|
| **Auto Clicker** | Left, right or middle clicks every N ms, with optional jitter. Clicks at the cursor, a fixed point, inside a rectangle, or inside a chosen app in the background. Can burst clicks, hold a button down, stop after N clicks or a time limit — or repeat until you press the stop shortcut (F6). |
| **Key Presser** | Presses any key: letters, digits, `!@#$`, space, enter, tab, arrows, F1–F20, or combos like `cmd+shift+z`. **Auto press** repeats it on an interval; **hold down** keeps it pressed with key repeat. Can type into a chosen app in the background. |
| **Web Target** | Clicks an element in a Safari, Chrome or Brave tab, found by CSS selector, XPath or page coordinates. By default it runs JavaScript inside the tab (the tab can be in the background). Turn on **Send real clicks (trusted input)** to drive the tab through the Macro Maker Bridge extension with *real* browser events — required by canvas/WebGL games, which ignore synthetic ones. |
| **Macro Recorder** | Records mouse clicks, key presses, scrolling and cursor movement, replays them with the original timing (repeatable, looped, 0.25×–4× speed, humanized) — through your cursor, or **into one app in the background**. The built-in step editor renames, re-times, reorders and deletes steps, inserts waits, typed text and **Run Macro** steps (play another library macro at that point — chains refuse loops and nesting past 3, and a deleted reference stops the run with a warning), and edits a click's coordinates. Save/open as `.macromaker`, and keep them in the **Library** with a per-macro hotkey. |

Intended for UI automation and accessibility use. Use of autoclickers may violate the terms of some games and services.

Every feature has a **global keyboard shortcut**: a key combo that works while any app is in front. Everything can also be started from the **menu bar icon**.

### On phones

- **Android:** [Macro Maker for Android](https://github.com/godman4242/macro-maker-android) — a free auto-tapper with a floating panel (taps only: Android gives apps no way to press keys in other apps).
- **iPhone:** no app can tap inside other apps on iOS, so there is no iPhone version. Free options: iOS's built-in Switch Control **Recipes** (Settings → Accessibility → Switch Control), or iPhone Mirroring on a Mac with this app's "It's a game" mode (untested).

---

## Build

### Option A: no Xcode needed (Command Line Tools only)

```bash
xcode-select --install          # once, if `swift --version` doesn't work
./scripts/build-app.sh
open "build/Macro Maker.app"
```

This produces `build/Macro Maker.app`, a universal binary (Apple Silicon + Intel), plus `build/MacroMaker.zip` for sharing. The first build takes about 2 minutes.

### Option B: Xcode

```bash
brew install xcodegen           # once
xcodegen generate               # (re)creates MacroMaker.xcodeproj from project.yml
xcodebuild -scheme MacroMaker -configuration Release -derivedDataPath build/xcode build
open "build/xcode/Build/Products/Release/MacroMaker.app"
```

You can also just `open MacroMaker.xcodeproj` and press ⌘R. `project.yml` is the source of truth for the project: after adding or removing files, run `xcodegen generate` again.

### Tests

```bash
./scripts/test.sh               # or ⌘U in Xcode
```

The tests cover:

- the key parser
- the `.macromaker` file format (a pinned version-1 sample must keep opening)
- recording clean-up
- click timing
- the JavaScript that gets injected, run against a fake page in JavaScriptCore (the JavaScript engine built into macOS)
- the AppleScript bridge

---

## First launch: permissions

macOS blocks apps from controlling your computer until you allow them. Macro Maker shows a banner and has buttons that open the right Settings page for each permission.

| Permission | Needed for | Where |
|---|---|---|
| **Accessibility** | Clicking and pressing keys (all tabs except Web Target) | System Settings ▸ Privacy & Security ▸ Accessibility |
| **Input Monitoring** | Recording macros | System Settings ▸ Privacy & Security ▸ Input Monitoring |
| **Automation** | Web Target (macOS asks the first time it controls a browser) | System Settings ▸ Privacy & Security ▸ Automation |

**Web Target also needs a one-time browser setting:**

- **Safari:** Settings ▸ Advanced ▸ tick *Show features for web developers* (older Safari: *Show Develop menu in menu bar*). Then Develop ▸ Developer Settings… ▸ *Allow JavaScript from Apple Events* (older Safari: the item is directly in the Develop menu).
- **Chrome / Brave:** View ▸ Developer ▸ *Allow JavaScript from Apple Events*.

> **Rebuilt the app and a permission stopped working even though its switch is on?**
> macOS ties each permission to one exact build of the app. Unsigned builds count as a new app after every rebuild.
> Fix: select Macro Maker in that list, remove it with **−**, then add it again (or relaunch and allow again).
> Signing with a real certificate (see Distribution) makes permissions survive rebuilds.

---

## Using it

- **Start buttons count down 3 seconds** before starting, so you can move the cursor or switch to the target app. **Shortcuts start instantly.**
- Default shortcuts (change them in Settings or on each tab):

  | Action | Shortcut |
  |---|---|
  | Auto Clicker start/stop | ⌃⌥C |
  | Key Presser start/stop | ⌃⌥K |
  | Web Target start/stop | ⌃⌥W |
  | Record start/stop | ⌃⌥R |
  | Playback start/stop | ⌃⌥P |
  | **Stop everything** | ⌃⌥S |
  | Stop the current run | F6 |

- **"Until the stop shortcut"** on the Auto Clicker and the Recorder's playback options makes a run repeat indefinitely and end the moment you press **F6** (change it in Settings ▸ Keyboard shortcuts) — the run ignores its click/time/repeat limits, because the stop shortcut *is* the stop condition.

- **Fixed point:** click *Pick with Cursor…* and hover over the target for 3 seconds. Coordinates are screen points measured from the top-left corner of the main display.
- **Finding a CSS selector:** in the browser, right-click the element ▸ Inspect. Then right-click the highlighted code ▸ Copy ▸ *Copy selector* (Chrome, Brave) or *Selector Path* (Safari).
- **Recording:** clicks, typing, scrolling and cursor movement inside Macro Maker's own windows are not recorded. The shortcut you use to start and stop recording is trimmed out automatically. Cursor moves are thinned to at most one per 100 ms — only the last move before a click matters, not every pixel — and scrolling records each wheel notch.
- **Run Macro steps (chaining):** right-click any step in the table ▸ *Insert Run Macro…* to play another library macro at that point. The referenced macro is resolved at play time, so renaming or re-editing it keeps the chain working. A chain can't repeat a macro and can't nest more than 3 deep — both are refused before playback starts, with the reason shown on the tab; a chain step whose macro was deleted stops the run with a warning naming it, never a silent skip.
- **Follow the window:** every recorded click captures the app that owns the window it was clicked in, and that window's position. With **Follow the window** on (default), replay moves each click (press and release together) by how far that window has moved, so a macro recorded on a window in one place keeps working after you move it. Turn it off for exact recorded screen positions. If the app or its window is gone at replay, the run stops with a warning instead of clicking wherever the old coordinates now point. Recordings made before this feature (and clicks whose window couldn't be identified) simply replay at their recorded positions.
- **Play into (background macros):** in the Recorder, set **Play into** to an app and press Play — there's no countdown, and every click and key goes straight into that app's window while you keep working (or playing) in another. Scrolls and cursor moves are skipped, because the cursor stays yours. Before its first click into each of its windows, the app gets a focus nudge (browser-type apps need it to accept clicks), so the app you're using may lose focus for a moment — a game in front may pause once. Roblox is refused up front: it ignores input unless it's the front app (measured), so play Roblox macros normally, with Roblox in front. To run a macro on a **browser game while you use other tabs**, drag that game's tab out into its own window and play into the browser.
- **Dock icon:** hidden by default; Macro Maker lives in the menu bar. Turn the Dock icon on in Settings.
- Your last recording is kept automatically in `~/Library/Application Support/Macro Maker/`.

### `.macromaker` file format (version 2)

```json
{ "format": "macromaker", "version": 2, "name": "Login", "createdAt": "2026-09-16T10:00:00Z",
  "events": [
    { "t": 0,    "type": "mouseDown", "button": "left", "x": 512, "y": 384, "clickCount": 1, "flags": 256 },
    { "t": 0.08, "type": "mouseUp",   "button": "left", "x": 512, "y": 384, "clickCount": 1, "flags": 256 },
    { "t": 1.5,  "type": "keyDown",   "keyCode": 0, "repeat": false, "flags": 256 },
    { "t": 1.6,  "type": "keyUp",     "keyCode": 0, "flags": 256 },
    { "t": 2.0,  "type": "scroll",    "x": 512, "y": 384, "dx": 0, "dy": -24, "flags": 256 },
    { "t": 2.1,  "type": "move",      "x": 600, "y": 400, "flags": 256 },
    { "t": 2.2,  "type": "runMacro",  "macro": "1D5E2B47-…", "flags": 0 } ] }
```

The fields:

- `t`: seconds from the first event
- `x`, `y`: screen points from the top-left of the main display
- `keyCode`: macOS virtual key code (the number macOS assigns to each physical key)
- `flags`: which modifier keys were held (raw `CGEventFlags` value)
- `dx`, `dy` *(since 2.1)*: one scroll-wheel notch's pixel deltas — `dy` is vertical (negative = down), `dx` horizontal
- `macro` *(since 2.1)*: the library id of the macro a `runMacro` step plays inline at that point. Resolved at play time; a file with a `runMacro` step but no `macro` id fails to open (a step that references nothing is corrupt, not blank).
- `app`, `wx`, `wy` *(since 2.1)*: optional — the app (bundle id) and window origin a mouse step was clicked in, so "Follow the window" can translate the point at replay. Older files without them replay at the recorded positions; a non-finite `wx`/`wy` is dropped at open.
- `text` *(since 2.0)*: optional — when the step editor inserts typed text, the key events carry the character here and are played as Unicode input. v1-era readers ignore this field and load the file fine.

Version 1 files (no `scroll`/`move` steps) keep opening unchanged; Macro Maker 2.0 and older won't open files saved with version 2's new step kinds.

Profiles are separate `.macromakerprofile` files (plain JSON of every feature's settings); the library keeps its files in `~/Library/Application Support/Macro Maker/Macros/` with an index in the app's preferences.

---

## Distribution

| Goal | What to do |
|---|---|
| Install on **any Mac** (end users) | `curl -fsSL https://raw.githubusercontent.com/godman4242/MacroMaker/master/scripts/install.sh | bash` — see [Install](#install-one-line). |
| Run on **your own Mac** (from source) | `./scripts/build-app.sh`, then drag `build/Macro Maker.app` to `/Applications`. |
| Give to **a friend, unsigned** | Send `build/MacroMaker.zip`, or just point them at the install command above. macOS will block an unquarantined-zip-at-first ("can't be opened"): they go to System Settings ▸ Privacy & Security ▸ **Open Anyway**, or run `xattr -dr com.apple.quarantine "/Applications/Macro Maker.app"` — the installer does the `xattr` step for them. |
| Distribute **properly** (no warnings) | Needs an [Apple Developer Program](https://developer.apple.com/programs/) membership ($99/year) and a *Developer ID Application* certificate. Then sign and notarize (upload to Apple's automated malware scan) with the commands below. |

```bash
# once: save notarization credentials (use an app-specific password from appleid.apple.com)
xcrun notarytool store-credentials macro-maker --apple-id YOU@EXAMPLE.COM --team-id TEAMID

SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build-app.sh
xcrun notarytool submit build/MacroMaker.zip --keychain-profile macro-maker --wait
xcrun stapler staple "build/Macro Maker.app"
ditto -c -k --keepParent "build/Macro Maker.app" build/MacroMaker.zip   # re-zip the stapled app
```

For an Xcode build, set `CODE_SIGN_IDENTITY` and `DEVELOPMENT_TEAM` in `project.yml` instead.

---

## Project structure

```
Sources/MacroMaker/
  App/         Entry point, app delegate, shared AppModel, window management
  Models/      Settings, Macro + file format, key/modifier/hotkey types
  Services/    Event posting, hotkeys, permissions, the four features, AppleScript bridge, file I/O
  Views/       SwiftUI tabs, menu bar panel, settings, reusable components
  Utilities/   Key parsing, keyboard layout lookup, timing, worker thread, recording clean-up, JS builder
Tests/MacroMakerTests/   Unit tests (Swift Testing)
Support/       Info.plist, entitlements, app icon
scripts/       build-app.sh, test.sh, make-icon.swift
project.yml    XcodeGen spec  →  MacroMaker.xcodeproj
Package.swift  SwiftPM manifest (build without Xcode)
```

How the main pieces work:

- **Clicks and key presses** use `CGEvent` (the macOS API for creating mouse and keyboard events). They run on a dedicated high-priority thread with drift-free timing, and pressing Stop wakes that thread immediately. Every stop path (Stop, limits, Stop Everything, quitting the app) releases any key or button that is still held down.
- **Key presser** looks up characters in your *current* keyboard layout, so `!` or `@` presses the right key on US, AZERTY, Dvorak and other layouts. Characters that aren't on your layout are typed as text instead.
- **Global shortcuts** use Carbon `RegisterEventHotKey`. It needs no permission and works while any app is in front.
- **Web Target** compiles one AppleScript per browser once. Each click calls a handler with the selector and JavaScript passed as parameters, so no escaping is needed. The script runs on the main thread because `NSAppleScript` isn't thread-safe. The injected JavaScript fires `pointerdown → mousedown → pointerup → mouseup → click` on the element.
- **Recorder** uses a listen-only event tap: it watches input without being able to block it.

## Limitations

- **Web Target** clicks are synthetic JavaScript events (`isTrusted = false`), and a few sites ignore those. It clicks in the top-level page only, not inside iframes. Safari, Google Chrome and Brave are supported.
- **Recorder** captures clicks, key presses, scrolling and (throttled) cursor movement. A drag is replayed as press, the recorded moves, then release.
- Replayed clicks land at the recorded screen positions unless the step carries a window anchor and **Follow the window** is on — then they follow the window's current position. A different display arrangement with no anchor still changes where they land.
- Rebuilding an unsigned app resets its permissions (see *First launch*).

## License

[MIT](LICENSE) © 2026 Kheshav
