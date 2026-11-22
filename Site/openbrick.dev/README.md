# openbrick.dev

The production landing page for OpenBrick, hosted on Vercel. Plain static HTML
and CSS: no build step, no framework, no scripts, nothing loaded from another
origin, no cookies, no analytics.

This folder is the Vercel project's **Root Directory** (`Site/openbrick.dev`).
`vercel.json` serves `public/` as is.

```
vercel.json      static output, www -> apex redirect, headers, /k/* rewrite
og-card.html     source for public/assets/og.png (render command inside)
public/
  index.html     the landing page
  404.html       not found
  k/index.html   what a key link shows in a browser (noindex, no-store)
  .well-known/apple-app-site-association
  assets/        site.css, favicon.svg, apple-touch-icon.png, og.png
```

The older `Site/` build next to this folder (`Site/README.md`) describes the
earlier media-filter direction and is not deployed. It also holds the source
of the App Store support and app privacy pages.

## What the page claims

Only what the App Store v1 target does: lock
the apps you choose with Screen Time, unlock with an NFC tag or printed QR
key, no account, nothing collected, and the limits (the Screen Time way round,
whole apps only, one iPhone, a lost key can't be remade). The launch line
"a free open-source alternative to Brick" is approved for this page and the
Open Graph card, not for the App Store listing. The repository is private, so
the page doesn't link to source code. Update the copy when either changes.

## Universal Links (apple-app-site-association)

`public/.well-known/apple-app-site-association` has no extension, so
`vercel.json` sets `Content-Type: application/json` on it. Apple fetches it
from `https://openbrick.dev/.well-known/apple-app-site-association`, without
redirects. It claims `/k/*`, the path key links written to NFC tags and QR
codes are meant to use.

Before it does anything, replace `APPLE_TEAM_ID.APP_BUNDLE_ID` with the real
`<Team ID>.<bundle ID>` of the app target (one entry per app that should open
key links), and add the `applinks:openbrick.dev` Associated Domains
entitlement to that target. Use the apex only: `www` redirects, and Apple does
not follow redirects for this file.

Check after a deploy:

```sh
curl -sI https://openbrick.dev/.well-known/apple-app-site-association   # 200, application/json, no Location
curl -s  https://openbrick.dev/.well-known/apple-app-site-association | python3 -m json.tool
```

## Vercel settings

| Setting | Value |
| --- | --- |
| Root Directory | `Site/openbrick.dev` |
| Framework Preset | Other |
| Build / install command | none (set in `vercel.json`) |
| Output Directory | `public` (set in `vercel.json`) |
| Domains | `openbrick.dev` (production), `www.openbrick.dev` |

`vercel.json` already redirects `www.openbrick.dev/*` to
`https://openbrick.dev/*` with a 308. Setting the same redirect on the `www`
domain in the dashboard also works; either is fine, both together are harmless.

No environment variables, functions or add-ons are needed.

## Run locally

```sh
cd Site/openbrick.dev/public && python3 -m http.server 4188
```

This doesn't apply `vercel.json` (headers, redirect, rewrite); `vercel dev`
does, once the folder is linked.
