# Still's local integration

Upstream: apple/pir-service-example, commit1363e51769ad07ffa11fe60e92bbacf216697627, Apache-2.0. Dependency revisions are pinned by Package.resolved.

Local changes: remove request/error logging middleware and per-query timing logging; do not register /report. Add real encrypted URL-dataset integration tests, using the database generated from exactly the same keywords as the Apple Bloom prefilter.

The upstream warns this is an example service, not production-ready infrastructure. This checkout runs on loopback only during tests. Deployment hardening, real authorization provisioning, stable issuer keys, TLS/OHTTP relay and Apple's production onboarding must precede any public service. No new account, deployment credential or TLS certificate is created. Test-only cryptographic query material is transient; no user browsing keywords are used.

Issuer key (17 November 2026, Server/PIRHosting): `PrivacyPassState` loads the Privacy Pass issuer key from the PEM file named by `PIR_ISSUER_PRIVATE_KEY_FILE`. With `PIR_REQUIRE_ISSUER_KEY=1` (set by the hosted deployment) it refuses to start without one. Without either variable it keeps upstream behaviour: a new key on every start, for local development only.

Evaluation key expiry (17 November 2026, Server/PIRHosting): `PIRServiceController` stores evaluation keys with an idle expiry of `PIR_EVALUATION_KEY_TTL_SECONDS` (unset: no expiry, as upstream). Each query that uses a stored key stores it again, restarting its time, so only unused keys go; Hummingbird's memory store removes expired ones as a service. A device whose key expired sees it missing in `/config` key status and uploads it again, the same path as after a restart (CommonErrors.md, "Evaluation key not found"). This bounds memory on the hosted machine.
