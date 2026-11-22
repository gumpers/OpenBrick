# Prompt staleness: noticing within a minute that Tailscale dropped while X is open

Status: research and design only. Nothing here is built. `MediaAppGate` stays fail-closed, and
none of these options is a reason to unlock X. They only bear on how quickly an *open* window
could close again if one ever existed.

## The problem

Suppose X were ever opened on probe evidence. The phone then needs to learn, within about a minute,
that X media has stopped going through the checkpoint. The usual cause is Tailscale
disconnecting: the toggle in Settings or the Tailscale app, iOS tearing the tunnel down, or a
network change. Once that happens, split DNS no longer applies, X loads media straight from the
CDN, and the checkpoint sees nothing.

Today the gate's answer is time-based. A passing check opens the media apps for
`MediaAppGate.freshFor` (30 minutes), and the monitor re-evaluates every 10 minutes of X use
(`recheckEveryMinutes`). A drop can therefore go unnoticed for up to 30 minutes.

## Constraints on iOS (what makes this hard)

| Fact | Confidence | Consequence |
|---|---|---|
| OpenBrick isn't running while X is in the foreground. iOS gives it no background execution for this. | Platform rule | Nothing in the main app can watch the network while X is open. |
| `NEVPNManager` and `NETunnelProviderManager` only see VPN configurations that belong to the calling app. Apple DTS says so on the developer forums. | High | OpenBrick can't observe Tailscale's VPN status. |
| `NWPathMonitor` and utun interface heuristics can't name the VPN. Several utun interfaces exist even with no VPN (Apple DTS). | High | "A tunnel exists" is not "Tailscale is up". It's also useless while OpenBrick isn't running. |
| DeviceActivity monitor extensions run briefly on schedule and threshold events. The lifecycle ends when the callback returns, and developers report network requests from them rarely completing. Apple documents neither allowing nor forbidding it. | Medium (forum reports, not docs) | A probe from the monitor extension may not finish. Needs a device test. |
| Threshold events have 1-minute granularity in cumulative usage, and their delivery is known to run late or early. | Medium | "Every minute of X use" is the best case, not a guarantee. |
| Silent pushes (`content-available`) are throttled and not guaranteed. Alert pushes are reliable but visible. | High (Apple docs) | A server push can tell the user, not reliably wake code. |
| A Notification Service Extension runs for each mutable-content alert push (about 30 s). No evidence was found that it can write `ManagedSettingsStore`, although stores are shared between an app and its extensions from iOS 16. | Unknown | Re-shielding from a push needs a device test before it is relied on. |
| Tailscale's VPN On Demand ("Always" on Wi-Fi and cellular) makes iOS reconnect Tailscale automatically. A user can still turn it off. | High (Tailscale docs) | Prevents most accidental drops. Does nothing against a deliberate one. |
| Tailscale peer status (`tailscale status --json` `Online`, API `lastSeen` and `connectedToControl`) is visible on the PC. Third-party reports say iOS can report `connectedToControl` while the phone is off or Tailscale is in the background. The offline-detection delay isn't documented. | Low to medium | The PC can guess that the phone left the tailnet, with false positives and unknown delay. |

## Options

### A. Short freshness plus per-minute re-probe from the monitor extension (on-device)
Register `DeviceActivityEvent` thresholds at every minute of media-app use, instead of every 10.
On each event the monitor extension runs the probe (8 s timeout). Anything but a fresh pass
re-shields. Pair it with a short `freshFor` (2 to 3 minutes), so that if the extension's request
never completes the window still closes on its own.

- Feasible: yes, if the monitor extension can finish a short HTTPS request. That's unproven
  (see the table). The short `freshFor` is the safety net either way: it bounds staleness by
  construction, whatever the extension manages.
- Cost: more threshold events (iOS limits on events per schedule are undocumented and need
  measuring), and battery and data use for one small request per minute of X use.
- Failure mode: extension killed before the probe finishes. The window then closes when
  `freshFor` runs out, so the result is still fail-closed.

### B. Short freshness alone
Cut `freshFor` to about 2 minutes, with no re-probe. Any window closes within 2 minutes of the
last passing check, whatever happens to Tailscale. Reopening needs the user to come back to
OpenBrick and re-check.

- Feasible: yes, today, with no new mechanism. Only a constant changes.
- Cost: friction. X shields every couple of minutes. In practice that is close to "X stays
  shielded", which is the current behaviour.

### C. PC watches the phone's tailnet presence and pushes a visible alert
The checkpoint already knows when the device's traffic stops. Tailscale's peer status on the PC
could add "phone left the tailnet". On that, the PC sends an APNs alert ("X isn't being filtered:
Tailscale is off"). If the Notification Service Extension can write the shield, it also
re-shields.

- Feasible: the alert part, yes. It needs APNs credentials on the PC and a push provider, which
  is new infrastructure and outside the standing deploy approval. The re-shield is unproven.
- Weaknesses: peer status is reported unreliable for iOS, and its delay is undocumented. A
  disconnect caused by no network at all also blocks the push, though then X can't load either.
  Silence from the device is ambiguous (see `x-proof-signals.md`): X closed and X bypassing look
  the same.

### D. Make the drop rarer: Tailscale VPN On Demand "Always"
Configure Tailscale's VPN On Demand to connect on every Wi-Fi network and on cellular. Not
detection, but it removes the accidental cases (network change, iOS teardown).

- Feasible: yes, a setting in the Tailscale app. It can be switched off by whoever holds the
  phone, so it doesn't count as enforcement.

### Not feasible
- Observing Tailscale's VPN state from OpenBrick (`NEVPNManager` is per-app).
- Running anything in OpenBrick's main app while X is foreground.
- Re-shielding from a silent push (not guaranteed to be delivered or to run).
- Becoming the VPN ourselves. That is the packet-tunnel mode, a different design with its own
  trade-offs. It is the only way to own the connection state, and it would replace Tailscale for
  this purpose.

## Recommendation

B now, if a window is ever opened. It is the only option that is sound without a device
experiment. Then measure A on a real phone: event delivery cadence while X is foreground, the
fraction of monitor-extension probes that complete, and the event count limits. Adopt A only if
it completes reliably, and keep B's short `freshFor` underneath it as the bound. D is cheap and
worth doing regardless. C needs new infrastructure and approval, and its key step (re-shield from
the NSE) is unproven, so it isn't recommended until that is tested.

Update (17 November): B is built. `MediaAppGate.freshFor` is now 2 minutes, with usage-threshold
re-checks every minute of media-app use for the first hour of daily use, then every 5 minutes,
and the gate is still fail-closed. Every readiness write is still `ready: false`, so nothing opens.
A is measured in the M1 phone session as spike S6. C is
not built.

## Sources

- Apple Developer Forums, [NEVPNManager only sees your own configurations](https://developer.apple.com/forums/thread/786814) and [NWPathMonitor and VPN detection](https://developer.apple.com/forums/thread/671678)
- Apple Developer Forums, [network requests from a DeviceActivity monitor extension](https://developer.apple.com/forums/thread/724649)
- Apple Developer Forums, [ManagedSettingsStore in extensions](https://developer.apple.com/forums/thread/707144)
- Tailscale, [VPN On Demand for iOS and macOS](https://tailscale.com/kb/1291/ios-vpn-on-demand)
- Tailscale forum, [checking whether a device is connected](https://forum.tailscale.com/t/api-to-check-if-a-device-is-currently-connected-bool/987)
