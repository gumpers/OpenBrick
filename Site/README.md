# Landing page

> **The live site for openbrick.dev is [`openbrick.dev/`](openbrick.dev/README.md)**, a separate static page for the app-lock v1. The build described below is the earlier media-filter site and is not deployed.

The website for the iPhone app in this repo: a home page, a privacy page, a
404, and the two pages the App Store listing needs, a support page and the
app's privacy policy. Plain HTML and CSS with a little JavaScript, built by one small Node
script. No framework, no npm packages, no fonts or scripts loaded from anyone
else, no cookies, no analytics.

**Status: built locally. Not deployed anywhere.** The default build is a
truthful pre-release preview; a launch version exists behind a gate (see
"Modes"). The waitlist
form is in preview mode, so it sends and stores nothing. The support page and
the app privacy policy are left out of the build until 2 settings are filled in
(see "The App Store pages").

## The name

"OpenBrick". It's written in one place,
`site.config.json`, and the build fails if it appears as a literal in any
template. To rename, change `name` there and run `scripts/screenshots.sh`,
which redraws the screenshots. The social cards carry the drawn wordmark
(`Native/Design/brand/export_brand.py`), so a rename needs new art too.

The example waitlist handler reads the same file. This README, `launch/`, the
handler's README and the docs are the only other places the name is typed.

## Modes

`mode` in `site.config.json`, or `SITE_MODE`:

| Mode | What it builds |
| --- | --- |
| `preview` (default) | The pre-release site: "in development, nothing to download yet". |
| `launch-draft` | The launch site for review: banner on every page, `noindex`, no App Store link, undecided values in `[brackets]`. Refuses a `siteUrl`. |
| `launch` | The launch site. Refuses to build until every launch setting and confirmation in the config file is filled in, then re-reads every page for unfinished wording, counters and unsupported apps. |

```sh
OUT_DIR=.build/launch-draft/dist SITE_MODE=launch-draft node build.mjs
```

The gate, the claims each confirmation stands for and
the campaign copy are in [`launch/`](launch/README.md). Pages carry
`mode: preview` or `mode: launch` in their front matter; pages with neither
are built in both.

## Run it

Needs Node 20 or later. Nothing to install.

```sh
cd Site
node build.mjs            # writes dist/
node scripts/serve.mjs    # http://127.0.0.1:4173
```

## What's where

```
site.config.json     name, site URL, waitlist endpoint, privacy details
build.mjs            templates in, static files out
src/layout.html      head, masthead, footer
src/pages/           preview: index, support, privacy-app; launch: launch,
                     support.launch, privacy-app.launch; both: privacy, 404
launch/              the launch gate and campaign copy
test/                build.test.mjs, the checks on what the build leaves out
src/assets/          site.css, site.js, favicon, social cards, touch icon, photo credits, brand/ (the hero's brick wall)
scripts/             serve.mjs, contrast.mjs, screenshots.*
screenshots/         PNGs from the recorded preview/draft/comparison runs
waitlist-worker/     example handler for the form, with tests (not deployed)
dist/                build output (ignored by git)
```

## Settings

Set these in `site.config.json`, or as environment variables on the host, which
win over the file.

| Key | Variable | What it does |
| --- | --- | --- |
| `name` | `PRODUCT_NAME` | The product name, everywhere. |
| `mode` | `SITE_MODE` | `preview`, `launch-draft` or `launch`. See "Modes". |
| `comparison.*` | | What the optional Brick comparison says: prices, currency, source and `checkedOn`. It is off by default and requires legal clearance before launch. |
| `launch.*` | | Launch settings and confirmations. Read from the file only, never the environment. `SITE_CONFIG` can point at another file. |
| | `OUT_DIR` | Where to write, instead of `dist`. |
| `siteUrl` | `SITE_URL` | The public address, no trailing slash. Empty means a preview build: every page is `noindex`, `robots.txt` disallows everything and there are no canonical links. |
| `waitlistEndpoint` | `WAITLIST_ENDPOINT` | Where the forms post. Empty means preview mode. |
| `privacy.operator` | `PRIVACY_OPERATOR` | Who is responsible for the waitlist data, and who makes the app. The 2 App Store pages are signed with it. |
| `privacy.contactEmail` | `PRIVACY_CONTACT_EMAIL` | Where privacy requests go. |
| `privacy.siteHost` | `PRIVACY_SITE_HOST` | The company hosting the site. |
| `privacy.waitlistHost` | `PRIVACY_WAITLIST_HOST` | The company storing the list. |
| `privacy.emailProvider` | `PRIVACY_EMAIL_PROVIDER` | The company sending the emails. |
| `privacy.lastUpdated` | `PRIVACY_LAST_UPDATED` | The date shown on the privacy page. |
| `app.supportEmail` | `APP_SUPPORT_EMAIL` | The address on the support page and the app privacy policy. Empty until the maintainer chooses one. |
| `app.policyVersion` | `APP_POLICY_VERSION` | The app version the 2 pages describe. `1.0`. |
| `app.policyUpdated` | `APP_POLICY_UPDATED` | The date on the app privacy policy. |
| | `REQUIRE_APP_PAGES` | Set to `1` and the build fails if the 2 App Store pages would be left out. |

## The App Store pages

App Store Connect asks for a privacy policy URL and a support URL
Both are pages here:

| Page | Path | Source |
| --- | --- | --- |
| Support | `/support/` | `src/pages/support.html` |
| App privacy policy | `/privacy/app/` | `src/pages/privacy-app.html` |

`/privacy/` stays as it was: the website and the waitlist.

**The build leaves both pages out until `privacy.operator` and
`app.supportEmail` are set.** A support page with no address on it, or a policy
nobody has signed, shouldn't be something a deploy can publish by accident.
While they're out, nothing links to them, the sitemap doesn't list them, and
the build's last line says which settings are missing. Both pages are built
together or not at all, since each links to the other. Once the 2 settings are
in, the footer of every page links to both.

For the deploy that App Review will read:

```sh
REQUIRE_APP_PAGES=1 node build.mjs    # fails if either page would be missing
```

The URLs to give App Store Connect are then `<siteUrl>/privacy/app/` and
`<siteUrl>/support/`, with the trailing slash. The first also goes into the
app's build as `CROSSED_PRIVACY_POLICY_URL`. No domain is written anywhere in
the repo.

The policy text follows `docs/PRIVACY.md`. The support page's steps and answers
come from the app's own wording. If one changes, change the other.

Both pages describe version 1.0, which locks apps with a physical key and
filters nothing. The home page describes the media filter, which is still in
development. Each of the new pages says so, and `/privacy/` points to the app
policy. The home page itself hasn't been changed: whether it should mention 1.0
before the app is submitted is the maintainer's call.

## The waitlist

With no `WAITLIST_ENDPOINT` the form is in **preview mode**: it checks the
address, shows "Preview only: nothing was sent", makes no request and stores
nothing, in the browser or anywhere else. The page says so under the form.

With an endpoint, the form posts `email` (and an empty honeypot field,
`company`) to `<endpoint>/subscribe`, and the delete form on the privacy page
posts to `<endpoint>/delete-by-email`. The page's content security policy only
allows connections to that one origin.

**The build refuses to set an endpoint until every `privacy.*` field is filled
in.** Email addresses are personal data, and the privacy page has to name who
holds them before any are collected.

`waitlist-worker/` is an example handler: double opt-in, a honeypot, rate
limiting, no IP storage and three ways to delete. Provider options and costs
are in [its README](waitlist-worker/README.md). It is not deployed.

## Checks

```sh
node build.mjs                                      # fails on a stray name, a bad URL, an unnamed data holder
node --test test/build.test.mjs                     # the App Store pages: left out, built, and never half built
node scripts/contrast.mjs                           # colour tokens against WCAG AA, both schemes
node --test waitlist-worker/test/worker.test.mjs    # the example handler (Node 22.13 or later)
scripts/screenshots.sh                              # screenshots, an axe pass, and a check that no request leaves the site
```

Last run, 13 November 2026, after the pricing and council fixes:

- Build tests: 24 pass, including refusal of mismatched
  comparison currency, missing reviewer/date, stale facts and unfinished launch settings.
- Contrast: every pair passes AA in both schemes. JavaScript and shell syntax
  checks and `git diff --check` pass.
- Worker tests: not rerun; the worker wasn't changed.
- Preview: home, privacy and 404; separately, support and app privacy with the
  example identities below. Desktop/mobile, light/dark; axe 0 violations in
  both passes and no request left the site.
- Launch draft: home, privacy and 404; separately, support and app
  privacy with the same example identities. Desktop/mobile, light/dark; axe 0
  violations in both passes and no request left the site.
- Optional comparison: home, privacy and 404, desktop/mobile, light/dark;
  axe 0 violations and no request left the site. This noindex review config
  has `comparison.show: true`; it does not record legal approval.
- Both NFC photos are forced to load and decode before each whole-page shot;
  missing or broken images fail the run.

Not checked: a real iPhone, Safari, a screen reader, or keyboard-only use by a
person. The demo switch uses `:has()`; browsers without it don't show the
switch and keep the wall in place.

## Screenshots

```sh
scripts/screenshots.sh
```

This builds the site and photographs it with Chromium in the official
Playwright image (`mcr.microsoft.com/playwright:v1.65.0-noble`, about 3.6 GB).
The container has a unique name (`landing-shots-<pid>-<time>`), publishes no
ports and is removed when the run ends. Playwright and axe-core are installed
inside the container only; nothing is added to the repo or the host.

**The PNGs in `screenshots/` are regenerated by the screenshot script.** Rerun the
script to replace them. To photograph the launch draft without replacing the
preview captures, use:

```sh
SCREENSHOT_MODE=launch-draft \
SCREENSHOT_OUT_DIR=.build/launch-draft/dist \
SCREENSHOT_SHOTS_DIR=screenshots/launch-draft \
SCREENSHOT_PREFIX=draft- scripts/screenshots.sh
```

The optional Brick comparison is rendered and checked separately from the
default preview. Its review captures are in `screenshots/comparison/`; the
temporary config used to make them is intentionally ignored. It is a copy of
`site.config.json` with only `comparison.show` changed to `true`. Recreate it from `Site/` with:

```sh
mkdir -p .build
node --input-type=module -e 'import fs from "node:fs"; const c=JSON.parse(fs.readFileSync("site.config.json")); c.comparison.show=true; fs.writeFileSync(".build/comparison-config.json", JSON.stringify(c,null,2));'
```

Then run:

```sh
SCREENSHOT_CONFIG=.build/comparison-config.json \
SCREENSHOT_OUT_DIR=.build/comparison/dist \
SCREENSHOT_SHOTS_DIR=screenshots/comparison \
SCREENSHOT_PREFIX=comparison- scripts/screenshots.sh
```

**About the type in these pictures.** The site uses system fonts: Helvetica
Neue for headings and San Francisco for text on Apple devices, the platform
sans elsewhere. Linux has neither, so the container's stand-in fonts appear in the
pictures and the real thing looks a little different.

In `screenshots/`:

| File | What |
| --- | --- |
| `home-desktop-light.png`, `home-desktop-dark.png` | Home, 1440 wide, full page |
| `home-mobile-light.png`, `home-mobile-dark.png` | Home, 390 wide at 2x, full page |
| `home-*-top.png` (4 files) | The same, first screen only |
| `privacy-{desktop,mobile}-{light,dark}.png` | Privacy page |
| `404-{desktop,mobile}-{light,dark}.png` | Not-found page |
| `waitlist-invalid-*.png`, `waitlist-preview-*.png` | The form with a bad address, and in preview mode |
| `questions-open-desktop-light.png` | A question, opened |
| `support-{desktop,mobile}-{light,dark}.png` | Support page |
| `support-answers-desktop-light.png`, `support-answers-mobile-dark.png` | Its questions, all open |
| `app-privacy-{desktop,mobile}-{light,dark}.png` | App privacy policy |

The launch-draft directory uses the same filenames with a `draft-` prefix and
is kept separate because the draft is noindex and must never be mistaken for a
published page.

The last 3 rows are only photographed when the pages are in the build. Those in
the repo were taken with stand-in values, "OpenBrick example operator" and
`support@example.invalid`, which are not anyone's real details. The capture
configs also use `privacy@example.invalid`, "Example hosting provider",
"Example waitlist provider", "Example mail provider", policy version `1.0`
and the date 13 November 2026. All confirmations stay false, the site URL and
waitlist endpoint stay empty. Create `.build/screenshot-preview-app-pages.json`
and `.build/screenshot-launch-draft-app-pages.json` from the shipped config
with those values and the corresponding mode, then run:

```sh
SCREENSHOT_CONFIG=.build/screenshot-preview-app-pages.json \
  ONLY=support,app-privacy scripts/screenshots.sh
SCREENSHOT_CONFIG=.build/screenshot-launch-draft-app-pages.json \
  SCREENSHOT_MODE=launch-draft SCREENSHOT_OUT_DIR=.build/launch-draft/dist \
  SCREENSHOT_SHOTS_DIR=screenshots/launch-draft SCREENSHOT_PREFIX=draft- \
  ONLY=support,app-privacy scripts/screenshots.sh
```

`SCREENSHOT_CONFIG` may be absolute; relative paths are resolved from `Site/`
on both the host and container. The selected file is mounted read-only.

`ONLY` takes a comma-separated list of file-name prefixes, and the axe pass then
covers just those pages. Run `node build.mjs` afterwards, so `dist/` doesn't
keep the stand-in values.

The social cards `src/assets/og.png` and `og-launch.png` (1200 by 630, the same
image for preview and launch), the touch icon `src/assets/apple-touch-icon.png`
and the hero's brick wall `src/assets/brand/hero-light.svg` and `hero-dark.svg`
are the brand's direction A (`docs/design/BRAND-SYSTEM.md`). They're drawn by
`Native/Design/brand/build_brand.py` and `export_brand.py`, not by this script.

## Deploying

Nothing is deployed. `vercel` is installed on this machine but logged out;
`netlify` and `wrangler` aren't installed. Logging in or making an account is
The maintainer's call, so no preview URL exists yet.

The site is static: build command `node build.mjs`, output folder `dist`. It
assumes it's served from the root of a host name (links start with `/`), so
GitHub Pages under `/<repo>/` won't work without a custom domain.

All three hosts below serve a site this size on their free plans. The build
writes `_headers` (read by Cloudflare Pages and Netlify) and `vercel.json`
(read by Vercel) with the same security headers; neither file has been tried
on its host yet.

**For a preview URL**, from `Site/`, after logging in:

```sh
node build.mjs

# Vercel. No --prod flag: that is what makes it a preview.
vercel login
vercel deploy dist

# or Cloudflare Pages, to a preview branch
npx wrangler@4 login
npx wrangler@4 pages project create <project> --production-branch main
npx wrangler@4 pages deploy dist --project-name <project> --branch preview

# or Netlify. A draft URL unless --prod is given.
npx netlify-cli login
npx netlify-cli deploy --dir dist
```

Read the output before sharing the link: it should say "Preview" (Vercel),
show a `preview.` address (Cloudflare) or say "draft" (Netlify). Preview URLs
are public to anyone who has the link. With `SITE_URL` unset, the pages are
`noindex`.

Vercel also offers `vercel deploy --temporary`, which needs no login and makes
a deployment that can be claimed later. It wasn't used, because it still
publishes the site to a public address.

**For production**, set `SITE_URL` (and, if the waitlist is on, the endpoint and
privacy fields) in the host's environment, connect the domain, and deploy. That
is not something to do before the name is settled. The preview build checks
name clearance only when a public comparison is enabled; for other previews,
withholding publication until the name is cleared is a release-process rule,
not a build guarantee. A noindex comparison is still a review artifact and
must not be shared publicly without approval.

## What needs the maintainer

| | |
| --- | --- |
| **The name** | "OpenBrick" hasn't been checked. Renaming is a 1-line change, but the domain, the social cards and the sending address all follow from it. |
| **A hosting account** | Cloudflare Pages, Vercel or Netlify. Free for this. Vercel's free plan is for non-commercial use, which is worth reading against a free app before choosing it. |
| **A domain, and DNS** | Costs money each year; not priced here. Pointing it at the host is a DNS change. |
| **Whether to run a waitlist at all** | It means holding a list of email addresses and being the named person responsible for it. The alternative is a page that says "not yet" and collects nothing. |
| **A waitlist provider** | If yes: see `waitlist-worker/README.md`. The example is free at this size, but needs 2 accounts and SPF and DKIM records in DNS. |
| **The App Store pages** | Set `privacy.operator` and `app.supportEmail`, read both pages, and deploy with `REQUIRE_APP_PAGES=1`. The app privacy policy hasn't been reviewed by a lawyer either. The support page's Settings wording and its "make a new key" step are unproven on a phone. |
| **Privacy details and a legal read** | Operator name, contact address and the 3 companies' names. The privacy page was drafted from how the code behaves and assumes the operator is in Australia. It hasn't been reviewed by a lawyer. |
| **Any spend** | None has been made and none is needed for a preview. |
| **A look on a real iPhone** | The screenshots use stand-in fonts and Chromium. |

## What the pages claim, and why

**Preview.** The on-device filter is in development, not shipped, so the home
page says so at the top and never offers a download. Where the docs say
something is unproven, the page does too:

- X only. Instagram "follows only if it is verified".
- Accuracy: it will miss some explicit media and hide some that's harmless, and
  it hasn't been measured on real feeds on a phone.
- The app is free.
- App Store approval isn't promised, and no date is given.
- The hero drawing is labelled a concept, and its switch is a toy.

**Launch.** Written as if all of that is done, which is why it can't be built
without the confirmations in `launch/README.md`.

The support page and the app privacy policy in preview claim only what
version 1.0 does (see `docs/APP-STORE-RELEASE.md`). Their launch versions
describe the filter build and need the same confirmations.

## Other companies' names

The pages name X, iPhone, iOS, App Store, Face ID and Screen Time in plain
text to say what the app works with (the preview also names Instagram, as
unverified). No logos, icons, interface assets or screenshots are used: the
phone and feed in "How it works" are generic drawings.

The pages can name Brick (Brick LLC, getbrick.com) and compare the product with
it in a table, but that comparison is off until the legal review clears it.
When enabled, its prices come from `comparison` in the config with currency and
the date they were read; its logo, photographs and wording are not used; the
table, a question and the footer each say there is no affiliation. Comparing by
name is the maintainer's decision and carries more risk because the product's own
name contains "Brick".

The two photographs are CC BY 2.0 and CC BY-SA 4.0 from Flickr, credited in their captions and
in `src/assets/photos/CREDITS.md`. The footer and a question
both say there's no affiliation. "X" is in the main headline as the name of
the app the product works with; whether that is comfortable is the maintainer's
call. This is a designer's reading of the companies' published guidance, not
legal advice.

## Design notes

See "Visual direction" in `docs/PROJECT-BRAND.md`: off-white and near-black,
medium-weight grotesque headings, pill buttons, two photographs of real NFC
tags, an optional comparison table with Brick, and one demo in which a wall is
laid over a photo. Motion is off under "reduce motion". Light and dark follow
the system setting.
