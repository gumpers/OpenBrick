FROM mitmproxy/mitmproxy:11.0.2

USER root
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl ca-certificates openssl \
    && rm -rf /var/lib/apt/lists/*

COPY addon.py admin.py backends.py blocked-placeholder.png media.py metrics.py policy.py probe.py signals.py verdicts.py canary.py redact.py refkey.py xcapture.py /app/
COPY entrypoint.sh /app/entrypoint.sh
RUN chmod +x /app/entrypoint.sh

# mitmproxy image defaults to mitmproxy user; entrypoint needs to read confdir.
# Unbuffered so connection/TLS events reach `docker logs` immediately.
ENV PYTHONUNBUFFERED=1
WORKDIR /app
ENTRYPOINT ["/app/entrypoint.sh"]
