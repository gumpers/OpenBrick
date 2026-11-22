# Monitoring design for a local DNS filter

This document describes an optional operator stack. It does not record a deployment and does not authorize changes to DNS, Tailscale, AdGuard Home, or a running host.

The declarative files in `Infra/monitoring/` describe an exporter, Prometheus, and Grafana. They are examples for an operator to review and adapt. They use no checked-in credentials and do not contain a the maintainer host, Tailscale address, or secret location.

The stack can report aggregate counters from an existing DNS filter. It must bind to an operator-selected private interface, use pinned image versions, protect every admin endpoint, and keep raw query data on the operator's host. Do not expose Grafana anonymously without an explicit review of the threat model.

Still's on-device DNS probe only observes the resolver list and a configured canary. A resolver address or MagicDNS lookup does not prove that a DNS filter evaluated a request. The app reports the result as unverified until an operator supplies a filter-owned canary configuration.

Before an operator runs this stack, they must choose the host, interface, image versions, retention, credentials, and rollback plan. This repository does not run Docker, change DNS, modify Tailscale, modify AdGuard Home, or restart a live service.
