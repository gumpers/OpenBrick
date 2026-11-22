// Run from Site/ with: node --test waitlist-worker/test/worker.test.mjs
// Nothing here touches the network: the email provider's API is replaced.

import assert from 'node:assert/strict';
import { afterEach, beforeEach, test } from 'node:test';

import worker, { deleteLink, purge } from '../src/index.js';
import { database } from './d1.mjs';

const SITE = 'https://site.example';
const WORKER = 'https://waitlist.example';
const realFetch = globalThis.fetch;
const realNow = Date.now;

let env;
let sent;
let providerOk;

beforeEach(() => {
  sent = [];
  providerOk = true;
  env = {
    DB: database(),
    SITE_ORIGIN: SITE,
    TOKEN_SECRET: 'test-secret-not-a-real-one',
    EMAIL_PROVIDER: 'resend',
    RESEND_API_KEY: 'test-key',
    FROM_ADDRESS: 'waitlist@site.example',
  };
  globalThis.fetch = async (url, init) => {
    sent.push({ url: String(url), ...JSON.parse(init.body) });
    return new Response('{}', { status: providerOk ? 200 : 500 });
  };
});

afterEach(() => {
  globalThis.fetch = realFetch;
  Date.now = realNow;
});

const rows = () => env.DB.raw.prepare('SELECT * FROM signups ORDER BY created_at').all();

const post = (path, fields, headers = {}) =>
  worker.fetch(
    new Request(WORKER + path, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json',
        Origin: SITE,
        'CF-Connecting-IP': '203.0.113.7',
        'User-Agent': 'Test Browser/1.0',
        ...headers,
      },
      body: JSON.stringify(fields),
    }),
    env,
  );

const get = (url) => worker.fetch(new Request(url, { headers: { Accept: 'text/html' } }), env);

const linkIn = (email, path) => new URL(email.text.split('\n').find((line) => line.includes(path)));

const pressButton = (link) =>
  worker.fetch(
    new Request(`${WORKER}${link.pathname}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', Origin: WORKER, Accept: 'text/html' },
      body: link.searchParams.toString(),
    }),
    env,
  );

test('a signup keeps the address and three timestamps, and nothing about the caller', async () => {
  const response = await post('/subscribe', { email: '  Reader@Example.com ', company: '' });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true, state: 'pending' });

  const [row] = rows();
  assert.deepEqual(Object.keys(row).sort(), ['confirm_sent_at', 'confirmed_at', 'created_at', 'email', 'id']);
  assert.equal(row.email, 'reader@example.com');
  assert.equal(row.confirmed_at, null);
  assert.ok(!JSON.stringify(rows()).includes('203.0.113.7'));
  assert.ok(!JSON.stringify(rows()).includes('Test Browser'));
});

test('one plain-text email goes out, with a confirm link, a delete link and one-click unsubscribe', async () => {
  await post('/subscribe', { email: 'reader@example.com' });
  assert.equal(sent.length, 1);
  const [email] = sent;
  assert.equal(email.url, 'https://api.resend.com/emails');
  assert.deepEqual(email.to, ['reader@example.com']);
  assert.equal(email.html, undefined);
  assert.equal(linkIn(email, '/confirm').origin, WORKER);
  assert.equal(email.headers['List-Unsubscribe'], `<${linkIn(email, '/delete')}>`);
  assert.equal(email.headers['List-Unsubscribe-Post'], 'List-Unsubscribe=One-Click');
  // No address in any link, and nothing about the caller in the email.
  assert.ok(!linkIn(email, '/confirm').search.includes('example.com'));
  assert.ok(!JSON.stringify(email).includes('203.0.113.7'));
});

test('a filled honeypot gets the usual answer, and nothing is stored or sent', async () => {
  const response = await post('/subscribe', { email: 'bot@example.com', company: 'Acme' });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true, state: 'pending' });
  assert.equal(rows().length, 0);
  assert.equal(sent.length, 0);
});

test('an address that is not an address is refused', async () => {
  for (const email of ['', 'nope', 'a@b', 'a b@example.com', `${'x'.repeat(250)}@example.com`]) {
    const response = await post('/subscribe', { email });
    assert.equal(response.status, 400, email);
  }
  assert.equal(rows().length, 0);
  assert.equal(sent.length, 0);
});

test('following the link changes nothing; pressing the button confirms', async () => {
  await post('/subscribe', { email: 'reader@example.com' });
  const link = linkIn(sent[0], '/confirm');

  const page = await get(link);
  assert.equal(page.status, 200);
  assert.match(await page.text(), /<button type="submit">Confirm my address<\/button>/);
  assert.equal(rows()[0].confirmed_at, null);

  const done = await pressButton(link);
  assert.equal(done.status, 200);
  assert.match(await done.text(), /on the list/);
  assert.ok(rows()[0].confirmed_at > 0);

  // Pressing it again is not an error.
  assert.equal((await pressButton(link)).status, 200);
});

test('a wrong or tampered confirm link does nothing', async () => {
  await post('/subscribe', { email: 'reader@example.com' });
  const link = linkIn(sent[0], '/confirm');
  link.searchParams.set('t', `${link.searchParams.get('t').slice(0, -2)}AA`);
  assert.equal((await get(link)).status, 410);
  assert.equal((await pressButton(link)).status, 410);

  const other = linkIn(sent[0], '/delete');
  other.pathname = '/confirm'; // a delete token is not a confirm token
  assert.equal((await pressButton(other)).status, 410);
  assert.equal(rows()[0].confirmed_at, null);
});

test('a confirm link runs out after 48 hours', async () => {
  await post('/subscribe', { email: 'reader@example.com' });
  const link = linkIn(sent[0], '/confirm');
  Date.now = () => realNow() + 49 * 60 * 60 * 1000;
  assert.equal((await pressButton(link)).status, 410);
  assert.equal(rows()[0].confirmed_at, null);
});

test('asking again says the same thing and does not send a second email straight away', async () => {
  const first = await post('/subscribe', { email: 'reader@example.com' });
  const again = await post('/subscribe', { email: 'READER@example.com' });
  assert.deepEqual(await again.json(), await first.json());
  assert.equal(sent.length, 1);
  assert.equal(rows().length, 1);

  // After the cooldown a new link is sent, and the old one stops working.
  const oldLink = linkIn(sent[0], '/confirm');
  Date.now = () => realNow() + 16 * 60 * 1000;
  await post('/subscribe', { email: 'reader@example.com' });
  assert.equal(sent.length, 2);
  assert.equal((await pressButton(oldLink)).status, 410);
  assert.equal((await pressButton(linkIn(sent[1], '/confirm'))).status, 200);
});

test('an address already on the list gets the same answer and no email', async () => {
  const first = await post('/subscribe', { email: 'reader@example.com' });
  await pressButton(linkIn(sent[0], '/confirm'));
  Date.now = () => realNow() + 60 * 60 * 1000;

  const again = await post('/subscribe', { email: 'reader@example.com' });
  assert.equal(again.status, first.status);
  assert.deepEqual(await again.json(), await first.json());
  assert.equal(sent.length, 1);
});

test('the delete link asks first, then deletes the row', async () => {
  await post('/subscribe', { email: 'reader@example.com' });
  const link = linkIn(sent[0], '/delete');

  const page = await get(link);
  assert.match(await page.text(), /<button type="submit">Delete it<\/button>/);
  assert.equal(rows().length, 1);

  const done = await pressButton(link);
  assert.equal(done.status, 200);
  assert.equal(rows().length, 0);

  // The link is dead afterwards, and says so without an error.
  assert.match(await (await get(link)).text(), /Nothing to delete/);
});

test('a mail client can delete in one click, with no browser and no Origin', async () => {
  await post('/subscribe', { email: 'reader@example.com' });
  const link = linkIn(sent[0], '/delete');
  const response = await worker.fetch(
    new Request(link, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: 'List-Unsubscribe=One-Click',
    }),
    env,
  );
  assert.equal(response.status, 200);
  assert.equal(rows().length, 0);
});

test('the delete link keeps working after confirmation, for later emails', async () => {
  await post('/subscribe', { email: 'reader@example.com' });
  await pressButton(linkIn(sent[0], '/confirm'));
  const link = new URL(await deleteLink(env, WORKER, rows()[0]));
  assert.equal(String(link), String(linkIn(sent[0], '/delete')));
  await pressButton(link);
  assert.equal(rows().length, 0);
});

test('deleting by address answers the same whether or not it was on the list', async () => {
  await post('/subscribe', { email: 'reader@example.com' });
  const known = await post('/delete-by-email', { email: 'Reader@example.com' });
  const unknown = await post('/delete-by-email', { email: 'stranger@example.com' });
  assert.equal(known.status, 200);
  assert.deepEqual(await known.json(), await unknown.json());
  assert.equal(rows().length, 0);
});

test('the rate limiter is keyed by a hash, never the address itself', async () => {
  const keys = [];
  env.SIGNUP_LIMITER = {
    limit: async ({ key }) => {
      keys.push(key);
      return { success: keys.length <= 2 };
    },
  };
  assert.equal((await post('/subscribe', { email: 'one@example.com' })).status, 200);
  assert.equal((await post('/subscribe', { email: 'two@example.com' })).status, 200);
  const third = await post('/subscribe', { email: 'three@example.com' });
  assert.equal(third.status, 429);
  assert.deepEqual(await third.json(), { ok: false, state: 'limited' });
  assert.equal((await post('/delete-by-email', { email: 'one@example.com' })).status, 429);

  assert.equal(new Set(keys).size, 1);
  assert.ok(!keys[0].includes('203.0.113.7'));
  assert.equal(rows().length, 2);
});

test('new addresses stop being accepted past the hourly cap', async () => {
  env.MAX_SIGNUPS_PER_HOUR = '3';
  for (const who of ['a', 'b', 'c']) {
    assert.equal((await post('/subscribe', { email: `${who}@example.com` })).status, 200);
  }
  assert.equal((await post('/subscribe', { email: 'd@example.com' })).status, 429);
  assert.equal(rows().length, 3);
  assert.equal(sent.length, 3);

  Date.now = () => realNow() + 61 * 60 * 1000;
  assert.equal((await post('/subscribe', { email: 'd@example.com' })).status, 200);
});

test('if the email cannot be sent, the address is not kept', async () => {
  providerOk = false;
  const response = await post('/subscribe', { email: 'reader@example.com' });
  assert.equal(response.status, 502);
  assert.equal(rows().length, 0);
});

test('unconfirmed signups are purged after 7 days; confirmed ones stay', async () => {
  await post('/subscribe', { email: 'stays@example.com' });
  await pressButton(linkIn(sent[0], '/confirm'));
  await post('/subscribe', { email: 'goes@example.com' });

  const now = Math.floor(realNow() / 1000);
  await purge(env, now + 6 * 24 * 60 * 60);
  assert.equal(rows().length, 2);
  await purge(env, now + 8 * 24 * 60 * 60);
  assert.deepEqual(rows().map((row) => row.email), ['stays@example.com']);
});

test('the cron trigger runs the purge', async () => {
  await post('/subscribe', { email: 'goes@example.com' });
  Date.now = () => realNow() + 8 * 24 * 60 * 60 * 1000;
  const waiting = [];
  await worker.scheduled({}, env, { waitUntil: (promise) => waiting.push(promise) });
  await Promise.all(waiting);
  assert.equal(rows().length, 0);
});

test('a post from another site is refused', async () => {
  const response = await post('/subscribe', { email: 'reader@example.com' }, { Origin: 'https://elsewhere.example' });
  assert.equal(response.status, 403);
  assert.equal(response.headers.get('Access-Control-Allow-Origin'), null);
  assert.equal(rows().length, 0);
});

test('only the site may call from a browser', async () => {
  const preflight = (origin) =>
    worker.fetch(new Request(`${WORKER}/subscribe`, { method: 'OPTIONS', headers: { Origin: origin } }), env);
  assert.equal((await preflight(SITE)).headers.get('Access-Control-Allow-Origin'), SITE);
  assert.equal((await preflight('https://elsewhere.example')).headers.get('Access-Control-Allow-Origin'), null);

  const response = await post('/subscribe', { email: 'reader@example.com' });
  assert.equal(response.headers.get('Access-Control-Allow-Origin'), SITE);
});

test('a plain form post, with no script, gets a small page back', async () => {
  const response = await worker.fetch(
    new Request(`${WORKER}/subscribe`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', Origin: 'null', Accept: 'text/html' },
      body: 'email=reader%40example.com&company=',
    }),
    env,
  );
  assert.equal(response.status, 200);
  assert.match(response.headers.get('Content-Type'), /text\/html/);
  assert.match(response.headers.get('Content-Security-Policy'), /default-src 'none'/);
  assert.match(await response.text(), /Check your inbox/);
  assert.equal(rows().length, 1);
});

test('an oversized body and an unknown path are turned away', async () => {
  const big = await post('/subscribe', { email: 'reader@example.com', company: '', pad: 'x'.repeat(5000) });
  assert.equal(big.status, 400);
  assert.equal(rows().length, 0);
  assert.equal((await get(`${WORKER}/admin`)).status, 404);
});
