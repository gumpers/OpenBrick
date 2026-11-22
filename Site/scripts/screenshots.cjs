// Photographs the built site. Run by screenshots-in-container.sh inside the
// Playwright image; CommonJS so NODE_PATH can point at the container's modules.

const { existsSync } = require('node:fs');
const { join, resolve } = require('node:path');
const { chromium } = require('playwright');

const site = join(__dirname, '..');
const base = 'http://127.0.0.1:4173';
const shotsDir = resolve(process.env.SHOTS_DIR || join(site, 'screenshots'));
const prefix = process.env.SCREENSHOT_PREFIX || '';
const output = (file) => join(shotsDir, `${prefix}${file}`);
const builtDist = resolve(process.env.SITE_DIST || join(site, 'dist'));
// ONLY takes one or more parts of a file name, separated by commas.
const only = (process.env.ONLY || '').split(',').map((part) => part.trim()).filter(Boolean);

const desktop = { viewport: { width: 1440, height: 900 }, deviceScaleFactor: 1 };
const mobile = {
  viewport: { width: 390, height: 844 },
  deviceScaleFactor: 2,
  isMobile: true,
  hasTouch: true,
};

const pages = [
  ['home', '/'],
  ['privacy', '/privacy/'],
  ['404', '/no-such-page'],
];

// The build leaves these two out until the operator and the support address
// are set, and a photograph of the 404 page under their names would mislead.
const appPages = [
  ['support', '/support/'],
  ['app-privacy', '/privacy/app/'],
];
if (existsSync(join(builtDist, 'support', 'index.html'))) {
  pages.push(...appPages);
} else {
  console.log('  Skipping the support page and the app privacy policy: this build left them out.');
}
if (existsSync(join(builtDist, 'offer', 'index.html'))) {
  pages.push(['offer', '/offer/']);
}

const waitForServer = async () => {
  for (let attempt = 0; attempt < 50; attempt += 1) {
    try {
      if ((await fetch(base)).ok) return;
    } catch {}
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error('The preview server did not start.');
};

const open = async (browser, device, colorScheme, extra = {}) => {
  const context = await browser.newContext({
    ...device,
    colorScheme,
    reducedMotion: 'reduce',
    ...extra,
  });
  const page = await context.newPage();
  const outside = [];
  page.on('request', (request) => {
    if (!request.url().startsWith(base) && !request.url().startsWith('data:')) {
      outside.push(request.url());
    }
  });
  return { context, page, outside };
};

const loadImages = async (page) => {
  await page.evaluate(() => {
    [...document.images].forEach((image) => { image.loading = 'eager'; });
  });
  await page.waitForFunction(() => [...document.images].every((image) =>
    image.complete && image.naturalWidth > 0), null, { timeout: 15000 });
  await page.evaluate(() => Promise.all([...document.images].map((image) => image.decode())));
};

// The social cards (og.png, og-launch.png) and the touch icon are the brand's art now, drawn by
// Native/Design/brand/export_brand.py (docs/design/BRAND-SYSTEM.md). This script leaves them alone.

(async () => {
  await waitForServer();
  const browser = await chromium.launch();
  const leaks = [];
  const wants = (label) => !only.length || only.some((part) => label.includes(part));

  // Whole pages, both sizes, both schemes.
  for (const [label, path] of pages) {
    for (const [size, device] of [['desktop', desktop], ['mobile', mobile]]) {
      for (const scheme of ['light', 'dark']) {
        const file = `${label}-${size}-${scheme}`;
        if (!wants(file)) continue;
        const { context, page, outside } = await open(browser, device, scheme);
        await page.goto(base + path, { waitUntil: 'networkidle' });
        await loadImages(page);
        await page.screenshot({ path: output(`${file}.png`), fullPage: true });
        if (label === 'home') {
          await page.screenshot({ path: output(`${file}-top.png`) });
        }
        leaks.push(...outside);
        await context.close();
        console.log(`  ${file}.png`);
      }
    }
  }

  // The waitlist form in preview mode: one bad address, one good.
  const hasWaitlist = await (async () => {
    const { context, page } = await open(browser, desktop, 'light');
    await page.goto(`${base}/`, { waitUntil: 'networkidle' });
    const present = await page.locator('#waitlist-email').count() > 0;
    await context.close();
    return present;
  })();
  for (const [size, device, scheme] of hasWaitlist ? [['mobile', mobile, 'light'], ['desktop', desktop, 'dark']] : []) {
    const file = `waitlist-preview-${size}-${scheme}`;
    if (!wants(file)) continue;
    const { context, page, outside } = await open(browser, device, scheme);
    await page.goto(`${base}/#waitlist`, { waitUntil: 'networkidle' });
    const section = page.locator('#waitlist');

    await page.fill('#waitlist-email', 'not-an-address');
    await page.click('#waitlist-form button');
    await page.locator('#waitlist-status[data-state="error"]').waitFor();
    await section.screenshot({ path: output(`waitlist-invalid-${size}-${scheme}.png`) });

    await page.fill('#waitlist-email', 'reader@example.com');
    await page.click('#waitlist-form button');
    await page.locator('#waitlist-status[data-state="preview"]').waitFor();
    await page.mouse.move(0, 0);
    await section.screenshot({ path: output(`${file}.png`) });

    leaks.push(...outside);
    await context.close();
    console.log(`  ${file}.png`);
  }

  // One open question, to show the answer style.
  if (wants('questions')) {
    const { context, page } = await open(browser, desktop, 'light');
    await page.goto(`${base}/#certificate`, { waitUntil: 'networkidle' });
    await page.locator('#questions').screenshot({ path: output('questions-open-desktop-light.png') });
    await context.close();
    console.log('  questions-open-desktop-light.png');
  }

  // The support page's answers, every question open, so the wording can be read in a picture.
  if (pages.some(([label]) => label === 'support')) {
    for (const [size, device, scheme] of [['desktop', desktop, 'light'], ['mobile', mobile, 'dark']]) {
      const file = `support-answers-${size}-${scheme}`;
      if (!wants(file)) continue;
      const { context, page, outside } = await open(browser, device, scheme);
      await page.goto(`${base}/support/`, { waitUntil: 'networkidle' });
      await page.evaluate(() => document.querySelectorAll('details').forEach((d) => { d.open = true; }));
      await page.locator('#questions').screenshot({ path: output(`${file}.png`) });
      leaks.push(...outside);
      await context.close();
      console.log(`  ${file}.png`);
    }
  }

  // Accessibility pass with axe, in both schemes. CSP is bypassed only so the
  // test library can be injected.
  // With ONLY set, the pass covers the pages being photographed.
  const checked = pages.filter(([label]) => wants('axe') || wants(`${label}-`));
  if (checked.length) {
    const axe = require.resolve('axe-core/axe.min.js');
    let total = 0;
    for (const [label, path] of checked) {
      for (const scheme of ['light', 'dark']) {
        for (const [size, device] of [['desktop', desktop], ['mobile', mobile]]) {
          const { context, page } = await open(browser, device, scheme, { bypassCSP: true });
          await page.goto(base + path, { waitUntil: 'networkidle' });
          await page.evaluate(() => document.querySelectorAll('details').forEach((d) => { d.open = true; }));
          await page.addScriptTag({ path: axe });
          const result = await page.evaluate(() =>
            window.axe.run(document, { runOnly: ['wcag2a', 'wcag2aa', 'wcag21aa', 'wcag22aa', 'best-practice'] }));
          for (const violation of result.violations) {
            total += 1;
            console.log(`  axe ${label} ${size} ${scheme}: ${violation.id} (${violation.nodes.length}) ${violation.help}`);
            for (const node of violation.nodes.slice(0, 3)) console.log(`      ${node.target.join(' ')}`);
          }
          await context.close();
        }
      }
    }
    console.log(`  axe: ${total} violations across ${checked.length} pages (${checked.map(([label]) => label).join(', ')}), 2 sizes, 2 schemes`);
    if (total) process.exitCode = 1;
  }

  await browser.close();

  if (leaks.length) {
    console.error(`Requests left the site:\n${[...new Set(leaks)].join('\n')}`);
    process.exit(1);
  }
  console.log('  No request left the site.');
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
