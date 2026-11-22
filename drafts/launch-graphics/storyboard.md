# OpenBrick: launch video storyboard (draft)

Draft, 21 November 2026. **Nothing here is filmed.** Every frame in [`storyboard/`](storyboard/) is
stamped "not yet filmed". It is cut down to what the App Store v1 build (scheme Crossed) can show.

## What changed from the original storyboard, and why

- **No X app shots, no hidden image.** v1 is lock-only and has no media filter, and the filter hasn't
  run on an iPhone (M1 isn't run). Old shots 2, 3 and the optional ninth shot are dropped, not mocked up.
  They come back only once a filter build passes M2 on a phone.
- **No pause sheet.** v1 has no pause. Its real equivalent is turning the lock off: key, then a
  10-minute wait (`LoosenCooldownView.swift`). The video shows that.
- **Product name as type only.** It appears in shot 1's caption and on the end card.
- **No price line.** It's free; the end card says "Free. No account."

## Format

9:16, 1080 by 1920. Captions burned in, ink on paper, in the system grotesque. Cuts and 200 ms
cross-fades only. No music bed, no sound effects, nothing sped up. Voiceover is the maintainer's own voice,
or captions only. Screen shots are the phone's own screen recording of a signed build. Camera shots
are a second camera on a tripod.

## Shots (57 seconds)

| # | Time | Picture | Caption |
|---|---|---|---|
| 1 | 0:00 to 0:06 | Screen. The home, lock on: "locked", "all locked." | OpenBrick, on my own iPhone. The lock is on. |
| 2 | 0:06 to 0:15 | Screen. Tap "turn off". The dialog: "turn off protection?" / "you'll need your key, then a 10-minute wait before it turns off." Tap "turn off with your key". | Turning it off asks for my key, then a 10-minute wait. |
| 3 | 0:15 to 0:23 | Screen. The key prompt: "tap your key", "Face ID can't stand in for it. that's the point." Hold still. | Face ID and my passcode can't stand in for it. |
| 4 | 0:23 to 0:35 | Camera, over the shoulder. A hand opens a drawer in another room, takes out the NFC tag, holds it to the top of the phone. The system NFC sheet shows. | The key is an NFC tag. I keep it in another room. |
| 5 | 0:35 to 0:45 | Camera. The phone over a printed QR, out of focus or at a steep angle, so no frame can be decoded. | No tag to hand? A printed QR works the same way. |
| 6 | 0:45 to 0:50 | Screen. Back on the home: "you can finish turning protection off from [time]. no key then." | Then 10 minutes. Then it turns off. |
| 7 | 0:50 to 0:57 | End card: the wordmark, "A free, open-source alternative to Brick.", "Free. No account. For iPhone.", the status line. | (the card is the caption) |

Shot 4 and 5 can only be filmed after a full NFC unlock and a QR unlock have been seen working on a
device. The [time] in shot 6 is whatever the build shows.

## Gates before filming

1. A signed Crossed build on the maintainer's iPhone, with the v1 flow walked (B4).
2. NFC and QR unlock seen working on that phone (A14).
3. A throwaway key for the shoot, remade and destroyed afterwards (demo-storyboard.md section 2).
4. Never in frame: the pairing screen, a readable QR, Settings showing device or network names,
   notifications, anyone else's content.

## Gate before posting

The end card carries the hook. It stays off any public post until gumpers/OpenBrick is a public
repository with an OSI licence. Until then, swap the hook line for "Lock apps behind a physical key."

## Status line for the end card

On 21 November 2026: "Today: it isn't out yet. The lock builds for the App Store, and the key hasn't
been tested end to end on an iPhone." Re-check it against the build on the day it's posted.
