// The build's guard on the support page and the app's privacy policy.
// Run with: node --test test/build.test.mjs   (Node 20 or later, nothing to install)

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const site = join(dirname(fileURLToPath(import.meta.url)), '..');
const named = { PRIVACY_OPERATOR: 'Example Operator', APP_SUPPORT_EMAIL: 'support@example.com' };

// Builds into a temporary folder with only these settings, whatever site.config.json says.
const build = (settings, check) => {
  const out = mkdtempSync(join(tmpdir(), 'site-build-test-'));
  const blank = {
    SITE_URL: undefined,
    WAITLIST_ENDPOINT: undefined,
    PRIVACY_OPERATOR: undefined,
    APP_SUPPORT_EMAIL: undefined,
    REQUIRE_APP_PAGES: '',
    SITE_MODE: undefined,
    SITE_CONFIG: undefined,
  };
  // A "config" setting is written to a file of its own and used instead of site.config.json.
  const { config, ...rest } = settings;
  const env = { ...process.env, ...blank, ...rest, OUT_DIR: join(out, 'dist') };
  if (config) {
    env.SITE_CONFIG = join(out, 'site.config.json');
    writeFileSync(env.SITE_CONFIG, JSON.stringify(config));
  } else {
    delete env.SITE_CONFIG;
  }
  try {
    const result = spawnSync(process.execPath, [join(site, 'build.mjs')], {
      env,
      encoding: 'utf8',
    });
    const read = (path) => readFileSync(join(out, 'dist', path), 'utf8');
    const has = (path) => existsSync(join(out, 'dist', path));
    check({ ...result, read, has });
  } finally {
    rmSync(out, { recursive: true, force: true });
  }
};

test('with no operator or support address, both pages are left out and nothing links to them', () => {
  build({}, ({ status, stdout, read, has }) => {
    assert.equal(status, 0);
    assert.match(stdout, /left out: .* need privacy\.operator and app\.supportEmail/);
    assert.equal(has('support/index.html'), false);
    assert.equal(has('privacy/app/index.html'), false);
    for (const page of ['index.html', 'privacy/index.html', '404.html']) {
      assert.doesNotMatch(read(page), /href="\/support\/|href="\/privacy\/app\//);
    }
  });
});

test('preview homepage states the aim and tells the truth about availability', () => {
  build({}, ({ status, stdout, read, has }) => {
    assert.equal(status, 0);
    const home = read('index.html');
    assert.match(stdout, /mode +preview/);
    assert.match(home, /<dt>Price<\/dt><dd>Free<\/dd>/);
    assert.doesNotMatch(home, /first 100|founder offer/i);
    assert.match(home, /The on-device media filter is still being built/);
    assert.match(home, /The waitlist isn&rsquo;t open yet/);
    assert.match(home, /Explore the project/);
    assert.doesNotMatch(home, /Join the waitlist<\/a>/);
    assert.match(home, /In development · nothing to download yet/);
    assert.doesNotMatch(home, /apps\.apple\.com|Get the app|draft-banner/);
    assert.equal(has('offer/index.html'), false);
  });
});

test('open waitlist homepage uses the waitlist action', () => {
  build({
    ...named,
    SITE_URL: 'https://example.com',
    WAITLIST_ENDPOINT: 'https://list.example',
    PRIVACY_CONTACT_EMAIL: 'privacy@example.com',
    PRIVACY_SITE_HOST: 'Example Host',
    PRIVACY_WAITLIST_HOST: 'Example List',
    PRIVACY_EMAIL_PROVIDER: 'Example Mail',
    PRIVACY_LAST_UPDATED: '12 November 2026',
  }, ({ status, read }) => {
    assert.equal(status, 0);
    const home = read('index.html');
    assert.match(home, /Join the waitlist<\/a>/);
    assert.doesNotMatch(home, /Explore the project/);
  });
});

test('one of the two is not enough', () => {
  build({ PRIVACY_OPERATOR: named.PRIVACY_OPERATOR }, ({ status, stdout, has }) => {
    assert.equal(status, 0);
    assert.match(stdout, /need app\.supportEmail/);
    assert.equal(has('support/index.html'), false);
  });
  build({ APP_SUPPORT_EMAIL: named.APP_SUPPORT_EMAIL }, ({ status, stdout, has }) => {
    assert.equal(status, 0);
    assert.match(stdout, /need privacy\.operator/);
    assert.equal(has('privacy/app/index.html'), false);
  });
});

test('with both, the pages are built, signed, linked from the footer and in the sitemap', () => {
  build({ ...named, SITE_URL: 'https://example.com' }, ({ status, read }) => {
    assert.equal(status, 0);
    for (const page of ['support/index.html', 'privacy/app/index.html']) {
      const html = read(page);
      assert.match(html, /Example Operator/);
      assert.match(html, /href="mailto:support@example\.com"/);
      assert.doesNotMatch(html, /\{\{/);
    }
    assert.match(read('support/index.html'), /<link rel="canonical" href="https:\/\/example\.com\/support\/">/);
    assert.match(read('privacy/app/index.html'), /<link rel="canonical" href="https:\/\/example\.com\/privacy\/app\/">/);
    for (const page of ['index.html', 'privacy/index.html', 'support/index.html', 'privacy/app/index.html']) {
      const footer = read(page).split('<footer')[1];
      assert.match(footer, /href="\/support\/"/);
      assert.match(footer, /href="\/privacy\/app\/"/);
    }
    assert.equal(
      read('sitemap.txt'),
      ['/', '/privacy/', '/privacy/app/', '/support/'].map((path) => `https://example.com${path}\n`).join(''),
    );
  });
});

test('REQUIRE_APP_PAGES turns leaving them out into a failed build', () => {
  build({ REQUIRE_APP_PAGES: '1' }, ({ status, stderr }) => {
    assert.equal(status, 1);
    assert.match(stderr, /REQUIRE_APP_PAGES is set, so these must be filled in first: privacy\.operator, app\.supportEmail/);
  });
  build({ ...named, REQUIRE_APP_PAGES: '1' }, ({ status }) => assert.equal(status, 0));
});

test('a support address that is not an email address fails the build', () => {
  build({ ...named, APP_SUPPORT_EMAIL: 'support at example' }, ({ status, stderr }) => {
    assert.equal(status, 1);
    assert.match(stderr, /app\.supportEmail is not an email address/);
  });
});

// Launch mode. The settings below are invented for the tests and are not a
// price, a listing or a set of terms anyone has chosen.
const launchConfig = (change = {}) => {
  const config = {
    name: 'Testbrick',
    mode: 'launch',
    comparison: { show: true, brickPrice: 'US$59.00', brickNightPrice: 'US$129.00', currency: 'USD', source: 'https://getbrick.com', checkedOn: '2026-01-01' },
    siteUrl: 'https://launch.test',
    waitlistEndpoint: '',
    privacy: {
      operator: 'Test Operator',
      contactEmail: 'privacy@launch.test',
      siteHost: 'Test Host',
      waitlistHost: '',
      emailProvider: '',
      lastUpdated: '1 January 2026',
    },
    app: { supportEmail: 'support@launch.test', policyVersion: '2.0', policyUpdated: '1 January 2026' },
    launch: {
      appStoreUrl: 'https://apps.apple.com/au/app/testbrick/id1234567890',
      minimumIos: 'iOS 99',
      sourceUrl: 'https://code.launch.test/testbrick',
      sourceLicence: 'MIT',
      sourceRevision: '0123456789abcdef',
      confirmed: {
        xFilterVerifiedOnIphone: true,
        appStoreListingLive: true,
        siteClaimsMatchShippedBuild: true,
        nameCleared: true,
        sourceRepoPublic: true,
        brickFactsChecked: true,
        comparisonApproved: true,
        by: 'Test Person',
        on: '2026-01-01',
      },
    },
  };
  for (const [path, value] of Object.entries(change)) {
    const keys = path.split('.');
    const last = keys.pop();
    keys.reduce((at, key) => at[key], config)[last] = value;
  }
  return config;
};
const unsetEnv = { SITE_URL: undefined, PRIVACY_OPERATOR: undefined, APP_SUPPORT_EMAIL: undefined, SITE_MODE: undefined };
const launchBuild = (change, check) => build({ ...unsetEnv, config: launchConfig(change) }, check);

test('the shipped config cannot be built in launch mode, and a refused launch writes no pages', () => {
  build({ ...unsetEnv, SITE_MODE: 'launch' }, ({ status, stderr, has }) => {
    assert.equal(status, 1);
    assert.match(stderr, /launch mode is not ready/);
    for (const line of [
      /siteUrl is not set/,
      /launch\.appStoreUrl is empty/,
      /launch\.sourceUrl is empty/,
      /launch\.confirmed\.xFilterVerifiedOnIphone is not true/,
      /launch\.confirmed\.by does not name who confirmed/,
    ]) {
      assert.match(stderr, line);
    }
    assert.equal(has('index.html'), false);
  });
});

test('a complete, confirmed launch builds the launch pages with the real settings', () => {
  launchBuild({}, ({ status, stderr, read, has }) => {
    assert.equal(status, 0, stderr);
    const home = read('index.html');
    assert.match(home, /href="https:\/\/apps\.apple\.com\/au\/app\/testbrick\/id1234567890"/);
    assert.match(home, /<p class="offer-figure">Free<\/p>/);
    assert.doesNotMatch(home, /first 100|founder offer|\/offer\//i);
    assert.match(home, /inside the official X app/);
    assert.match(home, /<link rel="canonical" href="https:\/\/launch\.test\/">/);
    // The launch home has the same brick wall under its hero.
    assert.match(home, /<source srcset="\/assets\/brand\/hero-dark\.svg" media="\(prefers-color-scheme: dark\)">/);
    assert.match(home, /<img src="\/assets\/brand\/hero-light\.svg" width="1200" height="300" alt="">/);
    assert.match(home, /<a class="button button-quiet" href="https:\/\/code\.launch\.test\/testbrick"/);
    assert.match(home, /public under the MIT licence/);
    assert.match(home, /US\$59\.00 for a Brick\. US\$129\.00 for Brick Night\./);
    assert.match(home, /from https:\/\/getbrick\.com, read on 2026-01-01/);
    assert.match(home, /Testbrick isn&rsquo;t affiliated with Brick or Brick LLC/);
    assert.doesNotMatch(home, /draft-banner|noindex|waitlist-form|in development|aria-disabled/i);
    assert.equal(has('offer/index.html'), false);
    assert.match(read('support/index.html'), /Help with the filter and the key/);
    assert.match(read('privacy/app/index.html'), /Your feed stays on your phone/);
    assert.equal(has('sitemap.txt'), true);
    assert.doesNotMatch(read('sitemap.txt'), /\/offer\//);
  });
});

test('launch pages name Instagram only to say it is not supported, and show no count', () => {
  launchBuild({}, ({ status, read }) => {
    assert.equal(status, 0);
    for (const page of ['index.html', 'support/index.html', 'privacy/index.html', 'privacy/app/index.html']) {
      const html = read(page);
      const rest = html.replace(/<details data-unsupported>[\s\S]*?<\/details>/g, '');
      assert.doesNotMatch(rest, /instagram/i, page);
      assert.doesNotMatch(html, /\d+\s+(left|remaining|claimed)|free forever|\[[^\]<>]*\]/i, page);
    }
    assert.match(read('index.html'), /Instagram isn&rsquo;t supported/);
  });
});

test('launch refuses placeholders, a made-up store link and an unconfirmed claim', () => {
  const refused = [
    [{ 'launch.minimumIos': '[iOS version]' }, /launch\.minimumIos still reads like a placeholder/],
    [{ 'launch.minimumIos': 'TBD' }, /launch\.minimumIos still reads like a placeholder/],
    [{ 'launch.appStoreUrl': 'https://example.com/app' }, /launch\.appStoreUrl/],
    [{ 'launch.appStoreUrl': 'https://apps.apple.com/app/id' }, /not an App Store listing address/],
    [{ 'launch.minimumIos': '' }, /launch\.minimumIos is empty/],
    [{ 'launch.sourceLicence': 'Business Source License 1.1' }, /not an approved open-source SPDX identifier/],
    [{ 'launch.sourceRevision': 'not-a-commit' }, /sourceRevision is not a commit revision/],
    [{ 'comparison.checkedOn': '2024-03-03' }, /comparison\.checkedOn must match launch\.confirmed\.on/],
    [{ 'comparison.brickPrice': 'A$89.00' }, /must start with US\$ for USD/],
    [{ 'launch.confirmed.xFilterVerifiedOnIphone': false }, /xFilterVerifiedOnIphone is not true/],
    [{ 'launch.confirmed.appStoreListingLive': 'yes' }, /appStoreListingLive is not true/],
    [{ 'launch.confirmed.on': '2999-01-01' }, /launch\.confirmed\.on is in the future/],
    [{ 'launch.confirmed.by': '' }, /does not name who confirmed/],
    [{ siteUrl: '' }, /siteUrl is not set/],
    [{ 'launch.sourceUrl': '' }, /launch\.sourceUrl is empty/],
    [{ 'launch.sourceUrl': 'http://code.launch.test/testbrick' }, /launch\.sourceUrl is not the address of a public repository/],
    [{ 'launch.sourceLicence': '[licence]' }, /launch\.sourceLicence still reads like a placeholder/],
    [{ 'launch.confirmed.sourceRepoPublic': false }, /sourceRepoPublic is not true/],
    [{ 'launch.confirmed.brickFactsChecked': false }, /brickFactsChecked is not true/],
    [{ 'launch.minimumIos': 'iOS 99. Works with Instagram too.' }, /names Instagram outside/],
    [{ 'launch.minimumIos': 'iOS 99. There are 37 left.' }, /says "37 left"/],
  ];
  for (const [change, message] of refused) {
    launchBuild(change, ({ status, stderr, has }) => {
      assert.equal(status, 1, JSON.stringify(change));
      assert.match(stderr, message);
      assert.equal(has('index.html'), false, JSON.stringify(change));
    });
  }
});

test('launch mode rejects identity values supplied by the environment', () => {
  build({ ...unsetEnv, SITE_MODE: 'launch', PRODUCT_NAME: 'Wrong product' }, ({ status, stderr }) => {
    assert.equal(status, 1);
    assert.match(stderr, /does not accept identity overrides: PRODUCT_NAME/);
  });
  build({ ...unsetEnv, SITE_MODE: 'launch', PRODUCT_NAME: '' }, ({ status, stderr }) => {
    assert.equal(status, 1);
    assert.match(stderr, /does not accept identity overrides: PRODUCT_NAME/);
  });
});

test('launch mode permits the shipped default with Brick comparison off', () => {
  launchBuild({
    'comparison.show': false,
    'launch.confirmed.nameCleared': true,
    'launch.confirmed.brickFactsChecked': false,
    'launch.confirmed.comparisonApproved': false,
  }, ({ status, stderr, read }) => {
    assert.equal(status, 0, stderr);
    assert.doesNotMatch(read('index.html'), /Compared with Brick|id="compare"/);
  });
});

test('an unused comparison does not require its metadata', () => {
  const config = launchConfig({ 'launch.confirmed.brickFactsChecked': false, 'launch.confirmed.comparisonApproved': false });
  delete config.comparison;
  build({ ...unsetEnv, config }, ({ status, stderr, read }) => {
    assert.equal(status, 0, stderr);
    assert.doesNotMatch(read('index.html'), /id="compare"|Is this Brick\?/);
  });
});

test('a public preview with Brick comparison requires the legal and fact checks', () => {
  const base = {
    name: 'OpenBrick', mode: 'preview', siteUrl: 'https://preview.test',
    comparison: { show: true, brickPrice: 'US$59.00', brickNightPrice: 'US$129.00', currency: 'USD', source: 'https://getbrick.com', checkedOn: '2026-11-12' },
    launch: { confirmed: { nameCleared: false, brickFactsChecked: true, comparisonApproved: true, by: 'Test Reviewer', on: '2026-11-12' } },
  };
  build({ config: base }, ({ status, stderr }) => {
    assert.equal(status, 1);
    assert.match(stderr, /public Brick comparison/);
  });
  build({ config: { ...base, launch: { confirmed: { nameCleared: true, brickFactsChecked: true, comparisonApproved: true, by: 'Test Reviewer', on: '2026-11-12' } } } }, ({ status }) => {
    assert.equal(status, 0);
  });
});

test('a public comparison refuses missing reviewer, stale facts and a mismatched currency', () => {
  const cases = [
    [{ 'launch.confirmed.by': '' }, /does not name who cleared/],
    [{ 'launch.confirmed.on': '' }, /must be a date/],
    [{ 'launch.confirmed.on': '2999-01-01' }, /is in the future/],
    [{ 'comparison.checkedOn': '2024-01-01' }, /must match launch\.confirmed\.on/],
    [{ 'comparison.brickNightPrice': 'A$89.00' }, /must start with US\$ for USD/],
  ];
  for (const [changes, message] of cases) {
    build({ ...unsetEnv, config: launchConfig({ mode: 'preview', ...changes }) }, ({ status, stderr, has }) => {
      assert.equal(status, 1, JSON.stringify(changes));
      assert.match(stderr, message);
      assert.equal(has('index.html'), false);
    });
  }
});

test('a launch draft is watermarked, unindexable, linkless and shows what is undecided', () => {
  build({ ...unsetEnv, SITE_MODE: 'launch-draft' }, ({ status, stdout, read, has }) => {
    assert.equal(status, 0);
    assert.match(stdout, /mode +launch-draft/);
    for (const page of ['index.html', 'privacy/index.html']) {
      const html = read(page);
      assert.match(html, /class="draft-banner"/, page);
      assert.match(html, /<meta name="robots" content="noindex">/, page);
      assert.doesNotMatch(html, /apps\.apple\.com|rel="canonical"/, page);
    }
    const home = read('index.html');
    assert.match(home, /<p class="offer-figure">Free<\/p>/);
    assert.doesNotMatch(home, /A\$|first 100|founder offer/i);
    assert.equal(has('offer/index.html'), false);
    assert.match(home, /aria-disabled="true">\[public source code address\]</);
    assert.match(home, /Intended public, \[licence\]/);
    assert.doesNotMatch(home, /Source<\/dt><dd>Public/);
    assert.doesNotMatch(home, /Read the source/);
    assert.match(home, /App&nbsp;Store link not set/);
    assert.equal(read('robots.txt'), 'User-agent: *\nDisallow: /\n');
    assert.equal(has('sitemap.txt'), false);
  });
});

test('a launch draft never links to a store and never takes a public address', () => {
  build({ ...unsetEnv, SITE_MODE: 'launch-draft', config: launchConfig({ siteUrl: '' }) }, ({ status, read }) => {
    assert.equal(status, 0);
    assert.doesNotMatch(read('index.html'), /apps\.apple\.com/);
    assert.match(read('index.html'), /class="draft-banner"/);
  });
  build({ ...unsetEnv, SITE_MODE: 'launch-draft', config: launchConfig() }, ({ status, stderr }) => {
    assert.equal(status, 1);
    assert.match(stderr, /launch-draft must not have a siteUrl/);
  });
});

test('a draft with the comparison enabled never claims the source is public today', () => {
  build({ ...unsetEnv, SITE_MODE: 'launch-draft', config: launchConfig({ siteUrl: '' }) }, ({ status, stderr, read }) => {
    assert.equal(status, 0, stderr);
    const home = read('index.html');
    assert.match(home, /Intended public, MIT/);
    assert.match(home, /Intended to be public under the MIT licence/);
    assert.doesNotMatch(home, /<dt>Source<\/dt><dd>Public|Yes\. It&rsquo;s public/);
  });
});

test('the preview hides the Brick comparison by default', () => {
  build({}, ({ status, read, has }) => {
    assert.equal(status, 0);
    const home = read('index.html');
    assert.doesNotMatch(home, /id="compare"|Compared with Brick|Brick sells/i);
    assert.doesNotMatch(home, /Read the source|free alternative|free forever/i);
    for (const photo of ['nfc-sticker-fingertip.jpg', 'ntag215-clear.jpg']) {
      assert.match(home, new RegExp(`src="/assets/photos/${photo}"`));
      assert.equal(has(`assets/photos/${photo}`), true);
    }
    assert.equal((home.match(/creativecommons\.org\/licenses\/by\/2\.0/g) ?? []).length, 1);
    // The brick wall under the sky (docs/design/BRAND-SYSTEM.md), light and dark, as decoration.
    assert.match(home, /<source srcset="\/assets\/brand\/hero-dark\.svg" media="\(prefers-color-scheme: dark\)">/);
    assert.match(home, /<img src="\/assets\/brand\/hero-light\.svg" width="1200" height="300" alt="">/);
    for (const art of ['hero-light.svg', 'hero-dark.svg']) assert.equal(has(`assets/brand/${art}`), true);
    assert.equal((home.match(/creativecommons\.org\/licenses\/by-sa\/4\.0/g) ?? []).length, 1);
  });
});

test('an explicitly enabled Brick comparison carries source, currency and disclaimer', () => {
  build({ config: { name: 'OpenBrick', mode: 'preview', comparison: {
    show: true, brickPrice: 'US$59.00', brickNightPrice: 'US$129.00', currency: 'USD',
    source: 'https://getbrick.com', checkedOn: '2026-11-12',
  } } }, ({ status, read }) => {
    assert.equal(status, 0);
    const home = read('index.html');
    const compare = home.match(/<section[^>]*id="compare"[\s\S]*?<\/section>/)[0];
    assert.match(compare, /<th scope="col">Brick<\/th><th scope="col">OpenBrick<\/th>/);
    assert.match(compare, /US\$59\.00 for a Brick/);
    assert.match(compare, /from https:\/\/getbrick\.com, read on 2026-11-12/);
    assert.match(compare, /Prices are shown in USD/);
    assert.match(compare, /isn&rsquo;t affiliated with Brick or Brick LLC/);
    assert.match(compare, /Brick is a product you can buy today\. OpenBrick isn&rsquo;t finished\./);
  });
});

test('the comparison is not printed without where and when its facts were read', () => {
  build({ ...unsetEnv, config: launchConfig({ 'comparison.checkedOn': '' }) }, ({ status, stderr }) => {
    assert.equal(status, 1);
    assert.match(stderr, /comparison\.checkedOn is empty/);
  });
});

test('an unknown mode fails the build', () => {
  build({ SITE_MODE: 'live' }, ({ status, stderr }) => {
    assert.equal(status, 1);
    assert.match(stderr, /mode must be one of preview, launch-draft, launch/);
  });
});
