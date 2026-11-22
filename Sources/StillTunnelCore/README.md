# StillTunnelCore

The logic of Still's future `NEPacketTunnelProvider` that doesn't need
Apple frameworks. It needs only Foundation and StillMedia, and it builds and
tests on Linux. How the iOS layer wires it up, and what still needs Darwin,
is in `docs/TUNNEL-DESIGN.md`.

```sh
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD":/w -w /w \
  swift:6.2 swift test --filter StillTunnelCoreTests
```

| File | What it holds |
|---|---|
| `DNSWire.swift` | Bounded RFC 1035 parser (`DNSMessage`, `DNSQuery`) with EDNS0 OPT, compression on read, loop and length limits |
| `DNSResponse.swift` | A/AAAA answers, NODATA, NXDOMAIN, SERVFAIL, REFUSED, FORMERR/NOTIMP |
| `SyntheticAddressPool.swift` | Host ↔ address map over `198.18.0.0/16` and a ULA `/64`, LRU, reclaims only after 30 min idle (answers live 60 s), capped at 2,048 hosts |
| `ResolverPolicy.swift` | `ResolverPolicy` (synthesize / forward upstream / refuse, from StillMedia's tables) and `TunnelDNSResponder` (query bytes → action) |
| `NetworkSettingsPlan.swift` | `TunnelNetworkSettingsPlan` for `NEPacketTunnelNetworkSettings` (routes, DNS, MTU, or the S1 proxy variant) and `TrafficPolicy` for UDP and TCP |
| `PacketRouter.swift` | Minimal IPv4/IPv6 + UDP/TCP header parsing, UDP reply builder, `TunnelPacketRouter` |
| `TCPReset.swift` | IPv4/IPv6 TCP reset replies for rejected packets; no TCP stack |
| `FlowTable.swift` | Up to 64 TCP flows, per-flow and total buffer caps, eviction rules |
| `TunnelMemoryBudget.swift` | Plan 2.4 as constants, the load-shedding levels and media admission |

Every number in `TunnelMemoryBudget` is a design value. None has been
measured on an iPhone.

The host list lives only in StillMedia (`PlatformTable`,
`InterceptionZones`). `ConsistencyTests` fails if the resolver, the network
settings plan and the CA's name constraints in `StillCertificates` ever
disagree.
