# OpenBrick launch graphics: drafts

Draft, 21 November 2026. Design only. Nothing here has been posted, uploaded to App Store Connect, or
used on the site. Every image carries a "draft" stamp. Images that can't go out yet also carry a dark
"held" stamp that says why.

Rebuild everything with `python3 drafts/launch-graphics/build_drafts.py` (needs Chrome or
chrome-headless-shell; set `CHROME` if it isn't found). The art comes from
`Native/Design/brand/build_brand.py` (direction A, open sky). The script changes nothing outside this folder.

## Gate 1: the open-source hook is held until the repo is public

The hook "A free, open-source alternative to Brick." can't go live until **gumpers/OpenBrick is a public
repository with an OSI licence**. On 21 November 2026 it is neither:

- `gh repo view gumpers/OpenBrick` reports the repository as **private**.
- `LICENSE` is the MIT text plus a paragraph about the category data, and GitHub reads it as
  "Other". The data's Unlicense belongs in `LICENSES/` alone so GitHub detects plain MIT.

Every asset with the hook has a plain twin that can be used before the gate passes: "Lock apps behind
a physical key." The App Store set never uses the hook or the word Brick in any case.

Once the repository is public and `LICENSE` is plain MIT, the held hook images are approved. Posting
them is still a separate step. `docs/PROJECT-BRAND.md` records this as the approved hook.

## Gate 2: what the App Store build can show

The submitted binary is the Crossed scheme (`STILL_APP_STORE_V1`): the lock and the key, no network,
no media filter, no pause, no strict hours, no streak screen.

- **The App Store screenshots are redrawn, not captured.** There is no Mac or simulator here. Each
  screen copies the build's own strings from source (the file is named in `build_drafts.py`). The
  screenshots that go to App Store Connect must be simulator captures of the submitted binary.
  Use these as the layout and captions for that capture.
- **No blocked-tile screenshot.** The 320 by 180 grey tile is in the filter, which isn't in v1 and
  hasn't run on an iPhone. Not drawn.
- **Days locked (06) is held.** Streaks exist in StillCore only (`Streaks.swift`); no screen shows them.
- **"Pause" is the turn-off wait.** v1 turns off with the key, then a 10-minute wait (05).
- The key prompt in v1 says "Face ID can't stand in for it. that's the point." It doesn't mention
  the passcode. The screenshot caption says "Face ID and your passcode can't stand in for it", which
  is true (the app never offers the passcode). If App Review wants caption and screen to match,
  change the build's line or the caption.
- The name OpenBrick is on the screens, because it's the app's name. Nothing else says "Brick".

## The files

| What | Files | Size | State |
|---|---|---|---|
| App Store screenshots, 6.9-inch | `app-store/6.9in/{light,dark}/01…07.png` | 1320 × 2868 | Layout drafts; capture before upload. 06 held |
| App Store screenshots, 6.5-inch | `app-store/6.5in/{light,dark}/01…07.png` | 1242 × 2688 | As above |
| X thread, square | `x-thread/1080x1080/frame-1…4.png` | 1080 × 1080 | 1 held (hook); 3 uses rendered stand-ins; 4 status line dated |
| X thread, 9:16 | `x-thread/1080x1920/frame-1…4.png` | 1080 × 1920 | As above |
| Days-locked card | `x-card/days-locked-12-{light,dark}.png` | 1080 × 1080 | Held until streaks ship |
| X profile image | `x-profile/x-profile-400.png` | 400 × 400 | Same art as the shipped export; the name and handle live in X's own fields |
| X header | `x-profile/x-header-1500x500-{hook,plain}.png` | 1500 × 500 | Hook held; plain usable |
| Open Graph card | `og/og-1200x630-{hook,plain}-{light,dark}.png` | 1200 × 630 | Hook held; plain usable |
| Rendered stand-ins (not photographs) | `stand-ins/nfc-sticker-key-render.png`, `stand-ins/printed-qr-blurred-render.png`, [README](stand-ins/README.md) | 1600 × 1200 | Temporary; replace with the maintainer's photographs |
| Video storyboard | `storyboard/shot-01…07.png`, [storyboard.md](storyboard.md) | 1080 × 1920 | Not yet filmed |

### App Store captions

| # | Caption | Line under it | Screen |
|---|---|---|---|
| 01 | Lock the apps you choose. | Only your key turns the lock off. | Home, "all locked." |
| 02 | Choose what should wait. | Screen Time asks you first. | Setup step 3, "what should wait?" |
| 03 | Make a key. | An NFC tag or a printed QR. Keep it somewhere far. | Setup step 4, "make your key." (before the code shows, so no QR is in frame) |
| 04 | Face ID and your passcode can't stand in for it. | Only your key turns the lock off. | Key prompt |
| 05 | Off takes your key, then 10 minutes. | Turning it on is free. | "turn off protection?" |
| 06 | 12 days locked. (held) | One number. Nothing to win. | Not in the build |
| 07 | Lose the key? There's a way out. | No account. Nothing leaves your phone. | About, "If you lose your key" |

### X thread

1. The hook, the wordmark, the wall under a day sky. One line under it: "An iPhone app lock that only a physical key turns off."
2. How it works: choose the apps, make a key, lock it.
3. The key in the world: an NFC sticker beside a printed QR that's out of focus. Both are **rendered
   stand-ins, not photographs**, from [`stand-ins/`](stand-ins/README.md). The frame says
   "Rendered illustration, not a photograph." Replace them with the maintainer's photographs at the same paths.
4. What it doesn't do, the status line and the next step.

The status line on frame 4 and the end card is true on 21 November 2026: "Today: it isn't out yet.
The lock builds for the App Store, and the key hasn't been tested end to end on an iPhone." Next:
"the key on a real iPhone, then TestFlight." Re-check both against the build on the
day anything is posted.

### Open Graph card

The name, the line and "Free. No account. For iPhone." sit in the middle 900 by 400, so they survive
X's and iMessage's crops and Slack's small preview. The scene is a band along the foot; in dark mode
it's the dark-mode day scene, because night means strict hours. None of it has been seen in a real
link preview yet.

## Type

Headings use the system grotesque (`Helvetica Neue`). This machine has no Helvetica, so these renders
fall back to Arial and the app screens use Arial in place of SF Rounded. Re-run the script on a Mac
before judging type. The wordmark is drawn, not typeset.

## Not done

- No real photographs or footage: they need the maintainer, a tag and a phone. Frame 3 uses rendered stand-ins until then.
- No capture of the real build, and nothing seen on a device.
- No live link preview test, and no X upload.
