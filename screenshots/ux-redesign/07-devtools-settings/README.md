# PR 7: developer tools Debug-only; settings, about, privacy, look-back

Actual iOS simulator UI (iPhone 17 Pro, iOS 26.5). The first three "after" frames come from a **Release** build (no STILL_DEVELOPER_TOOLS); the last from a **Debug** build.
- `before-settings-advanced-spikes.png`: before. Settings opened on "On-iPhone filter unavailable" and a processor picker. Advanced listed Diagnostics, Traffic lab, App coverage and the tunnel spikes in every build.
- `after-release-settings-media-page-and-debug-settings.png`: Release. The new settings list (two frames), and the media filter's page, now "X and Instagram media" with no processor, advanced or launch offer. Then Debug settings with "developer (Debug builds only)" › "advanced and spikes".
- `after-release-about-privacy-lookback.png`: Release about, privacy and look-back.
- `after-review-release-privacy-check-lookback.png`: after the review fixes, a Release build on a real launch. Privacy says what stays on this phone and names what this build fetches (the website list from GitHub, a DNS check). The check has no website filter or website list items, since their set-up is Debug-only. (Its values come from an unsigned simulator: no Keychain and no Screen Time.) Look-back reads "the last 7 days." and explains "not counted yet".
