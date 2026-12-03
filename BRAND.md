# snapbar brand: chisel

this replaces "the bar". most of the bar's rules still hold. what changed is the mark, the site's type and colours, and one shape.

## the idea

a highlighter with a chisel tip leaves a slanted end. a redaction bar has square ends. snapbar does both to the same box: it finds a word (yellow, slanted end), then Redact hides it (black, square end). the mark is that one swipe caught halfway through: slanted on the left, square on the right.

the site adds one more thing, the readout. under the hero capture it shows the words snapbar actually read from it, in mono. the word you searched for gets a swipe, and the secrets are bars.

find it. hide the secrets.

## the mark

- one #FFD400 swipe on a #1B1B1B graphite squircle. on a 512 grid:
  - tile: `rect x=51.2 y=51.2 w=409.6 h=409.6 rx=92.16`
  - swipe: `M192 212H408V300H104Z`
- the left end is cut at 45° so it still reads at 16px. the right end is square.
- the swipe never sits on white without its tile, and yellow is never a field.
- **app icon:** `scripts/make-icon.swift` makes `Resources/SnapBar.icns` (build-app.sh only regenerates it if the file is missing).
  - graphite in both appearances, with an 8% white edge
  - flat, no gloss, no gradient
  - dark and tinted Icon Composer variants are later work
- **favicon:** `docs/favicon.svg`, same geometry.
- **menu bar:** `StatusItemController.barIcon`, an 18×18pt template image of the swipe alone (`M9 5H17V13H1Z`).
  - checked next to the SF Symbols eraser, tag, highlighter and rectangle.fill. it doesn't read as any of them.
  - while recording it switches to `record.circle.fill` in `systemRed` plus the timer, like before.
- **wordmark:** "SnapBar" in Familjen Grotesk 700 next to the tile, on the site only. the app never draws a wordmark.

## in the app

the chisel shape (`Chisel` in Brand.swift) shows up in two places only:

1. the private-info boxes over the floating thumbnail.
2. the editor's Redact N preview and its landing motion.

both are `findHighlightColor` at 60%, with the left end cut in by half the box height. Redact squares the end, turns it black and grows it 2pt.

- Captures search keeps the plain system find highlight (rounded, `findHighlightColor`). nothing turns black there.
- redaction output is a solid, square black rectangle written into the pixels.
- the app icon shows in the welcome window (48pt) and the Pro window header (64pt), plus the usual Dock, ⌘Tab, Finder and About.
- the app never draws #FFD400. it's only in the icon.
- everything else is plain macOS:
  - SF Pro through text styles
  - the system accent for buttons
  - system materials, light and dark

`Brand.swift` keeps three colours (`recording`, `found`, `bar`) and the `Chisel` shape. annotation colours people pick are content, not chrome, so none of this applies to them.

## colour

site:

| token | light | dark | use |
|---|---|---|---|
| page | #FFFFFF | #121212 | background, flat |
| text | #141414 | #F3F3F3 | text and links (underlined) |
| muted | #5E5E63 | #A3A3A3 | captions, small print |
| rule | #E4E4E7 | #2A2A2A | 1px lines |
| button | #1B1B1B, white label | #F3F3F3, #121212 label | the one primary button |
| chisel | #FFD400 | #FFD400 | only behind found words, and in the mark |
| bar | #000000 | #000000 with a 1px #636363 edge | redactions |

focus rings use the text colour. no blue, no red, no other colours.

app:

| token | value | meaning |
|---|---|---|
| found | `NSColor.findHighlightColor` | found text |
| bar | #000000 | hidden |
| recording | `NSColor.systemRed` | live |

## type

site:

- headings and the wordmark: Familjen Grotesk 700, sentence case, slightly tight.
- body: `system-ui, -apple-system, sans-serif` at 17/1.55.
- Intel One Mono 400, only for text snapbar read out of a capture (the readout).
- `<kbd>`, code and the license key: `ui-monospace, "SF Mono", Menlo, monospace`.
- both fonts are self-hosted woff2 (latin subset) in `docs/fonts/`, with their OFL licences next to them. there are no Google Fonts requests.

why these two fonts:

- Familjen Grotesk's terminals are cut at an angle, the same cut as the swipe.
- Intel One Mono was drawn so confusable glyphs (0/O, 1/l/I) stay apart, which is exactly what OCR has to get right.

app: unchanged. SF Pro through system text styles, `.monospacedDigit()` for timers and sizes, SF Mono only for license keys.

## motion

there's one brand motion: found, then hidden.

- **found:** 150ms fade in.
- **redact:** over 200ms ease-in-out, the slant goes to zero, the fill goes from yellow to black and the box grows 2pt. boxes are staggered by 40ms and all done within 600ms.
- **reduce motion:** no animation, the final state just appears.
- **site:**
  - the hero plays once when it's half in view: chisel-yellow over the image's bars and the readout's bars, a 600ms hold, then they square off.
  - the bars are baked into hero.png, so with no JS or with reduced motion you just see bars.
- **system motions** (thumbnail slide-in, toast fade) follow Reduce Motion as fades only.

## site

- white page (#121212 in dark), docs-style single column below the hero. questions are headings with visible answers.
- **hero:**
  - h1 "Find it. Hide the secrets.", with the lead, the download button and the proof line.
  - next to it, a crop of hero.png with the readout under it.
- **readout:**
  - a meta line in system-ui ("Part of what SnapBar read · fake sample data · …").
  - then the lines snapbar read, in Intel One Mono. the search hit gets a yellow chisel swipe, and each secret is an empty black bar sized to its character count.
  - the secret text is never in the HTML.
- **hero.png:** a sample text window with fake data. the key is an `sk_test_` one, never `sk_live_`. to remake it:
  1. run `scripts/snapshots.sh <out>`.
  2. copy `<out>/app-light/hero.png` to `docs/img/hero.png`.
  3. run `scripts/snapshots.sh detect docs/img/hero.png --redact`. it burns the bars in with snapbar's own Redact and prints the bar boxes for the overlay spans in index.html.
- **og.png:** `scripts/og.html` rendered by headless Chrome. the command is at the top of that file.
- every app screenshot is a real capture. og.png is a rendered card.
- the site loads the AVIF before the PNG, so remake both: `sips -s format avif x.png --out x.avif`.

## rules

- the bar only ever sits over content that was actually redacted. it's never a divider, button, border, background, bullet or loading state.
- yellow means found. the only other yellow is the swipe in the mark.
- the swipe is the logo. it's never a divider, underline, button shape, bullet or decoration.
- red means recording, in the app only (the menu bar while recording, and Stop Recording). there's no red on the site.
- graphite is only the icon tile and the site's button. the page stays white first, so it never turns into the dark-plus-fluoro look.

## voice

- literal and specific: "Copied", "2 items look private", "214 captures".
- US English. the app already says Color and License.
- no exclamation marks. no puns beyond the name.

## don't

- no paper, cream, manila or bone backgrounds. no grain or noise textures. no glow, gradients or coloured shadows.
- no yellow text, yellow buttons, yellow section backgrounds or a logo swipe on white without its tile.
- no crop-corner brackets or red dot anywhere. that logo is retired: it looked like the SF Symbol viewfinder, ScreenFloat and Capso.
- no fonts beyond the two above. no Inter, Fraunces or IBM Plex Mono.
- no serif or monospace in the app UI, except SF Mono for license keys.
- no uppercase letter-spaced labels: CAPTURE, TOOLS, OPEN FOLDER, TRIAL · 7D, MACOS 13+.
- no rotated stamps, PRO stamp badges, pills, hand-drawn circles or scribbles.
- no numbered cards or captions: 01/02/03, FR-01, Q.01, § 01.
- no feature-card grids, and no cards at all on the site.
- no hard offset shadows. no ticker or marquee.
- no pricing cards. no accordions.
- no CSS or illustrated mock-ups of the app. only real screenshots.
- no film or darkroom words: frames, roll, keeper, darkroom, contact sheet.
- no forced light appearance in the app. no custom colour where a system colour exists. no AccentColor asset.
- never claim "safe to send", "first" or "only".
- never claim "open source": the repo is public but has no licence file. "the source is on GitHub" is true.
- never claim "notarized" until it's true.
- no comparison table naming any competitor except ⇧⌘5.
- no emoji in the UI or on the site.
