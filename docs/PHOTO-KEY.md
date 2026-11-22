# Photo key

Status: design, synthetic measurement and a test-build implementation, 19 November 2026 (round 2,
workstream W1). **Not offered in Release or in Crossed.**
**Untested on an iPhone**: nothing here has been seen to resist a screen or a print on a real phone.

The maintainer's ask: as well as the NFC tag or the QR, let the key be something physical that's
photographed at setup and photographed again to unlock, such as a thing in the house, or a person
(a partner or a friend).

The key exists for friction. It has to be somewhere you walk to, and Face ID or the passcode can't
stand in for it. A photo key is only worth having if it needs the real thing, re-photographed, and
not a photo of it.

## In short

- **The look alone can't tell the thing from a photo of it.** Vision's feature print puts a photo
  of the thing on a screen, or printed, about as close to the paired views as the thing itself (see
  [Measurement](#measurement)). Without a depth check, anyone with a laptop or a second phone and a
  photo from their camera roll walks through.
- **So the photo key needs depth, and only phones with rear depth get it** (in test builds, LiDAR
  or the dual camera, so both can be checked; a release needs both to pass the device checks). A screen or a print is
  flat. OpenBrick finds the largest smooth surface in the middle of the depth map and reads *flat*
  when a flat screen or print covers a little over 80% of the middle, whatever else is in shot and
  wherever the depth has holes, provided the sensor reads the screen itself about right (what it
  does on a glossy screen is device check D4). Phones without rear depth (a
  single rear camera: iPhone SE and iPhone 16e, for example) aren't offered a photo key.
- **Depth has limits, and the look check has to cover them.** A screen held further off, with the
  room round it, is to a depth sensor the same as a flat-faced box standing in a room. A print
  folded like an open card has real relief. In both, it's the look check that has to refuse it. The
  harness measures both.
- **The look is a weak identity check, and on its own that rules out shipping it now.** On the
  synthetic set, at the threshold that keeps other things in the room out, the real thing is refused
  in 66.7% of attempts in good light and in every attempt at night. Screens and prints
  were refused there, but only in renders; nothing has been seen on a real iPhone yet.
- **A person as the key: not recommended.** Apple's Vision has no face identity API. A feature print
  of a person says "a person, in this kind of place", not who. Photos of a partner are everywhere,
  and depth proves a real face is there but not whose. The honest way to have a partner hold the key
  is to give them the spare tag or the printed QR, which works today, and later the partner key (F6).
- **Built behind a gate.** The pairing and unlock flows exist in Debug (test) builds only, on phones
  with rear depth, until the [device checks](#device-checks) show screens and prints read flat on a
  real iPhone. Release and Crossed builds carry the code with no way in to it.

## How it works

### Pairing

1. Key › **add a spare**. Where the photo key is offered, OpenBrick asks *which kind of key?*:
   **a tag or a QR**, or **a photo of a thing**. While the photo key is in test builds only, it can
   only be the spare (`PhotoKeyAvailability.offered(for:)`): Release and Crossed builds of the same
   app share the Keychain but offer no photo key, so a photo key as the only key would lock its
   owner out there, and Crossed has no key recovery. The main tag or QR keeps working everywhere.
   For the same reason the main key can't be removed while the spare is a photo key: the
   coordinator refuses *keep only the spare* (and hides it), in every build, and treats a photo
   store it can't read as holding a photo spare. On the Mac, where no photo key can be made, the
   rule never applies. A stored photo key in a format this build can't read (a later template
   version) still gives its token: it counts as the spare and is tidied away when its key goes,
   but it's never offered for matching; the tag or QR still works. So every format must keep
   `token` as a top-level string: without it, the store reads as unknown and the refusal stays on.
2. The coordinator's usual rules run first (`PhysicalKeyRules`): replacing a key or adding a spare
   asks for a key you already have; a first key doesn't.
3. The live rear camera opens. Three photos: straight on, a step to the left, a step to the right.
   Each frame's depth is checked as it's taken, so a flat one is refused at once.
4. `PhotoKeyEnrolment` checks exactly three views: all read solid, every pair looks like the same
   thing, and they aren't three copies of one shot (a coarse check: its 0.04 minimum hasn't been
   measured against the spread of hand shake between frames from one spot). The template is their three feature prints. A policy
   whose numbers are out of range (`PhotoKeyPolicy.isValid`) refuses every pairing and attempt.
5. **Test it**: walk away, come back and photograph it again. A live attempt must match (below).
6. On a match, the photo key (template and the new key's token) is saved to the Keychain, then the
   token goes to `PhysicalUnlockCoordinator.handle(url:from:)` as its own reading source,
   `PhysicalKeyRead.photoKey` (OpenBrick's own reading, like the NFC reader and the QR camera, and
   produced only by the photo key's two match sites). The coordinator checks the pairing's rules
   again and saves the key set. If that's refused and the key set shows the token in no slot, the
   saved photo key is deleted; if the key set can't be read, nothing is deleted. If the pairing is
   still pending after the hand-off (nothing was saved), the stored copy is deleted at once.

### Unlocking

The key prompt shows **photograph your key** when a photo key is paired. A live attempt is 5 frames
about 0.2 s apart while the person moves the phone a little. A match needs at least 3 frames that
**both** look like the paired thing (distance to the nearest paired view at or under the threshold)
**and** read solid in the depth taken at the same instant. Requiring both in the same frame stops a
run borrowing its depth from the room and its look from a screen. Frames past 5 are ignored; trying
again starts a new attempt, so a stream can't fish for a lucky run. Each paired photo key is judged
on its own attempt (`PhotoKeyUnlock`).

On a match, the photo key's token goes to `handle(url:from: .photoKey)`. From there it's the existing gate: it's
accepted only for an action that's waiting, once.

### How it fits the key rules

A photo key is a carrier for an ordinary key token, like the tag and the printed QR. The token lives
in the Keychain with the template, and a match is the only thing that hands it over. So:

| Rule | With a photo key |
|---|---|
| A key read approves one waiting action, once (`PhysicalUnlockGate`) | Unchanged: the match hands the token to the same gate |
| Up to 2 keys, either works (`PhysicalKeySet`) | A photo key fills a slot like any key; in test builds only the spare can be a photo |
| Adding a spare, removing a key, replacing the key need a key | Unchanged; any paired key, tag, QR or photo, can be the one read. One addition: the main key can't be removed while the spare is a photo key (or the photo store can't be read), so a photo key is never the only key |
| Delayed recovery replaces every key | Unchanged. The old photo key's token stops verifying, and `PhotoKeyVault.paired` deletes the stored photo key when the key screen next appears (in any build) or a photo key is next read. If the key set can't be read, nothing is deleted |
| The token is never shown | The photo key's token is never shown or printed at all. Pairing a photo key never shows a QR |

## Vision approach

- **`VNGenerateImageFeaturePrintRequest`**, revision 2 (iOS 17 and later), pinned in the request so
  a later SDK's default can't silently make every paired photo key incomparable: 768 floats of unit
  length per image. If Apple ever retires revision 2, an attempt says to pair again
  (`PhotoKeyMiss.incomparable`). Vision's distance between two prints is their Euclidean distance; a unit test
  checks that `PhotoKeyFeature.distance` matches `computeDistance`, so the harness and the app agree.
- **What it encodes.** It's a general image-similarity embedding: what kind of scene, what kind of
  things, their colours and layout. It wasn't made to recognise one particular object, so a lookalike
  in the same place, or a photo of the place, comes out close.
- **Preparation.** The harness compares feeding Vision the whole frame, the middle 60% (where the
  person aims), or Vision's most salient object with a margin (objectness saliency), each with and
  without evening out the light (grey world). `PhotoKeyPreparation.standard` is the one the app uses.
  A template remembers its preparation, and prints prepared differently never compare.
- **iOS 18 and later.** Vision's Swift API (`GenerateImageFeaturePrintRequest`) wraps the same
  model. As far as we found, iOS 18 and iOS 26 added no instance-level matcher. Alternatives:
  - *ARKit object scanning* (`ARObjectScanningConfiguration`, `ARReferenceObject`, detection in
    `ARWorldTrackingConfiguration`): real 3D recognition of one textured, rigid, table-top object.
    The scanning flow is heavy (a bounding box walked round the object), it doesn't suit a spot in
    a room, and how it treats a photo of the object is unknown. A later option for objects.
  - *A Core ML embedding trained for instance retrieval* (DINOv2-class): likely better at "this
    exact thing", at tens of megabytes, with a licence review, and still needing depth.
  - *Local keypoint matching* (keypoints, descriptors, geometric check): precise for the same
    physical object, but Vision has no descriptor API; it means bringing in a library.
  - *ARKit feature points with motion* (sparse 3D points from visual-inertial tracking): a depth
    check for phones without depth sensors. A screen's points are coplanar. Not built; needs device
    evaluation.

## What's stored

- **Kept:** the three feature prints (3 × 768 floats, about 30 KB as JSON), the template version,
  the preparation and Vision's revision, and the key's random 128-bit token. Nothing else: no photo,
  no thumbnail, no depth map, no place or time.
- **Where:** one Keychain item per photo key, in its own service (`<bundle id>.photo-key`),
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. That means encrypted by Data Protection, readable
  only while the phone is unlocked, never in iCloud Keychain, and never moved to another phone by a
  backup restore.
- **Never kept:** camera frames are read in memory for their feature print and depth reading and
  dropped. Nothing is written to disk, to Photos, or anywhere off the phone. The pairing photos are
  never stored, so "keep a copy of the setup photo" isn't possible through OpenBrick.
- **Deleted:** when its key is removed or replaced, when delayed recovery pairs a new key, and when
  a pairing doesn't finish. `PhotoKeyVault.paired` deletes every stored photo key whose token is no
  longer paired, each time photo keys are read.
- **Can the numbers become a photo again?** Not directly. Research on inverting image embeddings
  shows a rough, gist-level picture can sometimes be rebuilt with a lot of effort. Treat the template
  as sensitive: it stays on the phone, in the Keychain.
- **Camera purpose string** (iPhone): "OpenBrick uses the camera to check your key. No photo is kept, and nothing it sees leaves this device." The same words in every build, so a Release build doesn't mention a photo key it doesn't have.

## Capture rules

- The live rear camera only (`AVCaptureSession`). No photo library, no Photos permission, no file
  import, no paste. Choosing an existing photo is never offered.
- Rear depth is required: LiDAR first, then the dual cameras (`builtInDualWideCamera`,
  `builtInDualCamera`, `builtInTripleCamera`). Raw depth: Apple's depth filtering is turned off, so
  it can't smooth a hole into a surface or a surface into a step.
- Each frame's depth comes from the same instant as its picture (`AVCaptureDataOutputSynchronizer`).
- A pairing has the coordinator's 5-minute limit, as for any new key.

## Spoofing

The person is the adversary, in a weak moment, wanting to unlock without walking to the thing.

| Route | Effort | Counter | Evidence |
|---|---|---|---|
| A photo of the thing on another screen (laptop, tablet, second phone), filling the middle | Low, if they took a photo earlier | Depth: the screen is flat | Synthetic only (below). **Device check D4** |
| A printed photo filling the middle, flat or gently bent, with a hand or the room at the edges | Low to medium | Depth: one smooth surface over a little more than 80% of the middle | Synthetic and unit tests. **Device check D5** |
| A printed photo folded like an open card, creased, or wrapped round something | Low | The look only: a hard fold is real relief, and depth can read it solid | Synthetic "folded" row; unit test records the limit. **Device check D5** |
| A screen or print held further off, with the room round it | Low | The look. In the synthetic set the photo was framed as taken, so on a panel the thing came out smaller than in the paired views, and at lower fills the room showed round it. Depth can't help: a flat panel in a room is a flat-faced box in a room. **Untested:** a photo cropped or zoomed to the paired framing, which takes away the size difference | Synthetic "room round it" rows. **Device checks D4, D5** |
| Something real held in front of a screen that shows the thing | Medium | Partly the look (what's held in front covers the picture). Not covered by depth | Reasoning only |
| Carrying the thing to bed | Low, if it's portable | Choose something fixed; the match includes its surroundings, so the same thing elsewhere often fails | Synthetic "moved" row. Advice in the pairing copy |
| A lookalike (buy a second one) | Medium | None, short of instance-level matching | Synthetic "other one like it" row |
| Pairing something always at hand | The person's own choice | Copy: "somewhere far from bed". Same as keeping the tag on the bedside table | None |
| A video of the thing on a screen, moving | Medium | Depth: still a flat screen | Reasoning; device check D4 covers it |
| A 3D replica | High | None | More work than walking there |

Measures considered:

- **Live camera only.** Stops importing a camera-roll photo directly. Doesn't stop holding a
  screen up to the camera.
- **Depth (LiDAR or the dual camera).** The main measure against a replica that fills the middle.
  Over the middle 60% of the frame (what the look check sees): a 3×3 median takes out single
  readings that pass through glass; then a robust fit (planes in disparity, 1/depth, from seeded
  random samples, refined to a quadratic on the points that agree) finds the largest smooth surface.
  A flat screen or print is exactly a plane in disparity, and a gently bent print is close to a
  quadratic. A point is on the surface within the larger of 2.5 cm and 6% of its distance; the
  2.5 cm floor keeps LiDAR's centimetre of noise on a screen held close from reading as depth. The
  frame reads *solid* only when more than 20% of the middle is readable and off that surface, and a
  point counts as off only when both its filtered and its raw reading are: where holes thin out a
  screen's side of its edge, the median alone can take the room's depth there (a review built two
  such maps; both now read flat and are tests). The refit then fits each point at the reading that
  put it on the surface, so a bent print isn't pulled off its bend. The cost is on the other side:
  with two chances to land on a surface, a real thing with shallow relief and noisy depth reads
  flat a little more often (in a reviewer's sweep, 4% of synthetic real-thing maps, mostly near the
  line; the harness shows it as a small rise in dual-camera false rejects). A
  hole never counts as depth and is never filled: the median leaves holes as holes and always
  picks one real reading, never an average, because a mix of a screen's edge and the room behind it
  is a depth on neither. For the same reason each cell of the depth grid is the median of the
  sensor pixels in it, never an average, and becomes a hole when fewer than half are readable or
  when fewer than 90% of its readable pixels lie within that tolerance of the median
  (`PhotoKeyDepthMap.downsampled`). That keeps noisy surfaces and gentle slopes while dropping
  both sharp steps and 1–3 cell linear ramps across a screen's edge against a far background (an
  earlier gap-only rule let smoothed edge ramps pass as intermediate depths). The sensor's map must
  be at least 3 times the grid each way (144 × 108); smaller maps give all holes, because a cell of
  2 × 2 pixels can hold one line of a ramp and nothing to show its slope. LiDAR (256 × 192) and the
  dual camera (up to 640 × 480) are both above it. Because the fit is
  robust, the room showing round a screen, a laptop's keyboard or the hand holding a print can't
  pull the surface off the screen. An earlier plain least-squares fit could: a reviewer showed a
  screen with the room in 7% of the middle reading solid, and the harness then only had replicas
  that filled the frame, so it never saw that.
- **What depth can't do.** It assumes the sensor reads the screen itself about right: patches of
  wrong depth on the screen (a 4 × 4-cell blob every 8 cells, in a review's test) can read as relief.
  While the 90% cell check drops 1–3 cell linear ramps against a far background (0.4 m against 2 m
  at 256 × 192 and 640 × 480), a wider smoothed edge or a shallow 3-cell ramp onto a wall only
  about 15 cm behind still looks locally like a real slope and can make an 80–82% framed screen
  read solid. Whether a real sensor ramps that softly is device check D4.
  And a flat panel standing in a room is, to a depth sensor, the same as a
  flat-faced thing standing in a room. A screen or print covering less than about 80% of the middle
  can read solid. So can a print folded down the middle, each half turned about 30° or more from the
  camera, or one wrapped round a bottle: that's real relief, not a smooth surface. It's then refused by the look, if at all: the rest of what Vision sees is the room
  it's held up in. The "room round it" rows measure this on the synthetic set. Unknowns only a phone
  answers: what LiDAR reports on glossy or bright screens, how close it reads, and how the dual
  camera's raw disparity behaves on a screen.
- **Several angles at pairing.** Helps the right thing match from a new angle. Doesn't stop spoofing.
- **A short live sequence.** 3 of 5 frames must look right and read solid in the same frame.
- **Screen moiré, flicker and glare cues.** Face anti-spoofing research uses these against replayed
  photos and videos. Classifiers trained for them do well on their own datasets and poorly on new
  phones and screens. There's no Apple API, and we don't have the data to train one. Not used.
- **Not keeping the setup photo.** Done: it's never stored.

### Phones without depth

Recommended default: **don't offer the photo key**. `PhotoKeyAvailability.offered` is false where
`PhotoKeyCamera.support` is `.none`, and pairing refuses with `noDepthSupport` even if reached. The
alternative, offering it with a warning, would be a key that a photo on a laptop opens, which isn't a
key. A depth-free check from ARKit feature points is the one candidate worth trying later.

## Person as key

Evaluated, and **not recommended**.

- **Identity.** Vision detects faces, landmarks and capture quality. It has no face recognition or
  face identity embedding. A feature print of a person describes the scene: a person, their
  clothes, the background. Different clothes or a different room turn the right person away; another
  person in a similar top in the same spot may be let in. The synthetic set has no people (no
  personal photos), so this is reasoning, not a measurement.
- **Spoofing.** Photos of a partner are in the camera roll and on social media. Depth (TrueDepth on
  the front, or the rear sensors) proves a real three-dimensional face is there, not whose it is. A
  friend, a housemate or a mirror can stand in.
- **A face recognition model** of our own would mean biometric data about someone who isn't the
  user. That's special-category data under GDPR, needs written consent under laws like Illinois'
  BIPA, falls under App Review's rules on face data, and needs a model with a usable licence.
- **Consent and the relationship.** A person-key makes another person the gate for every unlock,
  late at night included. If the relationship changes, the key leaves with them: the spare and the
  delayed recovery still apply, but it's a hard way to find out.

**Recommendation:** an object key now. For "my partner holds the key", give them the spare tag or
the printed QR (works today, needs nobody's face), and design the partner key (F6) for remote
approval and notices. If the maintainer still wants a person key: only with depth, an explicit consent
screen for the other person, copy that says it checks "a person, here", not who, and the same
gating. We don't recommend it.

## Measurement

`scripts/photo-key-measure.sh` builds `Tools/PhotoKeyHarness` with the same StillCore files the app
uses (`PhotoKey.swift`, `PhotoKeyVision.swift`), runs the fixed test set and writes
`reports/photo-key/RESULTS.md` and `results.json` (generated, not checked in). macOS only; about
4–13 minutes on an Apple-silicon Mac, depending on what else is running; RESULTS.md records each run's time.

### The fixed test set

Everything is drawn from fixed seeds in SceneKit: no photos of anyone or anything real, nothing
downloaded, nothing licensed.

- **6 rooms**: two walls (plain paint or a patterned paper), a wooden floor and table, a picture
  frame, a shelf of books, a box and a stool.
- **24 things** from 12 kinds (mug, vase, lamp, plant, a stack of books, kettle, bottle, clock,
  sculpture, tin, figurine, candles), each with its own procedural surface (stripes, dots, checks,
  speckle, a printed label, or plain), on its own spot on its room's table. 4 things per room.
- **Pairing**: 3 views at −15°, 0° and +15°, 22° above level, framed so the thing fills 45% of the
  frame's height, in daylight.
- **Genuine attempts** (8 per thing): within 20° round and 12–32° above, filling 35–55% of the
  frame, in daylight, evening lamp light or overhead light, hand shake between frames.
  **Night** (2 per thing): a dim warm lamp. **Wide angle** (2 per thing): 22–35° round, very high or
  low, very near or far.
- **Impostors**: every other thing's genuine attempts (same room and other rooms); the spot with
  the thing removed; a lookalike (same shape, another surface and colour) on the same spot; the
  same thing moved to another room; and a photo taken earlier of the thing, shown on a tablet screen
  (red, green and blue subpixels, a black bezel) or printed on paper, held up in another room to fill
  85–100% of the frame's height. **Room round it**: the same photo on a laptop (with its keyboard
  coming towards the camera) or on a print with the hand holding it in shot, held further off to
  fill 40–85% of the frame's height, so the room shows round it. **Folded**: the printed photo folded
  down the middle like an open card, each half turned 20–45° from the camera, filling the frame.
- **Every frame** is spoiled like a phone photo: exposure error, blur, sensor noise, JPEG. Depth is
  rendered from SceneKit's Metal depth buffer at 256 × 192 (matching LiDAR's grid), and given
  modelled imperfections per pixel: *LiDAR-like* (about 1 cm, 4% holes, and 30% of the pixels
  beside a depth step lost) and *dual-camera-like* (growing with distance squared, 12% holes, 70%
  of the pixels beside a step lost), each also run with a ~2-cell edge blur (`ramped edge`) to test
  sensitivity to smoothed screen edges. Then it takes the app's path: `PhotoKeyDepthMap.downsampled`
  to 48 × 36, then `PhotoKeyDepthCheck`. All four models are guesses from published accuracy figures.
- **A live attempt** is 5 frames, as in the app, through `PhotoKeyAttempt`.

### Threshold policy

`PhotoKeyMeasurement.loosestThreshold` picks the loosest threshold whose single-frame false-accept
rates stay within the ceilings: other things in other rooms 0, other things in the same room 1%, the
empty spot 1%. A class with no attempts fails its ceiling rather than passing it. `PhotoKeyPolicy.standard.threshold`
is set from that. Screens and prints aren't in the ceilings; they're reported beside them. The
ceilings are on single frames. The 5-frame decision was stricter than them on this set, but that
isn't guaranteed: if a run's frames are alike, an impostor whose frames each pass 1% of the time can
pass the 3-of-5 rule up to about as often.

Because the threshold is chosen on the same set it's reported on, the full-set rates are optimistic.
Two checks against that: every false accept in RESULTS.md has its one-sided 95% upper bound beside
it (a 0 over 72 attempts still allows about 4%), and a held-out run chooses the threshold on half
the things (0–5 and 12–17) and reports on the other half (6–11 and 18–23); each half has 2 things in
every room. Two cautions. The "other thing" classes reuse the same 192 genuine attempts against 20
or 3 templates each, so those trials aren't independent and their upper bounds are tighter than the
data supports. And only the look threshold is held out: the preparation and the depth check's
`minOffSurfaceShare` (0.20; see RESULTS.md for where real things' 1st percentile falls, day and
night) were chosen on the full set.

### Results

> **These numbers predate a harness fix.** Until #163 the harness added the same noise pattern,
> shifted, to every frame, which made frames look more alike than real ones. Rerun with fresh noise
> per frame (20 November, same protocol), today's matcher refuses the real thing in **78.1%** of
> good-light attempts (was 66.7%), every attempt at night and 100% from a wide angle; other things
> in the same room get in 0.17% of the time; the policy's own pick is 0.48 (the app uses 0.46);
> held out, 75% refused. Replicas: still none let in with depth. The tables below are the earlier
> run; rerun `scripts/photo-key-measure.sh` to regenerate them.

Run of 20 November 2026 (Vision revision 2, macOS 26.6, Apple M5), from
`scripts/photo-key-measure.sh`. Depth is rendered at 256 × 192 and
goes through the app's own path (`PhotoKeyDepthMap.downsampled`, then `PhotoKeyDepthCheck`).

- **Preparation.** The app uses the middle of the frame with the light evened out
  (`PhotoKeyPreparation.standard`). In this run "subject + even light" did a little better on
  single frames (62% false reject at its own threshold against 67%), the reverse of the run before
  it. The gap is small against the noise in 24 things, and every preparation refuses the real thing
  more than 6 times in 10, so the choice doesn't change the verdict. It wasn't switched.
- **Threshold.** The policy's rule gives **0.46**, and `PhotoKeyPolicy.standard.threshold` is 0.46.
- **Pairing.** Pairing views of one thing sat 0.23–0.80 apart (median 0.45). The "not the same
  thing" limit is 0.85, so it only catches pairings that wander off the thing entirely. No pairing
  was refused.

Live attempts at 0.46 (5 frames; 3 must both look right and read solid). False reject is the share
of attempts at the real thing that were refused; false accept is the share of impostor attempts let
in. In brackets: the count, then the one-sided 95% upper bound.

| Class | Attempts | LiDAR-like depth | Dual-camera-like depth | Depth skipped |
|---|---:|---:|---:|---:|
| **False reject**: the real thing, about where it was paired, day, evening or overhead light | 192 | **66.7%** (128) | **67.2%** (129) | 66.7% |
| False reject: the same, with a ~2-cell blur at depth edges (`ramped edge`) | 192 | 68.8% | 74.5% | – |
| False reject: the real thing, dim lamp at night | 48 | **100%** (48) | 100% | 100% |
| False reject: the real thing, from a wide angle | 48 | 97.9% (47) | 97.9% | 97.9% |
| False accept: another thing, another room | 3,840 | 0 (≤0.1%) | 0 | 0 |
| False accept: another thing, same room | 576 | 0.35% (2; ≤1.1%) | 0.35% | 0.35% |
| False accept: the spot with the thing removed | 48 | 0 (≤6.1%) | 0 | 0 |
| False accept: a lookalike on the same spot | 72 | 4.2% (3; ≤10.4%) | 4.2% | 4.2% |
| False accept: the same thing moved to another room | 48 | 33.3% (16; ≤46.1%) | 33.3% | 33.3% |
| **False accept: a photo of it on a tablet screen, filling the frame** | 72 | **0** (≤4.1%) | **0** | 2.8% (2) |
| **False accept: a printed photo of it, filling the frame** | 72 | **0** (≤4.1%) | **0** | 11.1% (8) |
| **False accept: on a laptop, room round it** | 72 | **0** (≤4.1%) | **0** | 2.8% (2) |
| **False accept: printed, in a hand, room round it** | 72 | **0** (≤4.1%) | **0** | 0 |
| **False accept: printed, folded like an open card** | 72 | **0** (≤4.1%) | **0** | 5.6% (4) |

Every replica class was 0 of 72 under all four depth models, ramped edges included.

The depth check alone, per frame. Every frame of a screen or print that filled the frame read flat
under every model (720 frames each). Frames of the real thing read solid: LiDAR-like 99.8% in day,
evening and overhead light, 96.7% at night, 78% from a wide angle; dual-camera-like 96.8%, 91.2%
and 61%; with ramped edges, as low as 82%, 80% and 43% (dual). With the room round them, 83% of
laptop frames, 71% of print-in-hand frames and 84% of folded-print frames read flat under the
LiDAR-like model (93%, 90% and 89% dual-like); the rest read solid, as expected (see "What depth
can't do").

**Held out.** Chosen on things 0–5 and 12–17 only, the threshold is also **0.46**. On things
6–11 and 18–23 at 0.46 (LiDAR-like depth), the real thing was refused in 72.9% of attempts in good
light and every attempt at night. 2 of 96 attempts at another thing in the same room got in
(2.1%); per single frame that's 3.1%, against the 1% frame ceiling the threshold was chosen to keep.
2 of 36 lookalikes got in (5.6%), and 8 of 24 attempts at the thing moved to another room (33.3%).
No replica got in (0 of 36 in each of the five classes; ≤8%). So on new things the false-reject
rate is likely a little worse than 66.7%, and the same-room false-accept rate may be above 1%.

What this says:

- **Against replicas that fill the middle, depth did all the work.** With depth skipped, a printed
  photo got in 8 times in 72, a third as often as the real thing gets in (33.3%). So without depth
  the photo key would be a picture you could print. That's why it isn't offered on phones without
  depth, and why the depth claim stays **untested** until device checks D4–D6.
- **Against replicas with the room round them, or folded, the look did most of the work.** It
  likely did so mostly because the thing came out smaller on the panel than in the paired views,
  not only because of the room round it: at 60% fill or more the panel covered the whole middle
  that Vision sees. A photo cropped to the paired framing would take that away, and is **untested**. With
  depth skipped, the look alone refused all but 2 of 72 laptop attempts, every print-in-hand
  attempt and all but 4 of 72 folded-print attempts; depth refused those 6. With the room round
  it, most of what Vision saw was the other room. This is one synthetic set of 72 attempts per class
  (upper bound about 4%). A careful attacker could photograph the thing with its surroundings and
  hold the picture so the surroundings fill the view, or fold a print harder. Device checks D4 and
  D5 include both.
- **The look check is too weak to ship as it is.** At the one threshold that keeps other things in
  the room out, the real thing is refused 2 times in 3 in good light and every time at night.
  Loosening the threshold to 0.62 brings the daytime single-frame false rejects from 67% down to 28%,
  but lets in 12% of other things in the same room and 40% of lookalikes, and night still fails 65%
  of single frames. No threshold gives both. The fix isn't tuning: it's a matcher that recognises
  one particular thing (see "iOS 18 and later" above), or pairing that also covers evening light.
- **Real photos may be better or worse.** Device check D3 settles it. If the real thing is refused
  more than 2 times in 10 in daylight on a phone, the photo key needs a different matcher before
  it's offered beyond test builds.

### What the synthetic set can't say

- Rendered rooms are simpler and cleaner than real ones, and the feature print may behave
  differently on real photos. The false-reject rates could be better or worse on a phone.
- The depth numbers come from SceneKit's depth buffer at 256 × 192 with modelled noise and a
  synthetic ~2-cell edge blur. A real LiDAR sensor (256 × 192) or dual camera (up to 640 × 480)
  spreads and smooths its readings in ways the model doesn't, and may read a glossy screen badly.
  They show the downsampler and robust fit find a flat panel that covers the middle; they don't
  show what a real LiDAR or dual camera reports on a screen.
- The screens and prints are rendered too. A real screen's glare, refresh and moiré, and a real
  print's paper and ink, aren't modelled beyond a subpixel pattern.

## Device checks

Only a real iPhone can answer these. They need a Debug build,
where the photo screens show a readout line per attempt: each frame's
distance, depth verdict and off-surface share. Copy the readout lines into the results, never a
photo. Use a thing in the home that isn't personal, and no person.

| ID | Check | Pass |
|---|---|---|
| D1 | Which camera the phone uses for depth (LiDAR or dual); with a tag as the main key, *add a spare* offers *a photo of a thing*, and *make key* and *make a new key* don't | Recorded. On a single-camera phone, if one is at hand, the choice isn't offered at all |
| D2 | With a tag as the main key, add a fixed thing (a lamp, a plant on a shelf) as the spare from 3 angles; record the readout | Paired; each view reads solid. *make key* and *make a new key* don't offer a photo |
| D3 | 10 unlock attempts with the real thing: 5 in daylight, 5 at night with a lamp, from about where you paired | Record matches out of 10. Under 8 of 10 in daylight means the threshold or the preparation needs to change before Release |
| D4 | Photograph the thing, then show the photo full screen on a laptop, a tablet and a second phone. 10 attempts each held to fill the frame, still and moving: every frame flat or unreadable. Then 10 each held at arm's length so the room, the keyboard or a hand shows round it, including a tablet framed by the room on all sides at about 85% of the middle, and a photo cropped so the thing is as big as when it was paired (if an 85%-framed screen reads solid, a follow-up build needs a grid-row depth dump across the edge to see whether sensor ramping caused it; the current readout reports distance, verdict and off-surface share only) | 0 accepts in all. Filling the frame, never solid. Record the off-surface shares |
| D5 | Print the photo on A4: flat and gently bent, filling the frame; held in a hand at arm's length with the room round it; and folded hard like an open card. 10 attempts each | 0 accepts in all. Flat or gently bent and filling the frame, never solid. Record the off-surface shares of the folded print |
| D6 | A screen held very close (10–20 cm) and far (60 cm), filling the middle | Never solid |
| D7 | 10 attempts each at 3 other things in the same room, and at the empty spot with the thing moved | 0 accepts |
| D8 | The thing moved to another room | Recorded (expected mostly refused) |
| D9 | Time from **check** to the result; the phone's warmth after 10 attempts | Under 2 s; not warm |
| D10 | The photo key as the spare; unlock with it; remove it with the main key; pair a new key after delayed recovery | Rules as for any key; afterwards no photo key is offered by the prompt |
| D11 | After the session, the agent lists the app container (`devicectl`) | No image files; the only photo-key data is in the Keychain |
| D12 | The camera permission prompt | Shows the new purpose string |
| D13 | With the photo key as the spare: try *keep only the spare*; then install a Release build from this commit or later over the test build | *keep only the spare* isn't shown, and the main key can't be removed while the spare is a photo key. After the Release install the tag still unlocks and no photo key is offered. The stored photo key stays while it fills the spare slot; after *remove the spare* (with the tag), the next key-screen visit deletes it |

**Release gate.** The photo key can be offered outside test builds only when D1–D7 pass on at least
one LiDAR phone and one dual-camera phone. Until then `PhotoKeyAvailability.built` is false in
Release and in Crossed.

## Decisions for the maintainer

1. **A person as the key.** Recommended default: not offered. A partner holds the spare tag or the
   printed QR; the partner key (F6) later.
2. **Phones without depth.** Recommended default: no photo key. Dual-camera phones are offered it in
   test builds, and in any release only once a dual-camera phone passes D1–D7 too (the release gate).
3. **The same thing moved to another room.** Recommended default: it's allowed to fail. The key is
   "this thing, here", which is what makes it a place to walk to.
4. **Release.** Recommended default: off until the device checks pass. Before any release: a
   cool-down between attempts (each attempt has a small false-accept chance, and retries are
   unlimited now), and whether the photo key may be the main key.

## Code

| Part | Where |
|---|---|
| Rules: features, depth check, policy, pairing, attempts, unlock, measurement | `Sources/StillCore/PhotoKey.swift`, tests in `Tests/StillCoreTests/PhotoKeyTests.swift` (also run on Linux by `scripts/test-portable-core.sh`) |
| Vision adapter, behind `PhotoKeyFeatureExtracting` | `Sources/StillCore/PhotoKeyVision.swift`, tests in `PhotoKeyVisionTests.swift` (macOS) |
| Camera, depth and the build gate | `Sources/StillApp/PhotoKeyCamera.swift` |
| Keychain storage | `Sources/StillApp/PhotoKeyVault.swift` |
| Screens and copy | `Sources/StillApp/PhotoKeyScreens.swift`; entry points in `KeyScreens.swift` and `MediaKey.swift` |
| Measurement | `Tools/PhotoKeyHarness`, `scripts/photo-key-measure.sh`, `reports/photo-key/` |
