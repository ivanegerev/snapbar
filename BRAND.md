# snapbar brand: the bar

this replaces the old "contact sheet" brand. no more paper, film words or vermillion.

## the idea

the name has a bar in it twice. snapbar lives in the menu bar, and it puts a solid black bar over stuff that shouldn't be shared. so the whole brand is one motion, taken straight from the product:

1. text snapbar finds gets the yellow macOS find highlight.
2. when you hit Redact, the highlight snaps into a solid black bar.

find, then hide. the brand is invisible until something actually gets found.

## where it shows up

in the app it's held to exactly three places:

1. the private-info row on the floating thumbnail.
2. "Redact N" in the editor.
3. search matches in the Captures window. yellow only, nothing gets hidden there.

everything else in the app is plain macOS.

on the site it goes a bit further:

- the hero capture plays the motion once.
- search screenshots show the yellow.
- every image is a real capture.
- nothing else is decorated.

## rules

- the bar only ever sits over content that was actually redacted. it's never a divider, button, border, background, bullet or loading state.
- yellow means "found". nothing else is yellow.
- red means recording (the menu bar while recording, and Stop Recording). in the app nothing else is red. on the site red shows up only in the logo dot and inside screenshots.
- the logo (four crop-corner brackets and a dot) lives in the menu bar icon, the app icon, the favicon and the site header. it's never a frame, border, crop handle, empty-state ornament or animation.
- everything else uses the user's system accent colour and system materials. there's no AccentColor asset.

## colour

| token | app | site light | site dark | meaning |
|---|---|---|---|---|
| found | `NSColor.findHighlightColor` (#FFFF00) | #FFFF00 | #FFFF00 | found text |
| bar | #000000 | #000000 | #000000 with a 1px #48484A edge | hidden |
| recording | `NSColor.systemRed` | — | — | live |
| logo dot | `systemRed` in the icon (#FF383C) | #FF383C | #FF4245 | logo only |
| action | system accent | #0068DA fill, white text (5.3:1) | #0068DA | the one primary button on each page |
| text | `labelColor` | #1D1D1F | #F5F5F7 | |
| secondary | `secondaryLabelColor` | #6E6E73 | #A1A1A6 | |
| rule | `separatorColor` | #E5E5EA | #38383A | 1px lines |
| background | `windowBackgroundColor` | #FFFFFF | #1E1E1E | |

links on the site use the text colour with a 1px underline offset by 3px. they're not blue, so the only blue on a page is its one action button.

in the app, `Brand.swift` keeps exactly three tokens: `recording`, `found` and `bar`. annotation colours people pick (red arrows by default) are content, not chrome, so none of these rules apply to them.

## type

app:

- SF Pro, through system text styles only.
- `.monospacedDigit()` for timers and sizes.
- SF Mono only for license keys.
- Title Case for menu items and buttons, sentence case for everything else (macOS HIG).
- no serif, no uppercase letter-spacing.

site:

- headings: `Charter, "Bitstream Charter", "Iowan Old Style", Georgia, serif`.
- body: `system-ui, -apple-system, sans-serif` at 17px/1.55.
- `<kbd>` and the license key: `ui-monospace, "SF Mono", Menlo, monospace`, in normal case.
- sizes:
  - h1: Charter 400, 44/48 (phone 32/36)
  - h2: Charter 700, 26/32
  - h3: Charter 700, 19/26
  - small: 14/20
- no webfonts and no Google Fonts requests.

## logo and icons

- **mark:** four round-capped crop-corner brackets around a dot. the geometry doesn't change.
- **menu bar:** `StatusItemController.barIcon` stays as is: an 18×18pt template image with 1.6pt strokes and 3.8pt arms on a 14pt frame, and a 2.2pt-radius dot. while recording it shows `record.circle.fill` tinted `systemRed` plus the elapsed time in monospaced digits, like before, just with `systemRed` instead of vermillion.
- **app icon:** `scripts/make-icon.swift` re-renders it on the Big Sur grid (9.8% inset, 22.5% corner radius):
  - white squircle with a 1px black edge at 8% opacity
  - brackets #1D1D1F
  - dot #FF383C
  - dark and tinted variants (Icon Composer) are later work.
- **favicon:** the same mark as SVG, with a `prefers-color-scheme: dark` block inside it (squircle #1E1E1E, brackets #F5F5F7).
- **wordmark:** "SnapBar" in system-ui semibold next to the mark. no custom lettering.

## motion

there's one brand motion: found, then hidden.

- **highlight in:** 150ms fade.
- **redact:** each box turns black and grows 2pt on every side over 200ms ease-in-out, staggered by 40ms, all done within 600ms.
- **reduce motion:** no animation, the final state just appears.
- **site:** the hero shows yellow for 600ms after it's 50% in view, then plays once. under `prefers-reduced-motion` it shows the barred state straight away.
- **system motions** (thumbnail slide-in, toast fade) follow Reduce Motion as fades only.
- there's no other brand animation.

## voice

- literal and specific: "Copied", "2 items look private", "214 captures".
- US English. the app already says Color and License.
- no exclamation marks. no puns beyond the name.

## don't

- no paper, cream, manila or bone backgrounds. no grain or noise textures.
- no Fraunces, no IBM Plex Mono, no webfonts, no Google Fonts.
- no uppercase letter-spaced labels: CAPTURE, TOOLS, OPEN FOLDER, TRIAL · 7D, 5 FRAMES, GRANTED, SB-11, FIG. 01, MACOS 13+.
- no serif or monospace in the app UI, except SF Mono for license keys.
- no rotated stamps, no PRO stamp badges, no "THE KEEPER" pills. no hand-drawn circles, arrows or "start here" scribbles.
- no numbered cards or captions: 01/02/03, FR-01, Q.01, § 01.
- no feature-card grids, and no cards at all on the site.
- no hard offset shadows. no 1.5px ink borders on buttons.
- no ticker or marquee.
- no pricing cards. no pricing next to an FAQ accordion. no accordions at all: questions are headings with visible answers.
- no black header bands with a serif headline over a mono subtitle.
- no CSS or illustrated mock-ups of the app. only real screenshots.
- no film or darkroom words: frames, roll, keeper, darkroom, contact sheet, print, "Shoot your screen like it's film".
- no forced light appearance. no custom colour where a system colour exists. no red AccentColor asset.
- no shadcn, Inter or indigo-gradient look. no glass made by hand.
- no vermillion #E14E1D anywhere.
- red only for recording. yellow only for found. the bar only over redacted content. brackets only in the logo.
- never claim "safe to send", "first" or "only".
- never claim "open source": the repo is public but has no licence file. "the source is on GitHub" is true.
- never claim "notarized" until it's true.
- no comparison table naming any competitor except ⇧⌘5.
- no emoji in the UI or on the site.
