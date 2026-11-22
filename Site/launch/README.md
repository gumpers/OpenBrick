# Launch kit

Prepared for a launch that has not happened. Nothing in this folder is
published. Release claims remain conditional: the on-device filter has not run
on an iPhone and there is no live App Store listing. OpenBrick is free.

| File | What |
| --- | --- |
| `CAMPAIGN.md` | Campaign copy in the site's voice, for review. |
| `../src/pages/launch.html`, `*.launch.html` | The launch site. |


## Seeing the launch site without launching

```sh
OUT_DIR=.build/launch-draft/dist SITE_MODE=launch-draft node build.mjs
```

A draft has a banner on every page, is always `noindex`, refuses a `siteUrl`,
never links to the App Store and shows undecided values in `[brackets]`. It is
for reading, not hosting.

## The gate

`mode: "launch"` in `site.config.json` builds the real thing, and the build
refuses unless all of this is in the config file (not the environment):

- `siteUrl`, the operator, a support email and the privacy contact details;
- `launch.appStoreUrl`, a real `https://apps.apple.com/…/id…` address;
- `launch.minimumIos`;
- `launch.sourceUrl`, the https address of the public repository,
  `launch.sourceLicence` (MIT, Apache-2.0 or MPL-2.0), and the shipped
  `launch.sourceRevision` commit;
- every applicable `launch.confirmed.*` flag set to `true`, with `by` and `on` filled in. The Brick flags are applicable when `comparison.show` is true.

After rendering, the build reads every page again and stops if one still talks
about unfinished work, shows a bracket, shows a running count, says "free
forever", or names Instagram anywhere but the "not supported" answer. Nothing
is written unless every page passes.

## What each claim rests on

Each flag is a person saying "I checked this". Set one only when it is true.

| Claim on the launch site | Flag | What has to exist first |
| --- | --- | --- |
| Blocks explicit photos and videos inside the official X app; what gets bricked and what is left alone; "on your phone"; the certificate is limited to X media | `xFilterVerifiedOnIphone` | The shipped build doing this on a physical iPhone with the official X app, checked against each sentence. |
| "Get it on the App Store", the minimum iOS version | `appStoreListingLive` | An approved, public listing at `appStoreUrl`. |
| Everything else: "free", the writable NDEF key, Screen Time closing X, no account, no ads, nothing uploaded | `siteClaimsMatchShippedBuild` | A read of every page against the build that is on the store, including tested tag compatibility. |
| "Open source", "the source is public under the … licence", the Read the source button | `sourceRepoPublic` | A public repository at `sourceUrl` that holds the code of the shipped build, under the licence named in `sourceLicence`. Today the repository is private. |
| The OpenBrick name and overall identity | `nameCleared` | App Store and trademark checks are complete, covering the name and the overall look in every mode. |
| Everything in the Brick column | `brickFactsChecked` | Someone has reread getbrick.com that day and updated `comparison.*` (prices, currency, source, `checkedOn`). |
| The optional Brick comparison and its visual treatment | `comparisonApproved` | The comparison and associated campaign have passed the legal review. |

`comparison.*` sits outside `launch` because the preview can print it when
`comparison.show` is enabled. The
build checks it when the comparison is enabled in a public preview or launch build.
A public preview also requires the reviewer (`by`) and confirmation date (`on`),
with `comparison.checkedOn` matching that date. Known currency prefixes must
match the declared currency (for example `US$` for `USD`). Local noindex
comparison builds are review artifacts; they are not cleared for publication.
