// Example waitlist handler for a Cloudflare Worker with a D1 database.
// It is an example: nothing here is deployed. See ../README.md.
//
// What it keeps: an email address and three timestamps. No IP address, no
// user agent, no name. A signup that isn't confirmed is purged after 7 days.
//
//   POST /subscribe          { email, company }   start a signup, send one email
//   GET  /confirm?id&t       a page with a button (mail scanners follow links,
//   POST /confirm             so a GET never changes anything)
//   GET  /delete?id&t        a page with a button
//   POST /delete             delete by the link in an email (also one-click)
//   POST /delete-by-email    { email }             delete from the privacy page

import site from '../../site.config.json' with { type: 'json' };

const NAME = site.name;

const CONFIRM_TTL = 48 * 60 * 60;
const PENDING_TTL = 7 * 24 * 60 * 60;
const RESEND_COOLDOWN = 15 * 60;
const DEFAULT_HOURLY_CAP = 60;
const MAX_BODY = 2048;
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: cors(request, env) });
    }
    if (request.method === 'POST' && !allowedOrigin(request, env, url)) {
      return reply(request, env, 403, 'refused');
    }
    if (Number(request.headers.get('Content-Length') || 0) > MAX_BODY) {
      return reply(request, env, 413, 'refused');
    }

    switch (`${request.method} ${url.pathname}`) {
      case 'POST /subscribe':
        return subscribe(request, env, url);
      case 'GET /confirm':
        return confirmPage(request, env, url);
      case 'POST /confirm':
        return confirm(request, env, url);
      case 'GET /delete':
        return deletePage(request, env, url);
      case 'POST /delete':
        return deleteByLink(request, env, url);
      case 'POST /delete-by-email':
        return deleteByEmail(request, env);
      default:
        return reply(request, env, 404, 'missing');
    }
  },

  // Cron trigger: drop signups that were never confirmed.
  async scheduled(event, env, ctx) {
    ctx.waitUntil(purge(env));
  },
};

export async function purge(env, now = seconds()) {
  return env.DB.prepare('DELETE FROM signups WHERE confirmed_at IS NULL AND created_at < ?')
    .bind(now - PENDING_TTL)
    .run();
}

async function subscribe(request, env, url) {
  const fields = await readFields(request);

  // A filled honeypot gets the same answer as a real signup, and nothing else.
  if (fields.company) return reply(request, env, 200, 'pending');

  const email = normalise(fields.email);
  if (!email) return reply(request, env, 400, 'invalid');
  if (!(await withinLimit(request, env))) return reply(request, env, 429, 'limited');

  const now = seconds();
  const row = await env.DB.prepare(
    'SELECT id, created_at, confirmed_at, confirm_sent_at FROM signups WHERE email = ?',
  )
    .bind(email)
    .first();

  // Already on the list, or emailed a moment ago: say the same thing and send
  // nothing, so the form can't be used to test who has signed up or to flood
  // an inbox.
  if (row?.confirmed_at) return reply(request, env, 200, 'pending');
  if (row && now - row.confirm_sent_at < RESEND_COOLDOWN) return reply(request, env, 200, 'pending');

  let id = row?.id;
  let createdAt = row?.created_at;
  if (row) {
    await env.DB.prepare('UPDATE signups SET confirm_sent_at = ? WHERE id = ?').bind(now, id).run();
  } else {
    const cap = Number(env.MAX_SIGNUPS_PER_HOUR || DEFAULT_HOURLY_CAP);
    const recent = await env.DB.prepare('SELECT COUNT(*) AS n FROM signups WHERE created_at > ?')
      .bind(now - 3600)
      .first();
    if (recent.n >= cap) return reply(request, env, 429, 'limited');

    id = randomId();
    createdAt = now;
    await env.DB.prepare(
      'INSERT INTO signups (id, email, created_at, confirm_sent_at) VALUES (?, ?, ?, ?)',
    )
      .bind(id, email, now, now)
      .run();
  }

  const links = {
    confirm: `${url.origin}/confirm?id=${id}&t=${await sign(env, 'confirm', id, now)}`,
    remove: `${url.origin}/delete?id=${id}&t=${await sign(env, 'delete', id, createdAt)}`,
  };
  const sent = await sendConfirmation(env, email, links);
  if (!sent) {
    // Don't keep an address that can never be confirmed.
    if (!row) await env.DB.prepare('DELETE FROM signups WHERE id = ?').bind(id).run();
    return reply(request, env, 502, 'unavailable');
  }
  return reply(request, env, 200, 'pending');
}

async function confirmPage(request, env, url) {
  const row = await pendingRow(env, url.searchParams.get('id'), url.searchParams.get('t'));
  if (!row) return reply(request, env, 410, 'expired');
  return html(
    200,
    'Confirm your address.',
    `<p>Press the button to join the ${escapeHtml(NAME)} waitlist.</p>
     <form method="post" action="/confirm">
       <input type="hidden" name="id" value="${escapeHtml(url.searchParams.get('id'))}">
       <input type="hidden" name="t" value="${escapeHtml(url.searchParams.get('t'))}">
       <button type="submit">Confirm my address</button>
     </form>`,
  );
}

async function confirm(request, env, url) {
  const fields = { ...Object.fromEntries(url.searchParams), ...(await readFields(request)) };
  const row = await pendingRow(env, fields.id, fields.t);
  if (!row) return reply(request, env, 410, 'expired');
  await env.DB.prepare('UPDATE signups SET confirmed_at = ? WHERE id = ? AND confirmed_at IS NULL')
    .bind(seconds(), row.id)
    .run();
  return reply(request, env, 200, 'confirmed');
}

// A row whose confirm token checks out and hasn't run out. Already confirmed
// rows still match, so pressing the link twice isn't an error.
async function pendingRow(env, id, token) {
  if (!id || !token) return null;
  const row = await env.DB.prepare(
    'SELECT id, confirmed_at, confirm_sent_at FROM signups WHERE id = ?',
  )
    .bind(String(id))
    .first();
  if (!row) return null;
  if (!(await verify(env, 'confirm', row.id, row.confirm_sent_at, token))) return null;
  if (!row.confirmed_at && seconds() - row.confirm_sent_at > CONFIRM_TTL) return null;
  return row;
}

async function deletePage(request, env, url) {
  const row = await deletableRow(env, url.searchParams.get('id'), url.searchParams.get('t'));
  if (!row) return reply(request, env, 200, 'nothing');
  return html(
    200,
    'Delete your address?',
    `<p>This takes it off the ${escapeHtml(NAME)} waitlist. No copy is kept.</p>
     <form method="post" action="/delete">
       <input type="hidden" name="id" value="${escapeHtml(url.searchParams.get('id'))}">
       <input type="hidden" name="t" value="${escapeHtml(url.searchParams.get('t'))}">
       <button type="submit">Delete it</button>
     </form>`,
  );
}

// The id and token come from the form on the page above, or from the query
// string when a mail client sends a one-click unsubscribe (RFC 8058).
async function deleteByLink(request, env, url) {
  const fields = { ...Object.fromEntries(url.searchParams), ...(await readFields(request)) };
  const row = await deletableRow(env, fields.id, fields.t);
  if (!row) return reply(request, env, 200, 'nothing');
  await env.DB.prepare('DELETE FROM signups WHERE id = ?').bind(row.id).run();
  return reply(request, env, 200, 'deleted');
}

async function deletableRow(env, id, token) {
  if (!id || !token) return null;
  const row = await env.DB.prepare('SELECT id, created_at FROM signups WHERE id = ?')
    .bind(String(id))
    .first();
  if (!row) return null;
  return (await verify(env, 'delete', row.id, row.created_at, token)) ? row : null;
}

// From the form on the privacy page. There is no confirmation step: deleting
// is always safe, and asking for proof would mean keeping the address longer.
// The answer is the same whether or not the address was on the list.
async function deleteByEmail(request, env) {
  const fields = await readFields(request);
  if (fields.company) return reply(request, env, 200, 'deleted');
  const email = normalise(fields.email);
  if (!email) return reply(request, env, 400, 'invalid');
  if (!(await withinLimit(request, env))) return reply(request, env, 429, 'limited');
  await env.DB.prepare('DELETE FROM signups WHERE email = ?').bind(email).run();
  return reply(request, env, 200, 'deleted');
}

// The delete link for an address already on the list, for use in later emails.
export async function deleteLink(env, origin, row) {
  return `${origin}/delete?id=${row.id}&t=${await sign(env, 'delete', row.id, row.created_at)}`;
}

// --- Email ---------------------------------------------------------------

async function sendConfirmation(env, to, links) {
  const text = [
    `Someone, hopefully you, added this address to the ${NAME} waitlist.`,
    '',
    'To confirm it, open this link and press the button:',
    links.confirm,
    '',
    "The link works for 48 hours. If you don't use it, the address is deleted after 7 days and no more email is sent to it.",
    '',
    'To delete the address now:',
    links.remove,
    '',
    `${NAME} is an iPhone app, still in development, that hides explicit photos and videos in X and Instagram.`,
  ].join('\n');

  // For "wrangler dev" only: prints the email instead of sending it.
  if (env.EMAIL_PROVIDER === 'log') {
    console.log(text);
    return true;
  }

  try {
    const response = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${env.RESEND_API_KEY}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        from: `${NAME} <${env.FROM_ADDRESS}>`,
        to: [to],
        subject: `Confirm your place on the ${NAME} waitlist`,
        text,
        headers: {
          'List-Unsubscribe': `<${links.remove}>`,
          'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click',
        },
      }),
    });
    return response.ok;
  } catch {
    return false;
  }
}

// --- Limits and origins --------------------------------------------------

// The Workers rate limiter counts in memory at the edge for 60 seconds. The key
// is a keyed hash of the address, so the IP itself is never handed over, stored
// or logged.
async function withinLimit(request, env) {
  if (!env.SIGNUP_LIMITER) return true;
  const ip = request.headers.get('CF-Connecting-IP') || 'unknown';
  const { success } = await env.SIGNUP_LIMITER.limit({ key: await mac(env, `limit:${ip}`) });
  return success;
}

// Browsers send Origin on a POST. Accept the site, this worker's own pages,
// and "null" (what a form post sends from a page with a no-referrer policy).
// Mail clients doing a one-click unsubscribe send none.
function allowedOrigin(request, env, url) {
  const origin = request.headers.get('Origin');
  return !origin || origin === 'null' || origin === env.SITE_ORIGIN || origin === url.origin;
}

function cors(request, env) {
  const headers = { Vary: 'Origin' };
  if (request.headers.get('Origin') === env.SITE_ORIGIN) {
    headers['Access-Control-Allow-Origin'] = env.SITE_ORIGIN;
    headers['Access-Control-Allow-Methods'] = 'POST';
    headers['Access-Control-Allow-Headers'] = 'Content-Type, Accept';
    headers['Access-Control-Max-Age'] = '86400';
  }
  return headers;
}

// --- Tokens --------------------------------------------------------------

// Links carry an HMAC over the row id, so no token is stored and no email
// address appears in a URL.
async function key(env) {
  if (!env.TOKEN_SECRET) throw new Error('TOKEN_SECRET is not set.');
  return crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(env.TOKEN_SECRET),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign', 'verify'],
  );
}

async function mac(env, text) {
  const bytes = await crypto.subtle.sign('HMAC', await key(env), new TextEncoder().encode(text));
  return base64url(new Uint8Array(bytes));
}

const sign = (env, purpose, id, stamp) => mac(env, `${purpose}:${id}:${stamp}`);

async function verify(env, purpose, id, stamp, token) {
  let given;
  try {
    given = Uint8Array.from(atob(String(token).replaceAll('-', '+').replaceAll('_', '/')), (c) =>
      c.charCodeAt(0),
    );
  } catch {
    return false;
  }
  const text = new TextEncoder().encode(`${purpose}:${id}:${stamp}`);
  return crypto.subtle.verify('HMAC', await key(env), given, text);
}

const base64url = (bytes) =>
  btoa(String.fromCharCode(...bytes))
    .replaceAll('+', '-')
    .replaceAll('/', '_')
    .replaceAll('=', '');

const randomId = () => base64url(crypto.getRandomValues(new Uint8Array(16)));

// --- Requests and responses ----------------------------------------------

const seconds = () => Math.floor(Date.now() / 1000);

function normalise(value) {
  const email = String(value ?? '').trim().toLowerCase();
  return email.length <= 254 && EMAIL.test(email) ? email : '';
}

// JSON from the site's script, form fields from a plain form post.
async function readFields(request) {
  try {
    const body = await request.text();
    if (body.length > MAX_BODY) return {};
    if ((request.headers.get('Content-Type') || '').includes('application/json')) {
      const data = JSON.parse(body);
      return data && typeof data === 'object' ? data : {};
    }
    return Object.fromEntries(new URLSearchParams(body));
  } catch {
    return {};
  }
}

const outcomes = {
  pending: ['Check your inbox.', "There's one link to confirm, and then you're on the list."],
  confirmed: [
    "You're on the list.",
    `You'll hear when there's a version of ${NAME} to try. Every email has a link that deletes your address.`,
  ],
  deleted: ["It's deleted.", `If that address was on the ${NAME} waitlist, it's gone, and no copy is kept.`],
  nothing: ['Nothing to delete.', 'No address is held for this link. It may already have been deleted.'],
  expired: [
    'That link has run out.',
    'Confirmation links work for 48 hours. Join again from the site and a new one is sent.',
  ],
  invalid: ["That doesn't look like an email address.", 'Go back, check it and try again.'],
  limited: ['Too many tries from here.', 'Give it a few minutes.'],
  unavailable: ["That didn't go through.", 'The confirmation email could not be sent. Try again in a minute.'],
  refused: ['That request was refused.', 'Use the form on the site.'],
  missing: ["This page isn't here.", 'The address may be mistyped.'],
};

// JSON for the site's script, a small page for everyone else.
function reply(request, env, status, outcome) {
  if ((request.headers.get('Accept') || '').includes('application/json')) {
    return new Response(JSON.stringify({ ok: status < 400, state: outcome }), {
      status,
      headers: {
        'Content-Type': 'application/json',
        'Cache-Control': 'no-store',
        ...cors(request, env),
      },
    });
  }
  const [heading, line] = outcomes[outcome];
  const back = env.SITE_ORIGIN
    ? `<p><a href="${escapeHtml(env.SITE_ORIGIN)}/">Back to ${escapeHtml(NAME)}</a></p>`
    : '';
  return html(status, heading, `<p>${escapeHtml(line)}</p>${back}`);
}

function html(status, heading, body) {
  const nonce = randomId();
  const document = `<!doctype html>
<html lang="en-AU">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<meta name="color-scheme" content="light dark">
<title>${escapeHtml(heading)} ${escapeHtml(NAME)}</title>
<style nonce="${nonce}">
  :root { --paper: #f6f5f1; --ink: #1a1a18; --quiet: #6b6a65; color-scheme: light dark; }
  @media (prefers-color-scheme: dark) { :root { --paper: #111110; --ink: #edebe6; --quiet: #9a988f; } }
  body { margin: 0; padding: 12vh 1.5rem; background: var(--paper); color: var(--ink);
    font: 400 1.0625rem/1.6 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; }
  main { max-width: 34rem; margin: 0 auto; }
  h1 { margin: 0 0 1.5rem; font: 400 2.5rem/1.05 ui-serif, "New York", Georgia, serif; letter-spacing: -0.02em; }
  p { margin: 0 0 1rem; }
  a { color: inherit; text-underline-offset: 0.22em; text-decoration-thickness: 1px; }
  button { min-height: 3.25rem; margin-top: 1rem; padding: 0.75rem 1.75rem; border: 1px solid var(--ink);
    border-radius: 2px; background: transparent; color: var(--ink); font: 500 1rem/1.2 inherit; cursor: pointer; }
  button:hover { background: var(--ink); color: var(--paper); }
  :focus-visible { outline: 2px solid var(--ink); outline-offset: 3px; }
</style>
<main>
  <h1>${escapeHtml(heading)}</h1>
  ${body}
</main>
</html>`;
  return new Response(document, {
    status,
    headers: {
      'Content-Type': 'text/html; charset=utf-8',
      'Cache-Control': 'no-store',
      'Referrer-Policy': 'no-referrer',
      'X-Content-Type-Options': 'nosniff',
      'Content-Security-Policy': `default-src 'none'; style-src 'nonce-${nonce}'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'`,
    },
  });
}

const escapeHtml = (value) =>
  String(value ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
