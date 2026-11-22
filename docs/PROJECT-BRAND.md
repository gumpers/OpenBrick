# OpenBrick project brand

This is the working brief for OpenBrick's public project identity. It takes
inspiration from the way OpenBot presents a small, useful product with a clear
free entry point. It does not copy OpenBot's name, artwork or interface.

## Promise

OpenBrick is a personal tool for a calmer X feed. It is made for one person,
one phone and the official apps they already use. There is no account, no ads
and no business built around collecting what the person sees.

The short description is:

> An iPhone project that blocks explicit media inside X.

The product claim stays qualified until the on-device filter has run on a real
iPhone. Before that gate, say that the filter is being built and tested.

## Character

- **Direct.** Lead with what the project does, who it is for and whether it is
  available. Remove the backstory from the first screen.
- **Generous.** The app is free and open source, with no account required and
  no artificial urgency. Explain the tradeoffs so people can decide for
  themselves.
- **Inspectable.** Show the work, the tests and the limits. A screenshot of a
  fixture is labelled as a fixture. A plan is labelled as a plan.
- **Fun to look at.** This is a consumer app, not a manual. One bold idea,
  the brick, does the work: a brick lands on the photo, the headline says
  "brick", the buttons press like bricks. Everything around it stays simple so
  the brick is the thing people remember. No hype, fake badges or dashboards.
- **Human.** Write like a friend who built the thing. Short sentences, figures
  for numbers, ordinary words, and a joke where one fits ("You at 1am can be
  very persuasive"). Never shame the reader, and never trade a true sentence
  for a funnier one.

## Visual direction

Implemented on the website (`Site/src/assets/site.css`); the app should follow.

- **Line.** "Keep X. Brick the explicit stuff." "Brick" is the verb: media
  gets bricked. Page titles and descriptions keep the plain promise, "blocks
  explicit photos and videos inside the official X app".
- **Against Brick.** The comparison is off by default. If a legal review clears
  it, the site may set itself beside Brick (getbrick.com) in a two-column table,
  with Brick given its due (it blocks any app, it works on Android, you can buy
  it today). Brick's prices come from `comparison` in `Site/site.config.json`
  with currency and the date they were read, and every page that names Brick
  says there is no affiliation.
- **Colour.** Off-white, near-black and photographs. Buttons, the key band, the
  lead price card and the closing band are ink on paper, turned round. A warm
  brick-red accent (`#a53d23` on light, `#ec8a70` on dark) is kept for the
  mark, the highlighted word, small labels and the wall that covers a photo.
  Green, amber and red appear only as status.
- **Type.** System faces only. Headings in the platform grotesque (Helvetica
  Neue where there is one) at medium weight, large and tight; text in the
  platform sans. Nothing heavier than semibold. Brick's own face, TWK
  Lausanne, is licensed and isn't used.
- **Mark.** A rounded square of brick with mortar lines: four bricks. It is
  not Brick's mark and should not drift towards it.
- **Shapes.** Pill buttons, small corner radii, no gradients, no glow, no
  tilted shapes, no pattern fills.
- **Photographs.** Real NFC tags, photographed by people: a sticker on a
  fingertip in the hero, a see-through tag in the key section. They are CC BY
  2.0 and CC BY-SA 4.0 from Flickr and credited in their captions
  (`Site/src/assets/photos/CREDITS.md`). the maintainer's own tag photos should
  replace them. No stock people, no generated images.
- **The demo.** One drawing is left: a phone where a wall is laid over the
  explicit photo, with a working switch, in "How it works". Switching it off
  gets the line "Easy here. In the app, off takes your key." No screenshots
  of X and no logos.
- **Motion.** Bricks drop in the demo and colours fade. All of it is off under
  "reduce motion".
- **Basics.** One main action per screen, touch targets of at least 44 points,
  AA contrast in both schemes (`node Site/scripts/contrast.mjs`).

What was taken from Brick's public site (getbrick.com, read 12 November
2026): the genre. Off-white and near-black, a medium-weight grotesque, pill
buttons, photographs of the object. None of its logo, typeface, photographs
or wording is used, and the pages say plainly that this is a different
product from a different maker.

What was taken from OpenBot's public site (openbot.run, text only, read 12
November 2026): a "meet the product" opening, short section headings, one
pricing card with a large figure, a questions list and a closing band that
repeats the pitch. Its colours and type could not be observed, and its X
profile would not load. Nothing of its name, artwork or wording is used.

## Preview and launch

The site has two faces, and the difference is the point:

- **Preview** (the default, and the only true one today) says the filter is in
  development and offers nothing to download.
- **Launch** is written as if the app is on the App Store. It only builds when
  the gate in `Site/launch/README.md` is passed. A watermarked draft exists for
  review. Launch copy and campaign copy are in `Site/launch/`.

## Launch and marketing

Every public item answers four questions in this order:

1. What is OpenBrick?
2. Who is it for?
3. What is true today?
4. What can someone do next?

The answer to the third question is a short, current status line. Never turn
a simulator fixture,
synthetic protocol test or PC checkpoint into a claim about an iPhone build.

Until the launch gate is passed, it should feel like a project people can
follow, not a campaign asking them to trust a finished product. Share one concrete change at a time: a test,
a design decision, a measured limitation or a device result. Do not use fake
scarcity, inflated accuracy,
generic AI language or a promise that the filter catches everything.

## Availability language

The approved launch hook (21 November 2026) is:

> A free, open-source alternative to Brick.

Use it with the no-affiliation line wherever Brick is named.

Use:

- “A free, open-source alternative to Brick.”
- “Not affiliated with Brick.”
- “No account and no ads.”
- “The filter is being built and tested.”
- “This is a simulator fixture.”
- “The on-device path has not run on an iPhone yet.”

Avoid:

- “Available now” before a real release;
- “private” without saying what is and is not collected;
- “open source” as a present fact until the public repository exists. The
  preview says the code "isn't public yet"; the launch pages link it, and the
  launch build refuses without `launch.sourceUrl` and `sourceRepoPublic`;
- implying OpenBrick is made, endorsed or approved by Brick;
- comparing with Brick without saying a writable NDEF tag is required;
- “blocks everything”, “guaranteed”, “safe” or an unmeasured percentage;
- a launch date that has no gate behind it.
