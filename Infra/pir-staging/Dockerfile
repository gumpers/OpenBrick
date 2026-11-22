# The pinned Swift toolchain and Package.resolved lock the compiler and dependencies.
FROM swift:6.2@sha256:e508ef1e4be68087f720de622b91cbf1e32799a7aa96134b35e6f1a1d656db7a AS build
WORKDIR /src
COPY Vendor/ApplePIR/ ./
RUN swift build --disable-sandbox --force-resolved-versions -c release --product PIRService --jobs 4 \
 && swift build --disable-sandbox --force-resolved-versions -c release --product PIRProcessDatabase --jobs 4

FROM swift:6.2@sha256:e508ef1e4be68087f720de622b91cbf1e32799a7aa96134b35e6f1a1d656db7a
RUN groupadd --system pir && useradd --system --gid pir --home-dir /nonexistent --no-create-home pir
COPY --from=build /src/.build/release/PIRService /usr/local/bin/PIRService
COPY --from=build /src/.build/release/PIRProcessDatabase /usr/local/bin/PIRProcessDatabase
USER pir
WORKDIR /tmp
HEALTHCHECK --interval=15s --timeout=3s --start-period=30s --retries=3 CMD sh -c 'test -r /etc/pir/service-config.json && kill -0 1'
ENTRYPOINT ["PIRService"]
CMD ["--hostname", "0.0.0.0", "--port", "8080", "/etc/pir/service-config.json"]
