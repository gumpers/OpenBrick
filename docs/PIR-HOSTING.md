# PIR hosting staging design

This is the staging design for task S2. It is a local Docker exercise; it does not deploy a service, create a cloud account, spend money, publish DNS, or enroll with Apple. The vendored Apple PIR README still warns that this example is not production infrastructure.

## Architecture

```mermaid
flowchart LR
  A[Apple URL filter + OHTTP relay] -->|HTTPS, Privacy Pass| E[TLS edge]
  E -->|per-IP token bucket| P1[PIR replica 1]
  E -->|health checked| P2[PIR replica 2]
  P1 --> D[(read-only PIR shards)]
  P2 --> D
  I[Issuer] -->|blind token responses| A
```

`Infra/pir-staging/compose.yaml` runs one replica locally as `still-pir-staging-service`, nginx as `still-pir-staging-proxy`, and an nginx Prometheus exporter as `still-pir-staging-metrics`. Only `127.0.0.1:18080` (TLS proxy), `127.0.0.1:18081` (metrics), and `127.0.0.1:18082` (direct benchmark port) are used. No live `still-pir*`, media, recall, or student container is changed. The image is built in two stages from the pinned Swift 6.2 image digest, runs as UID `pir`, drops Linux capabilities, uses a read-only root filesystem and a small `/tmp` tmpfs, and includes a liveness health check.

The processed `url-*.bin` and `.params.txtpb` files are mounted read-only. The generated input rows are deterministic for a selected row count; `prepare-dataset.sh` creates a temporary local state directory and a throwaway user token. The service config has no report directory. The exporter emits only aggregate nginx connection/status metrics; access logs are disabled and no IP, token, URL, or user identifier is exported.

The current vendored service keeps Privacy Pass issuer keys, redeemed nonces, and evaluation keys in process memory. Therefore the local stack is one replica. A production two-replica rollout needs an encrypted durable issuer key (backup and rotation), a shared atomic nonce store for single-use redemption, and replicated evaluation-key state, or a routing scheme that guarantees all state for a token reaches one replica. This is a design requirement, not a staging result.

## Privacy Pass and limits

The vendored `PrivacyPassController` exposes the issuer directory, token-key endpoint, and `/issue`; `AuthenticateUserMiddleware` verifies the blinded token and its nonce store rejects a second redemption. The intended production flow is:

1. The app requests a small daily token allowance. App Attest attestation should be checked by the issuer when available; an attested-device fallback policy needs to be agreed with the maintainer.
2. The issuer returns blind RSA Privacy Pass tokens. The issuer must not retain a device-to-token mapping.
3. The URL-filter request carries one token. The verifier accepts each token once; the shared nonce store makes that invariant hold across replicas.
4. nginx applies a token bucket per edge IP as a backstop. The local proxy allows 2 `/queries` requests/second with a burst of 4 and returns HTTP 429; `/issue` has a separate burst allowance. The test intentionally sends a short burst and asserts that at least one request trips the limit.
5. In an Apple deployment, Apple's OHTTP relay is in front of the edge. The relay hides the device IP from the PIR service; the edge IP bucket then limits relay-origin abuse without linking a request to a user. Relay onboarding and production configuration are not performed here.

The staging test checks the proxy limit, the service's unauthenticated `/config` health path, and a successful decrypted query over the direct loopback service port. It does not claim App Attest, OHTTP, durable key backup, or multi-replica replay safety.

## Measured capacity

The benchmark is `Infra/pir-staging/benchmark.sh`. It uses `PIRServiceTesting.PIRClient` against the direct staging service port, a generated 280,728-row eight-shard keyword database, release binaries, a four-CPU container cap, and short runs. It warms one query, then records successful encrypted queries and p50/p95 wall latency. The host is intentionally busy with the live training job, so this is a staging measurement and not a production SLO.

**Measured on AMD Ryzen 7 2700 Eight-Core Processor, 11 November 2026.**

| Result | Value |
|---|---:|
| Dataset | 280,728 generated URL rows, eight shards |
| CPU limit | 4 container CPUs |
| Queries | 20, after one warm-up query |
| Successful queries | 20; all decrypted to the expected value |
| p50 latency | 410.42 ms |
| p95 latency | 455.76 ms |
| Queries/s (serial client throughput) | 2.401 |
| Queries/s/core (throughput ÷ four allowed CPUs) | 0.600 |

This is one short serial-client run, with no retries and no failed queries. The throughput includes client encryption, decryption and token refills; it does not saturate four cores and is not a maximum-capacity measurement. The training job was active at approximately six CPU cores and the host load average was about 9–10. Replica counts and user capacity below remain estimates until a concurrent load test on the release dataset and target hosts demonstrates headroom.

## Capacity and cost model

Assumptions (estimates): one successful PIR query per user per day at 100 users, ten at 1,000 users, and fifty at 10,000 users. That is respectively 0.0012, 0.116, and 5.79 average queries/second; bursts are higher. The service should retain at least 2 replicas for availability, and a deployment should keep 50% headroom below the measured per-core rate. Dataset storage, issuer state, monitoring, egress, taxes, and support time are excluded unless stated.

Prices were checked 11 November 2026 and must be confirmed before spend:

- Hetzner Cloud pricing page: <https://www.hetzner.com/cloud/> (the cost-optimized cloud plan shown at €5.99/month, excluding VAT). The table uses two cost-optimized instances and an **estimate** of €5.39/month for a small load balancer.
- Fly.io pricing: <https://fly.io/docs/about/pricing/> (shared-cpu-1x 512 MB at $3.69/month; single-hostname certificate $0.10/month). The table uses two machines and one certificate; Fly's edge routing is assumed, so no separate LB is added.
- AWS Lightsail pricing: <https://aws.amazon.com/lightsail/pricing/> ($5/month small instance example; $18/month load balancer). The table uses two instances and one load balancer.

| Users | Assumed average query rate | Hetzner/month (estimate) | Fly.io/month (estimate) | Lightsail/month (estimate) |
|---:|---:|---:|---:|---:|
| 100 | 0.0012 qps | €17.37 | $7.48 | $28 |
| 1,000 | 0.116 qps | €17.37 | $7.48 | $28 |
| 10,000 | 5.79 qps | **not covered by this setup** (see note) | (see note) | (see note) |

**10,000-user note (PM correction, 11 November 2026).** At the measured 0.600 queries/s per CPU, 5.79 qps needs about 10 vCPU, or about 19 vCPU with the 50% headroom above. That's far more than the two small instances priced in the rows above. At this rate expect roughly 5 replicas of 4 vCPU plus a load balancer, about €60–110/month on Hetzner-class pricing (**estimate**, not priced per provider). The measurement is a lower bound: one serial client, on a PC also running the training job. The 50 queries per user per day assumption is also high, since queries only happen on Bloom-filter positives. Re-measure with concurrent load and the release dataset before budgeting 10k.

For the 100 and 1,000 rows: `*` remains true only if the measured capacity with 50% headroom covers the assumed peak and the provider's CPU/RAM limits are sufficient. If it does not, add replicas or a larger class; that incremental amount is an estimate until a provider-specific load test. Privacy Pass issuer CPU is included beside each replica. Cloud egress and storage are deliberately not presented as zero; they need the final request and response sizes from the release dataset.

## Availability, backup, and operator work

- Run at least two replicas behind a health-checked TLS edge. Drain a replica before dataset reload; retain the previous shard version until clients have moved to the new config.
- Back up the issuer private key in an encrypted operator-controlled secret store, test restore, record key IDs and rotation dates, and never put it in Git, an image layer, a compose file, or a progress ledger. Back up only the key and operational metadata; PIR shards are reproducible from the signed source list.
- Design requirement: retain only reviewed, identifier-free aggregate logs and metrics for at most seven days. The vendored example logs request paths and some errors; replace or audit that logging before hosting it, and never retain IP addresses, bearer/user tokens, OHTTP request bodies, URLs, or device identifiers.
- The maintainer must choose and pay for the provider, create the account and secret store, approve the two-replica budget, own DNS and certificate issuance, and decide the retention/incident policy.
- The maintainer must complete Apple's URL-filter Identity & Trust / OHTTP relay onboarding, provide the production service and issuer URLs, add the Apple DNS TXT ownership record, and validate the signed release configuration on an approved device. No Apple operation was performed by this task.
