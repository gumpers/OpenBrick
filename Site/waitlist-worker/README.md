# Waitlist handler (example, not deployed)

An example of what `WAITLIST_ENDPOINT` can point at: one Cloudflare Worker with a
D1 database. **Nothing here is deployed, no account has been created and no
money has been spent.** The config is named `wrangler.example.toml` and its
database id is a placeholder, so `wrangler deploy` fails here until someone
fills it in on purpose.

Email addresses are personal data. Everything this handler does with them has
to match what the site's privacy page says (`../src/pages/privacy.html`). If you
change one, change the other in the same commit.

## What it does

| | |
| --- | --- |
| Double opt-in | `POST /subscribe` stores the address as unconfirmed and sends one email. The link in it opens a page with a button; pressing the button confirms. A plain GET never changes anything, because mail scanners follow links. Links run out after 48 hours. |
| Purge | A daily cron deletes anything still unconfirmed after 7 days. |
| Honeypot | The form has a hidden `company` field. If it's filled, the handler answers as usual and stores and sends nothing. |
| Rate limiting | Three layers: Cloudflare's rate limiter (5 a minute per caller), one confirmation email per address per 15 minutes, and a cap on new addresses per hour across everyone (60 by default). |
| No IP storage | The table has no column for it. The rate limiter is keyed by an HMAC of the caller's address, counted in memory for 60 seconds. Worker logs are switched off in the config. |
| No enumeration | A new address, a pending one and a confirmed one all get the same answer, so the form can't be used to find out who has signed up. |
| Deletion | Three ways: the link in every email (`/delete`), one-click unsubscribe from the mail client (RFC 8058), and the form on the privacy page (`/delete-by-email`). The row is deleted, not flagged. |
| Origin check | Browser posts are accepted from `SITE_ORIGIN` only. |

What's stored, in full, is in [`schema.sql`](schema.sql): a random id, the
address, and three timestamps.

Two trade-offs to know about:

- **Deleting by address needs no proof.** Anyone who knows an address can take
  it off the list. That was chosen over the alternative, which is sending a
  "confirm your deletion" email and holding the address longer. The worst case
  is that someone has to join again.
- **The limits are for a small list.** The hourly cap means a real spike in
  interest answers "try again in a few minutes" rather than sending more email
  than the free tier allows. Raise `MAX_SIGNUPS_PER_HOUR` if that happens.

The product name comes from `../site.config.json`, the same single place the
site reads it from.

## Tests

From `Site/`, with Node 22.13 or later (it uses the built-in `node:sqlite` as a
stand-in for D1, and nothing from npm):

```sh
node --test waitlist-worker/test/worker.test.mjs
```

22 tests, covering each row of the table above. They run the handler in Node
against an in-memory database with the email API replaced. **They don't run it
inside Cloudflare's runtime**, so the rate limiter binding, the cron trigger and
real email delivery are untested until someone runs `wrangler dev`.

## Provider options and costs

Prices are in US dollars as published on 11 November 2026. Check them again
before committing to anything: they change, and one figure below is second-hand.

| Option | What it costs | Notes |
| --- | --- | --- |
| **Cloudflare Worker + D1 + Resend** (this example) | Free at waitlist size. Workers free plan: 100,000 requests a day. D1 free plan: 5 GB, with daily read and write limits far above this use (figure from a third-party summary, not checked against Cloudflare's own page). Resend free plan: 3,000 emails a month, 100 a day, 1 domain; sending pauses at the cap rather than charging. Resend Pro is $20 a month for 50,000. | Two accounts. Data sits with two companies, both of which have to be named on the privacy page. Needs DNS records on the sending domain (below). |
| Cloudflare Worker + D1 + Cloudflare Email Service | Needs the Workers Paid plan, $5 a month, which includes 3,000 emails; $0.35 per 1,000 after that. | One company instead of two. Still in beta when checked. Would mean replacing `sendConfirmation` in `src/index.js`. |
| A hosted list (Buttondown, Mailchimp and similar) | Usually free for a small list, paid past a subscriber count. Not priced here. | Least work, and no code to run. But most add open and click tracking by default, keep IP addresses, and put their own branding and footer on the email. Each of those would contradict the privacy page unless switched off. |
| No list | Free. | Replace the form with "watch this page". Collects nothing. Worth considering if nobody wants to be responsible for a list of addresses. |

Whichever is chosen, **sending email from a domain needs SPF and DKIM records
added to that domain's DNS**, and DMARC is strongly advised. Without them the
confirmation emails go to spam. That is a DNS change, so it needs the maintainer.

## What turning it on would take

All of this needs the maintainer: an account, a domain, secrets, and a decision about
who is responsible for the list. None of it has been done.

1. Create a Cloudflare account and a Resend account.
2. Verify a sending domain with Resend (SPF and DKIM records in DNS).
3. Copy the config and create the database:

   ```sh
   cd Site/waitlist-worker
   cp wrangler.example.toml wrangler.toml      # wrangler.toml stays out of git
   npx wrangler@4 d1 create waitlist           # paste the id into wrangler.toml
   npx wrangler@4 d1 execute waitlist --remote --file schema.sql
   ```

4. Fill in `SITE_ORIGIN` and `FROM_ADDRESS` in `wrangler.toml`, then set the two
   secrets. They are never written to a file:

   ```sh
   npx wrangler@4 secret put TOKEN_SECRET      # paste the output of: openssl rand -base64 32
   npx wrangler@4 secret put RESEND_API_KEY    # a key with sending access only
   ```

5. Try it locally first, with `EMAIL_PROVIDER = "log"` so the email is printed
   instead of sent: `npx wrangler@4 dev`.
6. `npx wrangler@4 deploy`, then build the site with the worker's URL as
   `WAITLIST_ENDPOINT` and every `privacy.*` field in `site.config.json` filled
   in. The site's build refuses to turn the form on until they are.

Wrangler's flags and the rate-limit config format change between versions.
The config here was written from the documentation and has not been run
through `wrangler`, so expect to adjust it.

## Before it's switched on

- Fill in the privacy page's operator, contact address and the names of the
  companies that hold the data, and have someone qualified read the page. It was
  drafted from how this code behaves, not reviewed by a lawyer.
- Sending the "there's a version to try" email is not in this example. When it's
  written, each email must carry the delete link (`deleteLink` in
  `src/index.js`) and the same one-click unsubscribe headers.
- Decide when the list is deleted. The privacy page says "until you delete it,
  or until the list isn't needed any more".
