# Feed scroller for the evaluation capture (autoscroll.sh). Chromium comes from the pinned
# Playwright image; the Python package version matches its bundled browsers.
FROM mcr.microsoft.com/playwright:v1.65.0-noble

RUN apt-get update \
    && apt-get install -y --no-install-recommends python3-pip python3-venv xvfb x11vnc novnc websockify openssl tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && python3 -m venv /opt/venv \
    && /opt/venv/bin/pip install --no-cache-dir playwright==1.65.0

# Managed policy: no password manager, no history, no autofill, no sign-in or sync, no metrics.
# Playwright's Chromium is a Chrome for Testing build, which reads
# /etc/opt/chrome_for_testing/policies (checked in the binary and by the Docker e2e suite); the
# Chromium path is kept too. Root filesystem is read-only at run time.
COPY chromium-policy.json /etc/opt/chrome_for_testing/policies/managed/still.json
COPY chromium-policy.json /etc/chromium/policies/managed/still.json
COPY pacing.py guard.py browser_args.py scroller.py entrypoint.sh /app/
RUN chmod 0755 /app/entrypoint.sh
ENV PATH=/opt/venv/bin:$PATH PLAYWRIGHT_BROWSERS_PATH=/ms-playwright PYTHONUNBUFFERED=1 DISPLAY=:99 TZ=Australia/Sydney
WORKDIR /app
ENTRYPOINT ["/app/entrypoint.sh"]
