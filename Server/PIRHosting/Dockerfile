# Hosted PIR service (docs/PIR-HOSTING.md): PIRService, which is also the Privacy Pass issuer,
# with one published dataset baked in. A new dataset is a new image, so rolling back a dataset is
# deploying the previous image. Build from the repository root after publish-shards.sh has written
# Server/PIRHosting/build/dataset:
#   docker build -f Server/PIRHosting/Dockerfile -t openbrick-pir:<dataset-revision> .
# The same pinned toolchain and Package.resolved as Infra/pir-staging.
FROM swift:6.2@sha256:e508ef1e4be68087f720de622b91cbf1e32799a7aa96134b35e6f1a1d656db7a AS build
WORKDIR /src
COPY Vendor/ApplePIR/ ./
RUN swift build --disable-sandbox --force-resolved-versions -c release --product PIRService --jobs 4 \
 && swift build --disable-sandbox --force-resolved-versions -c release --product PIRProcessDatabase --jobs 4

# `--target tools`: PIRProcessDatabase, for publish-shards.py. Never deployed.
FROM swift:6.2@sha256:e508ef1e4be68087f720de622b91cbf1e32799a7aa96134b35e6f1a1d656db7a AS tools
COPY --from=build /src/.build/release/PIRProcessDatabase /usr/local/bin/PIRProcessDatabase
ENTRYPOINT ["PIRProcessDatabase"]

FROM swift:6.2@sha256:e508ef1e4be68087f720de622b91cbf1e32799a7aa96134b35e6f1a1d656db7a AS service
RUN groupadd --system pir && useradd --system --gid pir --home-dir /nonexistent --no-create-home pir
COPY --from=build /src/.build/release/PIRService /usr/local/bin/PIRService
# Public data only: processed shards, their parameters and the dataset manifest. No secrets.
COPY Server/PIRHosting/build/dataset/ /srv/dataset/
# The service config (user tokens) and the issuer key arrive as secret files at run time:
# /run/secrets/service-config.json and /run/secrets/issuer-key.pem (fly.toml [[files]]).
# Evaluation keys unused for 7 days are dropped from memory; the device uploads its key again
# (Vendor/ApplePIR/STILL-CHANGES.md, "Evaluation key expiry").
ENV PIR_REQUIRE_ISSUER_KEY=1 \
    PIR_ISSUER_PRIVATE_KEY_FILE=/run/secrets/issuer-key.pem \
    PIR_EVALUATION_KEY_TTL_SECONDS=604800
USER pir
WORKDIR /tmp
EXPOSE 8080
ENTRYPOINT ["PIRService"]
CMD ["--hostname", "0.0.0.0", "--port", "8080", "/run/secrets/service-config.json"]
