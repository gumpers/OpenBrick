# Local PIR hosting staging

This stack is local-only. It uses the vendored `PIRService`, a read-only processed dataset, an nginx TLS proxy and an identifier-free nginx Prometheus exporter. It never binds the live ports 8080–8082; the proxy is `127.0.0.1:18080` and metrics are `127.0.0.1:18081`.

`prepare-dataset.sh` creates a temporary throwaway dataset and service config. `test.sh` builds the image, creates a local self-signed certificate, starts only containers named `still-pir-staging-*`, checks the proxy and rate limit, then removes those containers. It does not create keys outside its temporary state directory and never touches the running Still containers.

The upstream example's issuer key is deliberately ephemeral and its nonce store is in memory. That is useful for this staging smoke test, but production needs a durable encrypted issuer key and a shared single-use redemption store before two replicas can be enabled.

Run the smoke test from the repository root:

```sh
Infra/pir-staging/test.sh
```

For a dataset similar in row count to the current corpus, first build the image with the smoke test, then run:

```sh
PIR_STAGING_ROWS=280727 Infra/pir-staging/prepare-dataset.sh
PIR_LOAD_COUNT=20 Infra/pir-staging/benchmark.sh /tmp/still-pir-staging-REPLACE
```

Use the state path printed by the preparation command. The benchmark generates a short-lived self-signed certificate there if needed and tears down its containers. Temporary directories are retained for inspection; they contain only generated data and throwaway secrets. The load client uses one serial connection and checks every decrypted result; its throughput is not a four-core saturation measurement.
