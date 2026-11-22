#!/usr/bin/env node
// Builds the static site from src/ into dist/. No dependencies: Node 20 or later.
//
// The product name, the site URL and the waitlist endpoint live in
// site.config.json and nowhere else. Environment variables override the file,
// so a host can set them without a commit:
//
//   PRODUCT_NAME, SITE_URL, WAITLIST_ENDPOINT,
//   PRIVACY_OPERATOR, PRIVACY_CONTACT_EMAIL, PRIVACY_SITE_HOST,
//   PRIVACY_WAITLIST_HOST, PRIVACY_EMAIL_PROVIDER, PRIVACY_LAST_UPDATED,
//   APP_SUPPORT_EMAIL, APP_POLICY_VERSION, APP_POLICY_UPDATED
//
// REQUIRE_APP_PAGES=1 makes the build fail, instead of leaving them out, when
// the support page and the app's privacy policy can't be built.
//
// The site has three modes, set by "mode" in the config or SITE_MODE:
//
//   preview       the default. Says what is true today: nothing to download.
//   launch-draft  the launch pages, for review only. Watermarked, never
//                 indexable, refuses a site URL, shows undecided settings in
//                 [brackets] and has no working App Store button.
//   launch        the launch pages, for a real release. Refuses to build until
//                 every launch setting is real and every confirmation in
//                 launch.confirmed is true. See launch/README.md.
//
// "comparison" in the config holds what the pages say about Brick: its prices,
// where they were read and when. It is printed only when comparison.show is true.
//
// Launch settings come from the config file only, never the environment, so a
// launch is a reviewed change to a file. SITE_CONFIG points at another file.

import { cp, mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = dirname(fileURLToPath(import.meta.url));
const src = join(root, 'src');
const out = resolve(root, process.env.OUT_DIR || 'dist');

const fail = (message) => {
  console.error(`build: ${message}`);
  process.exit(1);
};

const configPath = process.env.SITE_CONFIG ? resolve(process.env.SITE_CONFIG) : join(root, 'site.config.json');
const file = JSON.parse(await readFile(configPath, 'utf8'));
const env = (key, fallback) => {
  const supplied = process.env[key];
  return supplied == null || supplied.trim() === '' ? (fallback ?? '').trim() : supplied.trim();
};

const config = {
  name: env('PRODUCT_NAME', file.name),
  siteUrl: env('SITE_URL', file.siteUrl),
  waitlistEndpoint: env('WAITLIST_ENDPOINT', file.waitlistEndpoint),
  privacy: {
    operator: env('PRIVACY_OPERATOR', file.privacy?.operator),
    contactEmail: env('PRIVACY_CONTACT_EMAIL', file.privacy?.contactEmail),
    siteHost: env('PRIVACY_SITE_HOST', file.privacy?.siteHost),
    waitlistHost: env('PRIVACY_WAITLIST_HOST', file.privacy?.waitlistHost),
    emailProvider: env('PRIVACY_EMAIL_PROVIDER', file.privacy?.emailProvider),
    lastUpdated: env('PRIVACY_LAST_UPDATED', file.privacy?.lastUpdated),
  },
  app: {
    supportEmail: env('APP_SUPPORT_EMAIL', file.app?.supportEmail),
    policyVersion: env('APP_POLICY_VERSION', file.app?.policyVersion),
    policyUpdated: env('APP_POLICY_UPDATED', file.app?.policyUpdated),
  },
  // What the pages say about Brick, the product they compare themselves with.
  // These are somebody else's prices, so they carry where and when they were read.
  comparison: {
    show: file.comparison?.show === true,
    brickPrice: (file.comparison?.brickPrice ?? '').trim(),
    brickNightPrice: (file.comparison?.brickNightPrice ?? '').trim(),
    currency: (file.comparison?.currency ?? '').trim(),
    source: (file.comparison?.source ?? '').trim(),
    checkedOn: (file.comparison?.checkedOn ?? '').trim(),
  },
};

if (!config.name) fail('site.config.json needs a name.');

const MODES = ['preview', 'launch-draft', 'launch'];
const mode = env('SITE_MODE', file.mode) || 'preview';
if (!MODES.includes(mode)) fail(`mode must be one of ${MODES.join(', ')}: ${mode}`);
const isLaunch = mode === 'launch';
const isDraft = mode === 'launch-draft';

// A real launch must be reproducible from the reviewed config file. Identity
// variables are rejected even when empty so a shell assignment cannot erase a
// reviewed value.
if (isLaunch) {
  const identityOverrides = [
    'PRODUCT_NAME', 'SITE_URL', 'WAITLIST_ENDPOINT', 'PRIVACY_OPERATOR',
    'PRIVACY_CONTACT_EMAIL', 'PRIVACY_SITE_HOST', 'PRIVACY_WAITLIST_HOST',
    'PRIVACY_EMAIL_PROVIDER', 'PRIVACY_LAST_UPDATED', 'APP_SUPPORT_EMAIL',
    'APP_POLICY_VERSION', 'APP_POLICY_UPDATED',
  ].filter((key) => key in process.env);
  if (identityOverrides.length) {
    fail(`launch mode does not accept identity overrides: ${identityOverrides.join(', ')}`);
  }
}

const checkUrl = (value, label) => {
  if (!value) return;
  let url;
  try {
    url = new URL(value);
  } catch {
    fail(`${label} is not a URL: ${value}`);
  }
  const local = url.hostname === 'localhost' || url.hostname === '127.0.0.1';
  if (url.protocol !== 'https:' && !local) fail(`${label} must be https: ${value}`);
  if (value.endsWith('/')) fail(`${label} must not end with a slash: ${value}`);
};
checkUrl(config.siteUrl, 'siteUrl');
checkUrl(config.waitlistEndpoint, 'waitlistEndpoint');

// An open waitlist collects personal data, so the privacy page has to name who
// holds it and where. Refuse to build an open waitlist with those blank.
const waitlistOpen = Boolean(config.waitlistEndpoint);
if (waitlistOpen) {
  const missing = Object.entries(config.privacy)
    .filter(([, value]) => !value)
    .map(([key]) => `privacy.${key}`);
  if (missing.length) {
    fail(`waitlistEndpoint is set, so these must be filled in first: ${missing.join(', ')}`);
  }
}

// The support page and the app's privacy policy are the two addresses the App
// Store listing asks for, and the policy is linked from inside the app. Each
// has to say who makes the app and where to write, so neither is built while
// those are blank. A page with a gap in it would be worse than no page.
const appMissing = [
  ['privacy.operator', config.privacy.operator],
  ['app.supportEmail', config.app.supportEmail],
  ['app.policyVersion', config.app.policyVersion],
  ['app.policyUpdated', config.app.policyUpdated],
]
  .filter(([, value]) => !value)
  .map(([key]) => key);
const appPages = appMissing.length === 0;
if (config.app.supportEmail && !/^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]+$/.test(config.app.supportEmail)) {
  fail(`app.supportEmail is not an email address: ${config.app.supportEmail}`);
}
if (!appPages && process.env.REQUIRE_APP_PAGES) {
  fail(`REQUIRE_APP_PAGES is set, so these must be filled in first: ${appMissing.join(', ')}`);
}

// Launch settings. Each one is a claim the launch pages print, so each has to
// be decided by a person and written down. The labels are what a draft shows
// in place of a setting nobody has decided yet.
const text = (value) => (typeof value === 'string' ? value.trim() : '');
const given = file.launch ?? {};
const launchSettings = [
  ['appStoreUrl', given.appStoreUrl, 'App Store link'],
  ['minimumIos', given.minimumIos, 'iOS version'],
  ['sourceUrl', given.sourceUrl, 'public source code address'],
  ['sourceLicence', given.sourceLicence, 'licence'],
  ['sourceRevision', given.sourceRevision, 'source revision'],
];
// What has to be true in the world, not just in this file. See launch/README.md.
const confirmations = [
  'xFilterVerifiedOnIphone',
  'appStoreListingLive',
  'siteClaimsMatchShippedBuild',
  'nameCleared',
  'sourceRepoPublic',
  'brickFactsChecked',
  'comparisonApproved',
];
const placeholder = /\[|\]|\b(tbd|tbc|todo)\b|placeholder|lorem|example\.(com|org)|x\.xx/i;
const currencyPrefixes = {
  USD: 'US$',
  AUD: 'A$',
  CAD: 'CA$',
  NZD: 'NZ$',
  GBP: '£',
  EUR: '€',
};
const checkComparisonPriceCurrency = (problems) => {
  const prefix = currencyPrefixes[config.comparison.currency];
  if (!prefix) return;
  for (const [key, value] of [['brickPrice', config.comparison.brickPrice], ['brickNightPrice', config.comparison.brickNightPrice]]) {
    if (value && !value.startsWith(prefix)) {
      problems.push(`comparison.${key} must start with ${prefix} for ${config.comparison.currency}: ${value}`);
    }
  }
};

if (isLaunch) {
  const problems = [];
  if (!config.siteUrl) problems.push('siteUrl is not set');
  if (!appPages) problems.push(`the support page and app privacy policy need ${appMissing.join(', ')}`);
  for (const key of ['contactEmail', 'siteHost', 'lastUpdated']) {
    if (!config.privacy[key]) problems.push(`privacy.${key} is empty`);
  }
  for (const [key, value] of launchSettings) {
    if (!text(value)) problems.push(`launch.${key} is empty`);
    else if (placeholder.test(value)) problems.push(`launch.${key} still reads like a placeholder: ${value}`);
  }
  const store = text(given.appStoreUrl);
  if (store && !/^https:\/\/apps\.apple\.com\/(?:[a-z]{2}\/)?app\/(?:[^/?#\s]+\/)?id\d{6,}$/.test(store)) {
    problems.push(`launch.appStoreUrl is not an App Store listing address (https://apps.apple.com/…/id123456789): ${store}`);
  }
  const source = text(given.sourceUrl);
  if (source && !/^https:\/\/[^\s/]+\/\S+$/.test(source)) {
    problems.push(`launch.sourceUrl is not the address of a public repository: ${source}`);
  }
  const revision = text(given.sourceRevision);
  if (revision && !/^[0-9a-f]{7,64}$/i.test(revision)) {
    problems.push(`launch.sourceRevision is not a commit revision: ${revision}`);
  }
  const licence = text(given.sourceLicence);
  if (licence && !['MIT', 'Apache-2.0', 'MPL-2.0'].includes(licence)) {
    problems.push(`launch.sourceLicence is not an approved open-source SPDX identifier: ${licence}`);
  }
  if (config.comparison.show) {
    for (const [key, value] of Object.entries(config.comparison).filter(([key]) => key !== 'show')) {
      if (!value) problems.push(`comparison.${key} is empty. The comparison with Brick can't be printed without it.`);
    }
    if (!/^https:\/\/[^\s/]+(?:\/\S*)?$/.test(config.comparison.source)) {
      problems.push(`comparison.source is not an exact https URL: ${config.comparison.source}`);
    }
    if (!/^[A-Z]{3}$/.test(config.comparison.currency)) {
      problems.push(`comparison.currency is not an ISO 4217 code: ${config.comparison.currency}`);
    }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(config.comparison.checkedOn)) {
      problems.push(`comparison.checkedOn must be a date, YYYY-MM-DD: ${config.comparison.checkedOn}`);
    }
    checkComparisonPriceCurrency(problems);
    const confirmationDate = text((given.confirmed ?? {}).on);
    if (confirmationDate && config.comparison.checkedOn !== confirmationDate) {
      problems.push('comparison.checkedOn must match launch.confirmed.on');
    }
    if ((given.confirmed ?? {}).comparisonApproved !== true) {
      problems.push('launch.confirmed.comparisonApproved is not true while comparison.show is true');
    }
  }
  const confirmed = given.confirmed ?? {};
  for (const key of confirmations) {
    if (!config.comparison.show && (key === 'brickFactsChecked' || key === 'comparisonApproved')) continue;
    if (confirmed[key] !== true) problems.push(`launch.confirmed.${key} is not true`);
  }
  if (!text(confirmed.by)) problems.push('launch.confirmed.by does not name who confirmed');
  const on = text(confirmed.on);
  const when = /^\d{4}-\d{2}-\d{2}$/.test(on) ? Date.parse(`${on}T00:00:00Z`) : NaN;
  if (Number.isNaN(when)) problems.push('launch.confirmed.on must be a date, YYYY-MM-DD');
  else if (when > Date.now()) problems.push(`launch.confirmed.on is in the future: ${on}`);
  if (problems.length) {
    fail(`launch mode is not ready. Nothing was built.\n${problems.map((line) => `  - ${line}`).join('\n')}`);
  }
}

// A public preview is still publication. If it names Brick, require the same
// legal approvals that protect the real launch. A local/noindex preview stays
// useful for design work without pretending to be cleared for sharing.
if (!isDraft && config.siteUrl && config.comparison.show) {
  const publicProblems = [];
  const confirmed = given.confirmed ?? {};
  if (confirmed.nameCleared !== true) publicProblems.push('launch.confirmed.nameCleared is not true for a public Brick comparison');
  if (!text(confirmed.by)) publicProblems.push('launch.confirmed.by does not name who cleared this public preview');
  const on = text(confirmed.on);
  const when = /^\d{4}-\d{2}-\d{2}$/.test(on) ? Date.parse(`${on}T00:00:00Z`) : NaN;
  if (Number.isNaN(when)) publicProblems.push('launch.confirmed.on must be a date, YYYY-MM-DD for a public preview');
  else if (when > Date.now()) publicProblems.push(`launch.confirmed.on is in the future: ${on}`);
  if (config.comparison.show) {
    if (confirmed.brickFactsChecked !== true) publicProblems.push('launch.confirmed.brickFactsChecked is not true for a public Brick comparison');
    if (confirmed.comparisonApproved !== true) publicProblems.push('launch.confirmed.comparisonApproved is not true for a public Brick comparison');
    for (const [key, value] of Object.entries(config.comparison).filter(([key]) => key !== 'show')) {
      if (!value) publicProblems.push(`comparison.${key} is empty. The comparison with Brick can't be printed without it.`);
    }
    if (!/^https:\/\/[^\s/]+(?:\/\S*)?$/.test(config.comparison.source)) publicProblems.push('comparison.source must be an https URL');
    if (!/^[A-Z]{3}$/.test(config.comparison.currency)) publicProblems.push('comparison.currency must be an ISO 4217 code');
    if (!/^\d{4}-\d{2}-\d{2}$/.test(config.comparison.checkedOn)) publicProblems.push('comparison.checkedOn must be YYYY-MM-DD');
    if (config.comparison.checkedOn !== on) publicProblems.push('comparison.checkedOn must match launch.confirmed.on for a public preview');
    checkComparisonPriceCurrency(publicProblems);
  }
  if (publicProblems.length) fail(`public comparison is not cleared:\n${publicProblems.map((line) => `  - ${line}`).join('\n')}`);
}
// A draft is for reading, not for visitors. Without an address it can't be
// indexed, and it has no canonical link to pretend it's the real site.
if (isDraft && config.siteUrl) fail('launch-draft must not have a siteUrl. A draft is for review only.');

const launch = {};
for (const [key, value, label] of launchSettings) {
  launch[key] = text(value) || (isDraft ? `[${label}]` : '');
}
// A draft never links to a store, even if the address is already known.
if (isDraft) launch.appStoreUrl = '';

const endpointOrigin = waitlistOpen ? new URL(config.waitlistEndpoint).origin : '';
const context = {
  ...config,
  waitlistOpen,
  mode,
  isPreview: mode === 'preview',
  isLaunch: isLaunch || isDraft,
  isDraft,
  launch,
  // After launch the waitlist only matters to people who are already on it.
  waitlistSection: waitlistOpen || !(isLaunch || isDraft),
  privacyNamed: Object.values(config.privacy).every(Boolean),
  appPages,
  indexable: Boolean(config.siteUrl) && !isDraft,
  // Enforces "nothing loaded from anyone else" in the browser, on any host.
  csp: [
    "default-src 'none'",
    "style-src 'self'",
    "script-src 'self'",
    "img-src 'self'",
    `connect-src ${endpointOrigin || "'none'"}`,
    `form-action ${endpointOrigin || "'none'"}`,
    "base-uri 'none'",
  ].join('; '),
};

const escapeHtml = (value) =>
  String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

const lookup = (scope, path) => path.split('.').reduce((value, key) => value?.[key], scope);

// {{#if key}}…{{else}}…{{/if}}, which may nest, then {{key}} with HTML escaping.
const render = (template, scope) => {
  const parts = template.split(/(\{\{#if [\w.]+\}\}|\{\{else\}\}|\{\{\/if\}\})/);
  // Each open block records whether its parent is showing and which branch is live.
  const stack = [];
  const showing = () => stack.every((block) => block.live);
  let kept = '';
  for (const part of parts) {
    const open = part.match(/^\{\{#if ([\w.]+)\}\}$/);
    if (open) {
      stack.push({ live: Boolean(lookup(scope, open[1])) });
    } else if (part === '{{else}}') {
      if (!stack.length) fail('{{else}} without {{#if}}');
      stack.at(-1).live = !stack.at(-1).live;
    } else if (part === '{{/if}}') {
      if (!stack.length) fail('{{/if}} without {{#if}}');
      stack.pop();
    } else if (showing()) {
      kept += part;
    }
  }
  if (stack.length) fail('{{#if}} without {{/if}}');
  return kept.replace(/\{\{([\w.]+)\}\}/g, (_, key) => {
    const value = lookup(scope, key);
    if (value === undefined) fail(`unknown template key {{${key}}}`);
    return escapeHtml(value);
  });
};

// A page starts with a comment holding "key: value" lines.
const parsePage = (text, name) => {
  const match = text.match(/^<!--\n([\s\S]*?)\n-->\n/);
  if (!match) fail(`${name} has no front matter comment.`);
  const meta = Object.fromEntries(
    match[1].split('\n').map((line) => {
      const at = line.indexOf(':');
      return [line.slice(0, at).trim(), line.slice(at + 1).trim()];
    }),
  );
  return { meta, body: text.slice(match[0].length) };
};

const layout = await readFile(join(src, 'layout.html'), 'utf8');
const pagesDir = join(src, 'pages');
const pages = (await readdir(pagesDir)).filter((name) => name.endsWith('.html'));

// The name must come from the config. A literal in the source would survive a rename.
for (const name of ['layout.html', ...pages.map((page) => join('pages', page))]) {
  const text = await readFile(join(src, name), 'utf8');
  if (text.includes(config.name)) {
    fail(`src/${name} contains "${config.name}" as a literal. Use {{name}}.`);
  }
}

// The output folder is emptied first, so only ever empty one this script made.
const existing = await readdir(out).catch(() => []);
if (existing.length && !existing.includes('_headers')) {
  fail(`${out} has files in it that this build didn't write. Point OUT_DIR somewhere else.`);
}
await rm(out, { recursive: true, force: true });
await mkdir(out, { recursive: true });
await cp(join(src, 'assets'), join(out, 'assets'), { recursive: true });

// "needs: appPages" in a page's front matter leaves that page out of the build
// until the fields above are filled in.
const gates = { appPages };
const built = [];
const withheld = [];
const outputs = new Map();
const rendered = [];

// Words that describe unfinished work or a running count.
// A launch page that still has one was not finished, so the launch build stops.
const unfinished = [
  /in development/i,
  /still being built/i,
  /isn(?:&rsquo;|')t finished/i,
  /\bnot yet\b/i,
  /\bpreview (?:build|only|form)\b/i,
  /\bplanned\b/i,
  /\bdesigned to\b/i,
  /\bconcept\b/i,
  /\bcoming soon\b/i,
  /\bbeta\b/i,
  /testflight/i,
  /free forever/i,
  /\b\d+\s+(?:left|remaining|claimed|spots?|places?)\b/i,
  /\bonly\s+\d+\b/i,
  /\[[^\]<>]*\]/,
];

for (const name of pages) {
  const { meta, body } = parsePage(await readFile(join(pagesDir, name), 'utf8'), name);
  for (const key of ['title', 'description', 'path', 'out']) {
    if (!meta[key]) fail(`${name} is missing "${key}" in its front matter.`);
  }
  // "mode: preview" or "mode: launch" keeps a page to that kind of build. A
  // draft builds the launch pages.
  if (meta.mode) {
    if (!['preview', 'launch'].includes(meta.mode)) fail(`${name} has an unknown mode "${meta.mode}".`);
    if ((meta.mode === 'launch') !== context.isLaunch) continue;
  }
  if (outputs.has(meta.out)) fail(`${name} and ${outputs.get(meta.out)} both write ${meta.out}.`);
  outputs.set(meta.out, name);
  if (meta.needs) {
    if (!(meta.needs in gates)) fail(`${name} needs "${meta.needs}", which the build doesn't know.`);
    if (!gates[meta.needs]) {
      withheld.push(meta.path);
      continue;
    }
  }
  const scope = { ...context, page: {} };
  for (const [key, value] of Object.entries(meta)) scope.page[key] = render(value, scope);
  scope.page.isHome = meta.path === '/';
  scope.page.indexable = context.indexable && meta.index !== 'no';
  scope.page.url = config.siteUrl + meta.path;

  const html = render(layout.replace('{{content}}', () => body), scope);
  if (html.includes('{{')) fail(`${name} still has an unrendered template tag.`);
  if (isLaunch) {
    const words = html.replace(/<head>[\s\S]*?<\/head>/, (head) => head.replace(/<meta http-equiv[^>]*>/, ''));
    const hit = unfinished.map((pattern) => words.match(pattern)).find(Boolean);
    if (hit) fail(`${name} says "${hit[0]}", which a launch page can't. No pages were written.`);
    // Only X is verified. Another app may be named where the page says it is
    // not supported, and nowhere else.
    const supported = words.replace(/<details data-unsupported>[\s\S]*?<\/details>/g, '');
    if (/instagram/i.test(supported)) fail(`${name} names Instagram outside a "not supported" answer.`);
  }

  rendered.push({ target: join(out, meta.out), html });
  built.push({ path: meta.path, listed: meta.index !== 'no' });
}

// Written only once every page has passed, so a refused launch leaves no pages behind.
for (const { target, html } of rendered) {
  await mkdir(dirname(target), { recursive: true });
  await writeFile(target, html);
}

// The same response headers for every host that might serve dist/: _headers is
// read by Cloudflare Pages and Netlify, vercel.json by Vercel.
const headers = {
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'no-referrer',
  'X-Frame-Options': 'DENY',
  'Permissions-Policy': 'camera=(), microphone=(), geolocation=(), interest-cohort=()',
  'Content-Security-Policy': `${context.csp}; frame-ancestors 'none'`,
};
const assetHeaders = { 'Cache-Control': 'public, max-age=3600' };
const lines = (set) => Object.entries(set).map(([key, value]) => `  ${key}: ${value}`);
const pairs = (set) => Object.entries(set).map(([key, value]) => ({ key, value }));

await writeFile(
  join(out, '_headers'),
  ['/*', ...lines(headers), '', '/assets/*', ...lines(assetHeaders), ''].join('\n'),
);
await writeFile(
  join(out, 'vercel.json'),
  `${JSON.stringify(
    {
      trailingSlash: true,
      headers: [
        { source: '/(.*)', headers: pairs(headers) },
        { source: '/assets/(.*)', headers: pairs(assetHeaders) },
      ],
    },
    null,
    2,
  )}\n`,
);

// Without a site URL this is a preview build, and previews stay out of search.
await writeFile(
  join(out, 'robots.txt'),
  context.indexable
    ? `User-agent: *\nAllow: /\nSitemap: ${config.siteUrl}/sitemap.txt\n`
    : 'User-agent: *\nDisallow: /\n',
);
if (context.indexable) {
  const listed = built.filter((page) => page.listed).map((page) => page.path).sort();
  await writeFile(join(out, 'sitemap.txt'), listed.map((path) => `${config.siteUrl}${path}\n`).join(''));
}

console.log(
  [
    `Built ${built.length} pages into ${out}`,
    `  name      ${config.name}`,
    `  mode      ${mode}${isDraft ? ' (review only: watermarked, noindex, no store link)' : ''}`,
    `  site URL  ${config.siteUrl || '(not set: preview build, noindex)'}`,
    `  waitlist  ${config.waitlistEndpoint || '(not set: preview mode, nothing is sent)'}`,
    appPages
      ? `  app pages /support/ and /privacy/app/, signed ${config.privacy.operator}, ${config.app.supportEmail}`
      : `  app pages (left out: ${withheld.join(' and ')} need ${appMissing.join(' and ')})`,
  ].join('\n'),
);
