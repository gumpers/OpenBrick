# Packet tunnel design

Status: design, 10 November 2026. This describes how Still's iOS
`NEPacketTunnelProvider` will use `Sources/StillTunnelCore`. Plan context:
`docs/ON-DEVICE-MEDIA-FILTER.md` sections 2.1, 2.4 and 7.

Each statement is labelled:

- **[Verified]** Checked by the Linux test suite in this repo
  (`swift test --filter StillTunnelCoreTests`, `swift:6.2`). That proves the
  logic, not iOS behaviour.
- **[Known]** Already shown by the live home checkpoint, as plan section 2.1
  records.
- **[Design]** Not yet run on an iPhone. Spikes S1 and S2 below, and M2,
  are where these get confirmed or changed.

No number in this document or in `TunnelMemoryBudget` has been measured on
an iPhone.

## 1. Install path (App Store build)

- **[Design]** The app installs the tunnel with `NETunnelProviderManager`,
  which shows iOS's "Add VPN Configurations" prompt. It sets
  `NETunnelProviderProtocol.providerBundleIdentifier` to the `.media-tunnel`
  extension and `serverAddress` to `127.0.0.1`
  (`TunnelNetworkSettingsPlan.tunnelRemoteAddress`). The app sets the
  on-demand rules (`NEOnDemandRuleConnect`) on the same manager.
- **[Design]** The CA reaches iOS as a plain certificate file
  (`StillCertificates.CertificateFile`, `Still.cer`). iOS's own screens
  install it, and the user turns on full trust. The App Store build delivers
  no configuration profile. `VPNProfile` is only for contributor and
  self-hosted builds.

## 2. How the pieces fit

```
startTunnel
  plan = TunnelNetworkSettingsPlan.syntheticAddress()   precondition: plan.violations == []
  setTunnelNetworkSettings(map(plan))
  router = TunnelPacketRouter(responder: TunnelDNSResponder(pool: SyntheticAddressPool()), traffic: plan.traffic)

packetFlow.readPackets loop, for each packet:
  router.route(packet, inUse: flowTable.hasFlow)
    .reply(p)              -> packetFlow.writePackets([p])
    .forwardDNS(q, _, pend)-> real resolver -> responder.forwardedAnswer(...) -> write pend.packet(..)
    .tcp(info, .intercept) -> lwIP; on accept: flowTable.open(FlowKey(info), host: pool.host(for: dst))
    .tcp(info, .dnsOverTCP)-> lwIP; same responder, 2-byte length framing
    .resetTCP(info)        -> TCPReset.reply(to: packet) -> write the reply, if any
    .drop                  -> nothing (QUIC to synthetic addresses ends here)

accepted flow:
  TLS server, leaf for flow.host from LeafCertificateCache (Still CA)
  upstream NWConnection to flow.host:443, TLS, as the provider's own traffic
  HTTP/1.1 or HTTP/2 -> MediaDecisionEngine (StillMedia)
  bytes queued either way -> flowTable.reserve/release (backpressure, never drop)

timer, and before admitting media:
  level = shedder.update(availableMemory: os_proc_available_memory())
  MediaBufferSlots.admit(kind, declaredLength, level, failMode)
  level.purgesCaches -> trim StillMedia caches; !level.acceptsNewFlows -> RST new SYNs
```

`NEPacketTunnelNetworkSettings` mapping from `TunnelNetworkSettingsPlan`:

| Plan field | NetworkExtension |
|---|---|
| `tunnelRemoteAddress` | `NEPacketTunnelNetworkSettings(tunnelRemoteAddress:)` |
| `ipv4.addresses`, `subnetMasks`, `includedRoutes` | `NEIPv4Settings(addresses:subnetMasks:)`, `includedRoutes` as `NEIPv4Route(destinationAddress:subnetMask:)` |
| `ipv6.addresses`, `networkPrefixLengths`, `includedRoutes` | `NEIPv6Settings(addresses:networkPrefixLengths:)`, `NEIPv6Route` |
| `dns.servers`, `matchDomains`, `matchDomainsNoSearch` | `NEDNSSettings(servers:)` and its two properties |
| `proxy` (S1 only) | `NEProxySettings` with `httpsEnabled`, `httpsServer`, `matchDomains` |
| `mtu` | `mtu` |

What the core guarantees:

- **[Verified]** Included routes are only `198.18.0.0/16` and the ULA `/64`.
  No plan has a default route, an empty `matchDomains` or a `""` entry
  (`NetworkPlanTests`).
- **[Verified]** `matchDomains`, the CA's name constraints and the resolver's
  zones are all `InterceptionZones.all`. Every media host pattern is
  synthesized and can get a leaf. Out-of-zone names are refused by both the
  resolver and the CA (`ConsistencyTests`).
- **[Verified]** Media hosts get a synthetic A/AAAA answer with a 60 s TTL.
  Other types (HTTPS, SVCB, ANY) get NODATA, so no real `ipv4hint` or `h3`
  ALPN leaks. In-zone non-media names (`abs.twimg.com`) are forwarded.
  Forwarded answers that fall inside the tunnel ranges are dropped.
  `api.x.com` and `api.twitter.com` are outside the zones and get REFUSED.
  With the default table, every name under `cdninstagram.com` and
  `fbcdn.net` is media. The narrower `instagramShardHosts` table forwards
  the rest.
- **[Verified]** An address is reassigned only after 30 min idle and after
  the next-fit cursor has gone round 65,532 addresses. The pool holds at
  most 2,048 hosts, an estimated 1 MiB worst case. A full pool answers
  SERVFAIL.
- **[Verified]** The DNS parser and responder survive 40,000 seeded random
  and mutated packets without trapping, and every reply built in that run
  parses back. The packet router survives another 20,000.
- **[Known]** The X app resolves media through the system resolver and
  accepts a name-constrained CA (live checkpoint, X only).

`TCPReset.reply(to:)` builds IPv4 and IPv6 resets for rejected TCP packets,
including sequence and acknowledgment handling. It rejects malformed TCP
headers and incoming resets; the Linux tests check the resulting packets. It
is not a TCP stack and no provider currently calls it.

## 3. What still needs Darwin

| Piece | Why it isn't in the core |
|---|---|
| `NEPacketTunnelProvider`, `NEPacketTunnelFlow` read/write loop | NetworkExtension |
| Applying the plan (`NEPacketTunnelNetworkSettings`, `NEDNSSettings`, `NEProxySettings`) | NetworkExtension |
| Userspace TCP: lwIP (BSD-3-Clause) behind a small Swift wrapper. Or, for S1, no TCP stack: a loopback HTTPS proxy listener (`NWListener`) | C library and Network.framework |
| TLS server for app-side connections, with leaves from `StillCertificates` (`LeafCertificateCache`) and the CA key in the Keychain or Secure Enclave (`SecKeyCreateSignature`) | Security, Network.framework (`sec_protocol_options`) |
| Upstream: `NWConnection` with TLS to the real host | Network.framework |
| Forwarding in-zone non-media lookups to the real resolver | See open question 1 |
| `os_proc_available_memory` readings for `TunnelLoadShedder` | Darwin |
| HTTP/2 framing and video frame decode (`AVAssetImageGenerator`) | Darwin, and out of scope here |

Open design questions, each to be settled on a device:

1. **[Design]** Forwarding without a loop. The provider's own lookups for
   `abs.twimg.com` may match the tunnel's `matchDomains` and come back to
   its own resolver. The S1b build has three candidates
   (`DNSForwardingCandidate`): `scopedDNSService` (`DNSServiceQueryRecord`
   scoped to the physical interface's index, with CNAME intermediates, and
   its answer rebuilt as a DNS message so `DNSForwardingValidator` still
   checks it), `gatewayUDP` (UDP to the physical path's gateway with
   `requiredInterface`), and `none` (SERVFAIL). `res_ninit` isn't reachable
   from Swift without a bridging header, so the system resolver's address
   isn't used directly. S1b also resolves `pbs.twimg.com` from the provider
   with `getaddrinfo` every minute and records whether the answer is
   synthetic (a loop).
2. **[Design]** IPv6. Synthesizing a ULA AAAA (the default) versus
   `IPv6AnswerPolicy.suppress`. Address selection might prefer the
   synthetic IPv4 anyway. Decide from S1b traces.
3. **[Design]** MTU 1500 is a starting value, to be measured against larger
   ones.
4. **[Design]** Whether an evicted or expired flow's RST makes the X app
   retry cleanly.

## 4. Spike S1 on a real iPhone: proxy-settings tunnel, X only

Setup, for every spike: a separate build with the `.media-tunnel` bundle ID,
on a different Wi-Fi network from the live checkpoint. Tailscale, DNS and
AdGuard settings stay as they are. Install with `NETunnelProviderManager`,
and trust `Still.cer` by hand.

S1a, the plan's spike (`TunnelNetworkSettingsPlan.proxySpike(listenerPort:)`):

1. The extension listens on `127.0.0.1:<port>` for HTTPS CONNECT, and
   `matchDomains` = `pbs.twimg.com`, `video.twimg.com`.
2. For each CONNECT, terminate TLS with a leaf for the host, open an
   upstream `NWConnection`, and run `MediaDecisionEngine` with a stub
   classifier that blocks one known test image.
3. Scroll X for 10 minutes.

Record: CONNECTs seen per host; TLS handshakes completed or failed (alert
codes); images shown; the test image replaced by the placeholder; added
time to first byte (the tunnel's own timestamps, p50 and p95); peak
`os_proc_available_memory` low point; any jetsam event in the device log.

Pass: X sends its media through the proxy, TLS completes with the Still
leaf, the test image is blocked, other images display, and there's no
jetsam. Fail: X ignores the proxy (no CONNECTs while media loads), so
option 2 (synthetic IP) is the only route.

S1b, proposed and cheap. It checks the shipping DNS path before lwIP exists:

1. Apply `TunnelNetworkSettingsPlan.syntheticAddress()` and run
   `TunnelPacketRouter` on the packet flow. TCP SYNs are logged and
   answered with RST (no TCP stack yet).
2. Log every DNS question, its decision and the answer. Forward in-zone
   names by each candidate in open question 1.

Record: queries for `pbs.twimg.com` and `video.twimg.com` reach the tunnel
resolver; SYNs arrive at `198.18.x.x:443` (and at the ULA, if AAAA is
synthesized); `abs.twimg.com` resolves to real addresses and its traffic
does not enter the tunnel; whether the forwarder loops; and whether any UDP
reaches synthetic port 443. Pass: all of the above as expected and no
forwarding loop.

## 5. Spike S2 on a real iPhone: Instagram pinning check

Build: S1b plus a TLS-terminating listener for intercepted flows (the S1a
code behind a minimal lwIP or proxy front), with `platforms` set to
`["instagram"]` and the default whole-zone table.

1. Clean install of Instagram, sign in, and scroll the feed, Reels and
   Stories for 10 minutes each.
2. Log per host: DNS query seen (yes/no), SYN or CONNECT seen, ClientHello
   SNI, handshake result (completed, or the alert or abrupt close), and
   whether media rendered.
3. Repeat with `instagramShardHosts` only (`scontent*`), so that non-shard
   Meta hosts go direct.

Pass: media hosts complete TLS with the Still leaf and render, as X does.
Fail and its meaning:

- No DNS queries for media hosts: Instagram bypasses the system resolver.
- Handshake alerts (`bad_certificate`, `unknown_ca`) or a close right after
  ServerHello on media hosts: certificate pinning.

Either failure means Instagram falls back to Screen Time limits (plan risk
3), and the X filter ships alone. Write a go/no-go note with the logs
summarised (hosts and outcomes only, no media).

## 6. The M1 spike build and the readiness signal

`StillMediaTunnel.appex` is embedded only in the development phone app
(`StillPhoneProtection`, compile flag `STILL_MEDIA_TUNNEL`), never in the App
Store build. The provider refuses every start except a spike named in the
start options (`MediaTunnelStartDecision`). On-demand starts carry no
options, and the spike screen saves the configuration with on-demand off.

On iPhone readiness (approved 17 November 2026) is `MediaTunnelReadiness`.
The app records `ready: true` for `onDeviceModel` only when, in one pass,
the manager is installed, enabled, on-demand and connected; a
`sendProviderMessage` self-check answers with the app's fresh nonce,
reports no spike, a usable CA key, a warm model, an end-to-end probe passed
in the last 30 minutes, normal memory and `dataPathComplete`; and the app's
own `SecTrustEvaluateWithError` of a `pbs.twimg.com` leaf passes against the
system's anchors. Any `NEVPNStatusDidChange` to a status other than
connected records `ready: false` at once. `dataPathComplete` is a
compile-time `false` until M2 is proven on the maintainer's phone, so today no
check can pass.

**[Verified]** on a Mac with Apple's trust engine: a leaf the CA signs for a
host outside its zones (bypassing the issuer's own check) fails
`SecTrustEvaluateWithError` because of the critical name constraints
(`CertificateTrustTests`). **[Verified]** `-[NEPacketTunnelProvider init]`
returns nil outside an extension process, so the provider's decisions are
tested through `MediaTunnelStartDecision` and `MediaTunnelSelfCheck`.
