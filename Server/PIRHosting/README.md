# Hosted PIR service: deployment kit

Status: ready to deploy, **not deployed**. No account, spend, DNS or Apple onboarding has happened. It targets Fly.io (`syd`) and builds on the staging design in [docs/PIR-HOSTING.md](../../docs/PIR-HOSTING.md). Once a provider account and a domain are chosen, what's left is creating the account and running `deploy.sh --apply`.

## What's here

| File | What it does |
|---|---|
| `Dockerfile` | Builds PIRService (Vendor/ApplePIR, pinned toolchain), which is also the Privacy Pass issuer, with one published dataset baked in. A new dataset means a new image, so rolling back a dataset means deploying the previous image. `--target tools` builds PIRProcessDatabase for publishing. |
| `fly.toml` | Fly.io `syd`: one always-on machine on `shared-cpu-2x`, 1 GB (sized from the load test). Health check on the issuer directory. Secrets are mounted as files. |
| `secrets.names` | The two secrets, by name only. |
| `make-issuer-key.sh` | Makes the issuer key (RSA-2048 PEM, mode 0600). It never prints the key and refuses to overwrite one. |
| `make-service-config.py` | Writes `service-config.json` (user tokens, the use case and the shard count), mode 0600. It never prints a token. |
| `publish-shards.py` | Turns the weekly dataset build into shards, checks that they pair with the Bloom manifest, and writes `build/dataset/` locally. `verify` re-checks it. Uploads nothing. |
| `deploy.sh` | Checks, creates the app, imports secrets, deploys, adds the stopped standby, then adds certificates. **Prints its plan unless given `--apply`.** |
| `check-issuer.py` | Conformance: no redirects, an RFC 9578 issuer directory, and RFC 9458 OHTTP key configs if any are served. |
| `loadtest.sh`, `LoadTest/` | Local load test and conformance run on the PC (see "Load test"). |

The vendored service now loads the issuer key from `PIR_ISSUER_PRIVATE_KEY_FILE`. With `PIR_REQUIRE_ISSUER_KEY=1`, which the image sets, it refuses to start without one (`Vendor/ApplePIR/STILL-CHANGES.md`). Upstream made a new key on every start. That would invalidate every issued token at each restart, and the standby would hold a different key.

## Deploying, once the maintainer has decided

1. **Dataset.** Download the latest `url-dataset` artifact from the URL dataset workflow (`gh run download <run> -n url-dataset -D in/`). Build it with the production hostnames:
   - set the repository variables `STILL_PIR_SERVER_URL=https://pir.<domain>` and `STILL_PIR_ISSUER_URL=https://issuer.<domain>`
   - rerun the workflow
   - then: `python3 Server/PIRHosting/publish-shards.py publish in/`

   The same run's manifest must ship in the app. That's the PR the workflow opens.
2. **Secrets**, on the operator's machine and never committed:
   - `Server/PIRHosting/make-issuer-key.sh ~/secrets/pir/issuer-key.pem`
   - `Server/PIRHosting/make-service-config.py ~/secrets/pir/service-config.json --issuer-host issuer.<domain> --dataset Server/PIRHosting/build/dataset`

   Back up the issuer key in the secret store the maintainer chooses (proposal, decision 3).
3. **Account:** the maintainer creates the Fly account and runs `fly auth login`. Set `app` in `fly.toml`.
4. **Plan:** `Server/PIRHosting/deploy.sh --app <name> --org <org> --domain <domain> --issuer-key … --service-config …` prints every step. Read it. It first checks that everything belongs to one deployment (`publish-shards.py check-deploy`):
   - the dataset is in date;
   - the dataset names `pir.<domain>` and `issuer.<domain>`;
   - the dataset's Bloom matches the app's `Native/URLData/url-prefilter.json`;
   - the service config's issuer URI, use case, file stem and shard count match;
   - the dataset has at least 7 days left.
5. **Check the build first:** `fly deploy . --app <name> --config Server/PIRHosting/fly.toml --dockerfile Server/PIRHosting/Dockerfile --ignorefile Server/PIRHosting/Dockerfile.dockerignore --build-only --remote-only`. It must build from the repository root and upload only the vendored service and the dataset.
6. **Deploy:** the same `deploy.sh` command with `--apply`. After deploying, it waits for the machine and checks that `https://<name>.fly.dev` serves the issuer directory, and that the served token key is the public half of the key you gave it, before it adds the standby. An issuer key the service can't read stops the service rather than replacing the key.
7. **DNS (the maintainer):** `pir.<domain>` and `issuer.<domain>` as CNAMEs to `<name>.fly.dev`, plus the validation records `fly certs show` lists.
8. **Conformance:** `python3 Server/PIRHosting/check-issuer.py https://issuer.<domain> --production` must pass before Apple's Identity & Trust onboarding.

`deploy.sh` uses flyctl's `apps create`, `secrets import --stage`, `deploy --ha=false`, `machine clone --standby-for` and `certs add`. Check them against the flyctl version installed on the day; the dry run shows each command.

### Secrets

| Fly secret | Mounted at | From |
|---|---|---|
| `PIR_ISSUER_KEY_PEM` | `/run/secrets/issuer-key.pem` | `make-issuer-key.sh` |
| `PIR_SERVICE_CONFIG_JSON` | `/run/secrets/service-config.json` | `make-service-config.py` |

Fly's `[[files]]` takes base64 secrets; `deploy.sh` encodes them and passes them through the shell's `printf`, so no value appears in a process list or in the output.

### Shape and limits

- **One active machine plus one stopped standby.** Fly starts the standby when the active machine's host fails. If the app crashes or fails its health check, Fly restarts that machine instead. Two active machines need a shared, atomic nonce store first: the vendored service keeps redeemed nonces in memory. A restart forgets them, so a token used just before a restart could be used once more. That's bounded and accepted for the trial.
- **Both hostnames point at one app.** `pir.` and `issuer.` are served by the same process, which is how PIRService is built.
- **No per-IP rate limit at the edge.** Requests arrive through Apple's relay, so per-IP limits mean little. Tokens are single use. Add an nginx front if abuse shows up.
- **Logging:** the vendored service logs no request paths or bodies (`STILL-CHANGES.md`). Fly keeps platform logs; set the retention the maintainer approves (proposal, decision 6).

### Rollback

| What | How |
|---|---|
| A bad release or dataset | `fly releases --app <name>`, then `fly deploy --app <name> --image registry.fly.io/<name>:deployment-<previous>`. Each image carries its own dataset. |
| The active machine fails | Fly starts the standby. Confirm with `fly machines list`. |
| A compromised issuer key | Make a new key, `fly secrets set` it, and redeploy. Every outstanding token stops working and devices fetch new ones. Record the old and new public-key SHA-256 that `make-issuer-key.sh` prints. |
| Abandon hosting | `fly scale count 0` or delete the app. The phone's website filter then can't answer Bloom positives, and the expired-list rule (#47) keeps blocking with the last list. |

## Lightsail alternative

If the maintainer picks AWS Lightsail Sydney (`ap-southeast-2`) instead:
- **Same image** (`docker build -f Server/PIRHosting/Dockerfile`), pushed with `aws lightsail push-container-image`.
- **A container service** with `scale = 2`, and the Lightsail load balancer terminating TLS for both hostnames. The load test needs about 2 CPUs and 1 GB per node, which is above the Micro power the proposal priced.
- **Secrets** go in as environment variables written to files by a two-line entrypoint, because Lightsail containers can't mount secret files. That's the one code difference.
- **No stopped standby:** both nodes run. So the shared nonce store is needed from the start, or the scale stays at 1.
- **Cost:** the proposal's $28/month was for Micro nodes. A node with about 2 CPUs costs more; check current Lightsail pricing before choosing.
- **DNS:** the same two names, pointed at the Lightsail endpoint.

## Load test

**Pass condition** (proposal): p95 under 1.5 s at 3× the expected 1k-user peak.

**The rate it uses:**
- 1,000 users at 10 lookups a day each (`docs/PIR-HOSTING.md`) average 0.116 queries a second.
- The proposal names no peak, so this assumes **peak = 10× average**: about 1.16 q/s, or about 3.5 q/s at 3× peak (`PIR_LOAD_RATE` default).
- That's an assumption, and a stricter one than the evening clustering it covers.

**How it runs:**
- `LoadTest` simulates 16 devices, each with its own uploaded evaluation key.
- Queries arrive open-loop at that rate, with exponential gaps and a fixed seed.
- Every answer is decrypted and checked.
- Latency runs from when a query was due to when its answer is decrypted: any wait for the device, encrypt, send, server work, receive, decrypt.

On the trial host, run the same harness against `https://pir.<domain>`.

### CPU baseline on the PC (not Fly)

**This is not a Fly measurement.** It's the local image on the development PC, with the container limited by `--cpus` to stand in for Fly's shared CPUs. Fly's shared CPUs are throttled differently, so rerun the harness against the trial host before relying on these numbers.

All runs: development PC (WSL), AMD Ryzen 7 2700, 17 November 2026, `loadtest.sh "0-0.asia"`. The dataset was 290,390 rows in 8 shards (Bloom `9f40b71b`). Load was 3.5 q/s target (3.6 achieved) for 120 s, from 16 devices, each with its own connection. Other agents' work kept the PC's load average around 4 to 8.

| Container | Answers | p50 | p95 | p99 | Result |
|---|---|---|---|---|---|
| 1 CPU | 432 of 432 | 582 ms | **1,641 ms** | 2,005 ms | **FAIL** |
| 2 CPUs | 432 of 432 | 422 ms | **546 ms** | 644 ms | **PASS** |

An earlier 1-CPU run passed at 1,231 ms p95. That was misleading: the client allowed only 8 connections at a time, which held back how many requests reached the server. The harness now gives each device its own connection, so p95 at 1 CPU is **1,641 ms** and fails.

**Memory.** The service starts at about 65 MiB.
- With 16 evaluation keys stored after the run: about 210 MiB.
- With 256 keys: about 351 MiB.

That's roughly **0.6 MiB per stored key** above the working set. 1,000 active devices would need about 800 MiB.
- The image drops keys unused for 7 days (`PIR_EVALUATION_KEY_TTL_SECONDS`). Such a device uploads its key again, as after a restart.
- So memory follows weekly active devices, not every device ever seen.

**Sizing.** `fly.toml` therefore asks for `shared-cpu-2x` with 1 GB, not the proposal's `shared-cpu-1x` 512 MB example. That stays within its US$8–30/month range, but it's the maintainer's decision. Past about 1,000 weekly devices, move to 2 GB.

**Caveat on shared CPUs.** `--cpus=2` on the PC is two whole cores. Fly's shared CPUs guarantee only a fraction of a core and burst above that on credit. From the 1-CPU run, a query costs very roughly 0.25 CPU-seconds, so even the ordinary 1.2 q/s peak uses more than that guaranteed fraction. On the trial host:
- run the harness long enough to use up the burst credit (`PIR_LOAD_SECONDS=1800` or more);
- if p95 fails once the credit is gone, move to `performance-1x`.

**What the harness doesn't cover:**
- One keyword, so every query hits one shard.
- No key uploads mixed into the query traffic.
- 432 samples give only a rough p99.

## Conformance

`check-issuer.py` follows no redirects. It checks:
- **Issuer directory:** status 200, the RFC 9578 directory (`issuer-request-uri`, and `token-keys` as type 2 RSASSA-PSS SPKI), and the same key on a second read.
- **`POST /issue` without a token:** 401.
- **OHTTP key configuration:** if any is served, `application/ohttp-keys` and RFC 9458 configs.

In Apple's design a third-party provider runs the OHTTP gateway, so this service serves no key configuration. The check reports that as information, not failure. In local mode, an http base URL is a warning; `--production` makes it a failure. The directory's media type is always a warning: RFC 9578 names `application/private-token-issuer-directory`, but Apple's PIRService example serves `application/json`, and that's what Apple's client is tested against.

**Local run** (development PC, 17 November 2026, from `loadtest.sh`): passed with 0 failures.
- OK: the directory answers 200 itself, with no redirect.
- OK: the token key is an RSASSA-PSS key (342 bytes), and it's the same on a second read.
- OK: `POST /issue` without a token gets 401.
- OK: the issuer key survives a container restart (`loadtest.sh` checks this).
- Warnings, expected locally: the media type is `application/json`, and the issuer-request-uri is `http://127.0.0.1:18090/issue`.
- Info: no OHTTP key configuration is served.
