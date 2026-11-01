[中文版本](README_CN.md)

# Wand

Turn your Apple Siri Remote into a controller for your Mac.

Wand is a macOS menu bar app that works with the Siri Remote you already own. Its touch surface moves the pointer and scrolls, and every button can be mapped to what you actually do on a Mac: keyboard shortcuts, held modifiers for dictation, typing a command, opening an app.

> **Experimental.** Wand relies on two private, reverse-engineered interfaces (the `MultitouchSupport` framework, loaded at run time, and HID-level event interception) that Apple can change at any time. Expect rough edges.

## Features

**Touch surface**
- One-finger glide moves the pointer; two-finger glide scrolls (speed in General)
- Tap to click — can be turned off, so that only a physical press clicks
- Center press is the mouse click, press-and-hold drags. It is fixed: it is the only click source
- Clicks on the edges of the touch surface nudge the pointer (distance in **General → Distance per Click**) or run any action you map to them
- Pinching with three or more fingers opens the panel

**Buttons**
- Every other button has a click and a double-click mapping
- Actions: Enter, Tab, Space, Esc, arrows, Page Up/Down, left/right modifiers, Fn, F1–F12, common shortcuts (⌘C, ⌘V, ⌘Z, ⌘W, ⌃C, ⇧⇥ …), mouse clicks, pointer moves — or **learn** any shortcut, including a lone modifier such as Right ⌘
- **Custom text** types any text or slash command, optionally followed by Space or Enter; line breaks as Return or Shift+Return
- **Open App** launches or switches to an app

**Tap, Hold and Repeat**
- Each mapping is a tap or a **hold**: the key stays down while you hold the remote's button — push-to-talk dictation with Right ⌘ or Fn, for example
- Arrow and page actions held down **repeat** at your keyboard's repeat rate
- A held click acts on press, so that key has no double-click

**The panel**
- Sidebar, a picture of your remote that scales to the window, and an inspector for the selected key; or a list view of every key
- Action picker with categories, search by name or purpose ("voice", "dictation") and full keyboard control
- English and Simplified Chinese, following the system language; light and dark mode

**Per-app profiles**
- Give an app its own mappings: a profile overrides single keys (click or double-click, with tap/hold and its data) and inherits everything else from Global
- It takes effect when the app is in front, from the very next press; with Wand's own panel in front, or an app without a profile, Global applies

**Volume buttons**
- **General → Remote Volume Buttons**: run their mappings (default; the Mac's volume is kept), or let them control the Mac's volume

**System**
- **Launch at Login** from the menu (macOS 11 and later; Wand must be in Applications)
- **Setup checklist** on first launch and from **Pairing & Setup…**: permissions, button / touch / battery (where the remote reports it) checks for the remote, and a pairing guide
- **Several remotes** at once: each is recognised on its own and listed. Only one touch surface moves the pointer at a time; the panel marks which one
- While Wand runs, the remote's media keys don't also reach macOS, Bluetooth volume changes from the remote are undone (unless the volume buttons control the Mac), and the system's Remote Control daemon is paused so Play doesn't open Music. Your keyboard's media keys, Magic Trackpad and mouse are not affected
- Only one Wand runs at a time; if a permission is revoked, the menu bar icon shows an orange dot

## Requirements

- macOS 11 Big Sur or later, Apple silicon or Intel (universal app)
- Siri Remote 1st generation (A1513 / A1962), 2nd generation (A2540) or 3rd generation (A2854), paired over Bluetooth

## Install

1. Download the notarized DMG from [Releases](https://github.com/wongsiufool/wand/releases) and drag **Wand.app** to Applications (or build from source, see below)
2. Launch Wand — a remote-shaped icon appears in the menu bar and the setup checklist opens
3. Grant the permissions the checklist asks for (**System Settings → Privacy & Security**):
   - **Accessibility** — to send keystrokes and move the pointer
   - **Input Monitoring** — to read the remote's buttons and intercept its media keys
4. Pair the Siri Remote over Bluetooth; the checklist's **Pairing Guide…** walks you through it
5. Open **Menu bar icon → Open Remote Panel…** to change mappings

A diagnostic log is written to `~/Library/Logs/Wand/wand.log` (private to your user, capped at 5 MB plus one rotated file). Per-event lines are off by default; turn them on with **Debug Logging** in the menu, or `defaults write com.wand.app debugLogging -bool true` to cover the launch itself.

## Building

```bash
./build.sh                # release build via SwiftPM: universal arm64 + x86_64 binary at ./Wand
./create_app_bundle.sh    # package + ad-hoc sign Wand.app
ALLOW_ADHOC=1 ./create_dmg.sh              # local development DMG: dist/Wand-<version>-adhoc.dmg
DEVID_TEST=1 ./create_dmg.sh               # test DMG: Developer ID signed, not notarized (permissions survive rebuilds)
NOTARY_PROFILE=<profile> ./create_dmg.sh   # release: Developer ID sign + notarize + staple
swift test                # unit tests (pure logic in Sources/WandCore)
```

The version is defined only in the `VERSION` file; `CFBundleVersion` is the commit count. `create_dmg.sh` always compiles from scratch in a temporary directory and checks the app inside the finished DMG (universal binary, hardened runtime, entitlements, version). A release requires a clean working tree, a Developer ID Application certificate and `NOTARY_PROFILE`, and fails instead of falling back to ad-hoc signing. Output goes to `dist/` together with a `.sha256` file and a build record (source commit, checksums). See the script header for notarization credential setup.

## Origins

Wand began life as **Mavrick** — this project's earlier name and the source of its core ideas: seizing the Siri Remote at the HID level, driving the cursor through the private multitouch interface, and mapping remote inputs to desktop actions.

Mavrick itself was a fork of [HyperVibe](https://github.com/machinarii/hypervibe) by [Jinsoo An](https://github.com/machinarii) (MIT License), which in turn was built on [Remotastic](https://github.com/lauschue/Remotastic) by [@lauschue](https://github.com/lauschue). Remotastic provided the foundational Siri-Remote HID handling, MultitouchSupport integration, and menu-bar scaffolding; HyperVibe extended it with configurable workflows, keyboard shortcuts, and gesture support.

## License

MIT — see [LICENSE](LICENSE).
