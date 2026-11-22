# OpenBrick product roadmap

Status: F1–F4 are built; on-device checks are still pending. F5 is in progress. Brand rules are in [PROJECT-BRAND.md](PROJECT-BRAND.md). Open decisions are marked **[open]**.

## Purpose

OpenBrick helps an adult who has decided to stop using explicit material to make relapse hard, and to keep using the phone normally while doing so. Three things make that work:

1. **Friction they set up themselves.** A physical key held away from the phone is the only way to loosen protection. Tightening is always free.
2. **Coverage where relapse actually happens.** That means websites, X and Instagram media, app deletion, and the settings someone would use to switch protection off.
3. **Privacy.** Nothing about what they look at leaves their devices or their own box.

Each feature below is judged on whether it does one of these four things: closes a bypass, shortens the moment of weakness, lowers the fear of committing, or makes the product easier to trust and adopt. It must also fit the brand: no scores, confetti, shame or gamification. Streaks were ruled out too until the maintainer asked for them in round 2. The one exception is **opt-in smart streaks** ([design/SMART-STREAKS.md](design/SMART-STREAKS.md)): they have their own wall, the protection wall never grows or decays with them, and look-back stays streak-free.

## Where people drop out, and what answers it

| Drop-out point | What they think | Answer |
|---|---|---|
| Before setup | "What if I lose the key and I'm locked out forever?" | Spare key and delayed recovery (F2) |
| During setup | "I don't know if I've closed every gap" | Protection check (F3) |
| The moment of temptation | A block screen is a wall to get around | Moment-of-choice shield (F1) |
| Late at night or a bad day | "I'm fine now, but I know tonight will be hard" | Tighten now and strict hours (F4) |
| After a few weeks | "Is this doing anything?" | A private look-back (F5) |
| Partner or accountability setups | "I want someone else to hold the key" | Partner key (F6) |

## Features

### F1. Moment-of-choice shield (now)

When a blocked app or site is opened, Apple shows a shield. Today it's the system default. With a Shield Configuration extension and a Shield Action extension, OpenBrick can show:
- the reason the person wrote for themselves at setup, in their own words;
- one quiet line ("This was blocked because you asked it to be");
- a single close action.

There's no route to unblock from the shield. Opening OpenBrick from the shield shows the same reason and the key requirement.

On-device count only: shields shown per day. No app names or URLs leave the extension.

**Why:** the shield is the exact moment of relapse risk. A person's own words at that moment do more than a generic wall.

### F2. Spare key and delayed recovery (now)

- **Spare key:** pair a second NFC tag or printed QR at setup, for example kept at a friend's house or in a drawer. Either key works. Removing a key needs a key.
- **Delayed recovery** for a lost key, off by default and offered at setup. Asking for recovery starts a visible countdown, 72 hours by default **[open: delay]**. It can be cancelled at any time and can't be shortened. Protection stays fully on during the countdown. At the end, the person can pair a new key. Every request, cancellation and completion is recorded in the device timeline.

**Why:** fear of permanent lock-out stops people committing. A long, visible delay keeps the friction real, so a recovery that takes three days doesn't help in a moment of weakness.

### F3. Protection check (now)

One screen lists every bypass route and its state, with a one-tap fix where one exists:
- web filter on;
- app deletion blocked;
- Screen Time passcode in the vault;
- automatic date and time locked;
- X and Instagram covered or locked;
- key paired, and spare key paired;
- website list in date;
- checkpoint ready (Desktop mode only).

It shows a plain count ("7 of 8 gaps closed"), with no score or colour gamification. Status colours follow the brand tokens (`on`, `attention`, `off`).

**Why:** people don't know which gaps they've left. This turns setup into a checklist they can finish, and gives support a single screen to ask about.

### F4. Tighten now and strict hours (now)

- **Tighten now:** one tap, no key. For a chosen period (1 h, 4 h, until tomorrow morning), block a chosen set: X, Instagram, browsers, or all non-essential apps. Ending it early needs the key.
- **Strict hours:** a daily window, for example 22:00–06:00, when the tighter set applies automatically. Changing or removing the window needs the key; adding one doesn't.

**Why:** people know their high-risk times. Pre-committing while they feel strong is the core mechanism, and tightening must never be gated.

### F5. Private look-back (next)

A weekly on-device summary: shields shown, key uses, protection gaps and how long they lasted. It's plain text with figures, stays on the device, and has no streaks or comparisons.

### F6. Partner key (later; needs design and consent work)

A trusted person holds the only key, or a second key. Optional count-only notifications go to them when protection is loosened or a gap opens. This depends on a messaging path, which today means a hosted service; keep it until the PIR hosting decision is made.

### F7. Coverage (in progress elsewhere)

These are being worked on in other threads:
- the on-device X and Instagram filter (On iPhone thread);
- the hosted website filter (PIR proposal, PR #41);
- Mac parity.

## Order of work

F1–F4 start now, in parallel, each in its own branch and pull request. The rules for each:
- It touches only the files it needs.
- It has unit tests in StillCore for all logic, and app code limited to wiring and views.
- It builds unsigned for generic iOS.
- It passes `scripts/check-ui-copy.py`.
- It gets an independent review before merge.
- On-device checks go into the next phone session checklist.

## Open decisions

Defaults in use until decided otherwise: 72-hour recovery delay, offered in Diagnostics → Your key; strict hours default to X and Instagram, with a one-tap Calls only preset (the maintainer asked for calls-only nights on 17 November).

1. Recovery delay: 72 hours (in use), 7 days, or no recovery at all.
2. Whether delayed recovery is offered at setup or hidden in settings.
3. The default tighter set for strict hours: X and Instagram (proposed), add browsers, or all non-essential apps.
4. F6 partner key: worth designing now or after launch.
