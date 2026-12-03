<p align="center">
  <img src="docs/og.png" alt="SnapBar: find any screenshot by what's in it, hide what shouldn't be seen" width="720">
</p>

# SnapBar

snapbar is a screenshot and screen recording app for the mac menu bar. it reads each capture once, on your mac. so you can find any screenshot later by the words in it, and black out the emails, keys and card numbers it spots before you share.

it's plain swift, no third-party dependencies, and the app is about 2 MB.

[website](https://ivanegerev.github.io/snapbar/) ·
[download the latest release](https://github.com/ivanegerev/snapbar/releases/latest)

runs on macOS 13 Ventura or later, Apple silicon and Intel. the build isn't notarized yet, so macOS blocks the first launch. on macOS 15 or later, open it once and click Done, then click Open Anyway in System Settings › Privacy & Security. on macOS 13–14, right-click SnapBar.app and choose Open.

## what it does

after a capture the image goes to the clipboard and a thumbnail shows up in the corner. hotkey, drag, ⌘V. the editor only opens if you click the thumbnail (or pick Open editor in Settings).

free:

- capture an area, a window or the whole screen, with the native crosshair, optional window shadow and pointer, and a self-timer
- record an area or the whole screen, with mic audio and click highlights. the menu bar icon turns into a red timer while recording
- a floating thumbnail after every capture. up to 3 stack in the corner. click to edit, drag it into any app, or use Edit, Pin, Copy, Share and Move to Trash right on it
- a private-info check on every new capture. it looks for email addresses, API keys and tokens, and card numbers (phone numbers if you turn them on). one click on Redact draws solid black bars into the pixels. it can miss things, so look before you share
- a markup editor with a real toolbar and one-key tools: arrow, rectangle, text, highlight, redact, numbered steps, crop, plus line, ellipse and draw. move, resize, recolour or delete anything you drew, with undo and redo. Return is Done
- a clip editor that trims like QuickTime and exports movies
- Copy Text from Screen, which also reads QR codes. links never open on their own
- a screen color picker that copies the hex value
- the Captures window: every capture, grouped by day, with Quick Look, full keyboard control and drag-out
- every global shortcut can be rebound in Settings

pro:

- search every capture by the words in it and the app it came from
- pin a screenshot above other windows
- beautify: backdrop, padding, rounded corners
- pixelate faces and pictures (use Redact for text)
- export clips as GIFs
- redact private info automatically when you copy

pro is $19.99 once, and it includes every 2.x update. no account, the key works offline. the 7-day trial of everything starts with your first capture. keys from snapbar 1 keep working.

captures get read from day one for everyone, so search covers all of them the moment you buy. only the search itself is pro.

## shortcuts

all of these use Control+Shift so they sit next to the system's ⇧⌘3/4/5 without clashing. you can change any of them in Settings › Shortcuts.

| shortcut | action |
|--------|--------|
| ⌃⇧4 | Capture Area |
| ⌃⇧6 | Capture Window |
| ⌃⇧3 | Capture Screen |
| ⌃⇧5 | Record Area (press again to stop) |
| ⌃⌥⇧5 | Record Entire Screen |
| ⌃⇧2 | Copy Text from Screen (QR codes too) |
| ⌃⇧C | Pick Color from Screen |
| ⌃⇧E | Edit Last Capture |
| ⌃⇧P | Pin Last Capture (pro) |
| ⌃⇧H | Search Captures |

## how it works

the capture itself goes to `/usr/sbin/screencapture`, the same tool behind ⇧⌘5. that gets me Apple's own selection UI, correct Retina and HDR handling, and the system recording pipeline without rebuilding any of it on ScreenCaptureKit. the app owns everything around the capture: naming and saving files, the clipboard, thumbnails, the index, editing and hotkeys.

the index is the one new big piece in 2.0:

- after each capture is saved, Vision reads its text (`VNRecognizeTextRequest`, accurate, language auto-detect) and snapbar notes which app you were in. that one read feeds both search and the private-info check
- it runs off the main thread at utility priority, one file at a time, and never holds up the clipboard or the thumbnail. older captures get backfilled newest first, and backfill pauses in Low Power Mode
- it lives in `~/Library/Application Support/SnapBar/index.json` (folder 0700, file 0600). anything the check flags is masked with "•" before it's stored, so the index never holds a detected secret
- you can turn the index or the check off, or clear the index, in Settings › Privacy & Index

some other decisions:

- global hotkeys go through the Carbon hotkey API, so snapbar never asks for Accessibility. it needs Screen Recording, plus Microphone only if you record audio
- AppKit runs the menu bar item as an agent app. while an editor, Captures or Settings window is open it gets a Dock icon and shows up in ⌘Tab, then goes back to menu-bar-only when they close
- new installs save to Pictures › SnapBar. installs from 1.x keep their folder. you can pick any folder in Settings
- licensing works offline. keys are Ed25519-signed and `LicenseManager.swift` checks them with the public key, no phoning home
- the only network request the app makes is a daily check of the GitHub releases API for a newer version, and Settings can turn it off

## store

the site sells pro through a Stripe Payment Link. after checkout Stripe sends the buyer to `docs/thanks.html`, which gets a key from a Cloudflare Worker (`store/worker.js`). the worker asks Stripe whether the session was actually paid and derives the key from the session id, so there's no database to run.

checkout isn't switched on yet. until it is, the buy page offers the trial and a key by email, and the app hides its Buy button (`LicenseManager.checkoutLive = false`). setup steps and status are in [store/README.md](store/README.md).

## building

needs Xcode on macOS 13 or later. the Command Line Tools alone are enough for `swift build`, but not for the universal (arm64 + x86_64) release build.

```sh
scripts/build-app.sh    # universal release build, signed into dist/SnapBar.app and zipped to dist/SnapBar.zip
open dist/SnapBar.app
```

right now the script signs with my self-signed "SnapBar Dev Signing" identity and stops if it's missing. without it, run `ALLOW_ADHOC=1 scripts/build-app.sh` for an ad-hoc build that's only for your own mac.

for quick iteration, `swift build && .build/debug/SnapBar` works, though launch at login only works from the real app bundle. `swift test` runs the tests.

### notarization

2.0 is meant to ship notarized. that needs things only i can do:

1. join the Apple Developer Program ($99/yr) and get a Developer ID Application certificate into the keychain.
2. run `xcrun notarytool store-credentials snapbar-notary` once.

then the release build signs with Developer ID using `--options runtime --timestamp --entitlements Resources/SnapBar.entitlements`, submits with `notarytool submit --wait`, staples the ticket with `stapler staple`, and re-zips with `ditto`. the self-signed identity stays for local builds only.

things to know:

- the entitlements file needs `com.apple.security.device.audio-input`, or mic recording breaks under the hardened runtime. check that mic recording through the screencapture child still prompts and works after notarizing
- moving from the self-signed identity to Developer ID changes the designated requirement, so everyone who updates has to grant Screen Recording once more. first run handles it ("SnapBar 2 has a new signature, so macOS asks for Screen Recording again.") but say it in the release notes too
- the Gatekeeper steps at the top of this readme and on the site stay until a notarized build is actually out

### releasing

the release tag has to match `CFBundleShortVersionString` in `Resources/Info.plist` (`v2.0` for 2.0, build 10), because the update check compares them. upload `dist/SnapBar.zip` as the release asset `SnapBar.zip`.

## layout

| path | what's there |
|------|--------------|
| `Sources/SnapBar/` | the app |
| `Tests/SnapBarTests/` | unit tests |
| `docs/` | the website, served by GitHub Pages: landing page, buy page, key delivery page |
| `store/` | the license worker and payment setup notes |
| `scripts/` | app bundle build, license key minting, and generators for the icon, social preview and design snapshots |
| `Resources/` | `Info.plist`, entitlements and the app icon |

inside `Sources/SnapBar/`:

| file | what it does |
|------|----------------|
| `main.swift`, `AppDelegate.swift` | startup, hotkey registration, main menu and Dock/⌘Tab switching |
| `AppServices.swift` | shared state for the views and every user-facing action |
| `Actions.swift` | the action table: titles, symbols, default shortcuts, rebinding |
| `StatusItemController.swift` | menu bar icon, the menu and the recording timer |
| `CaptureManager.swift` | drives `screencapture` for stills and recordings |
| `CaptureIndex.swift` | on-device text index, search and backfill |
| `PrivateInfo.swift` | the private-info detector (emails, keys, cards, phone numbers) |
| `AnnotationEditor.swift`, `EditorWindowController.swift` | markup editor: toolbar, tools, selection, undo, beautify and final render |
| `ClipEditor.swift` | recording trimmer, movie and GIF export |
| `HistoryWindow.swift` | the Captures window |
| `ThumbnailPanel.swift` | floating post-capture thumbnails with drag-out and Redact |
| `PinWindow.swift` | screenshots pinned above other windows |
| `OCRManager.swift` | Copy Text from Screen, including QR codes, via Vision |
| `HotkeyManager.swift` | Carbon global hotkeys |
| `ShortcutRecorder.swift` | the shortcut field in Settings |
| `PermissionsManager.swift` | Screen Recording permission |
| `WelcomeWindow.swift` | first run: permission, reopen, first screenshot |
| `LicenseManager.swift` | trial, pro features and offline license checks |
| `UpgradeWindow.swift` | the SnapBar Pro window |
| `SettingsWindow.swift` | settings tabs and launch at login (`SMAppService`) |
| `Prefs.swift` | `UserDefaults`-backed preferences and recent captures |
| `Toast.swift` | HUD notifications |
| `Brand.swift` | the three brand colours (recording, found, bar) and the chisel shape |

## design

the brand is called chisel: one yellow highlighter swipe on a graphite tile, slanted where snapbar found a word and square where Redact hides it. in the app that shape only shows up on private info, and Redact squares it off into a solid black bar. everything else is plain macOS, system accent and system materials, light and dark. it's written up in [BRAND.md](BRAND.md), and `scripts/make-icon.swift` generates the app icon from the same mark.

the source is on GitHub.
