# Round 2, PR 2b part 1: protection check › recently (W5, IA-2 step 2b)

From the "W5 iPhone 17 Pro" simulator (iOS 26.5), fixture launches (`--fixture-ui --screen Check`), scrolled to the bottom. The fixture's events are: protection turned on (yesterday), a DNS probe line (5 hours ago) and the shield put back (40 minutes ago).

| Frame | Shows |
|---|---|
| `L-check-recently` | **Release**, light. Two lines in plain words, with the time today and the day and month before that. The DNS line is left out. |
| `D-check-recently` | Release, dark. |
| `A-check-recently` | Release, AX5. Each row stacks its time under its words. |
| `Debug-check-recently` | **Debug**, light. The DNS probe line shows word for word, with its resolver address. |

Word count: the group adds a heading plus 4 to 5 words for each line, up to 5 lines (Release). It's hidden while there are no events.
