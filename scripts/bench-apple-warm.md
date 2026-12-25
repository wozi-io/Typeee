# Keeping Apple's model warm: benchmark results

Run on 2026-12-13 on a Mac Studio with macOS 27.0, using `scripts/bench-apple-warm.sh`, the shipping
on-device prompt and four synthetic sentences. No trial overlapped another model user. Times are
from the start of the request until the fix is complete.

## How the model behaves

- **macOS unloads the model 5.4–5.8 s after the last fix or prewarm.** A prewarm reloads it in 0.4–0.5 s.
- **Latency has two states and nothing in between:**

| Idle before the fix | 1 s | 3 s | 6 s | 10 s | 20 s | 45 s | 90 s | 180 s | 300 s |
|---|---|---|---|---|---|---|---|---|---|
| Median, ms (n=2) | 720 | 728 | 1136 | 1147 | 1127 | 1166 | 1151 | 1161 | 1218 |

- **Keeping it loaded costs CPU and memory.** Each `prewarm()` on an already loaded model costs the
  model processes about 49 ms of CPU with a new session, or 33 ms when re-prewarming the same
  session. Idle costs about 2 ms per 0.75 s. A loaded model holds about 470 MB more memory
  (1,174 MB against 709 MB). The call returns in under 1 ms on the caller's thread.

## Strategies, starting from a cold model (5 rounds each)

Each round uses a different sentence, so compare within a column.

First tap 0.3 s before the request:

| Strategy | R1 | R2 | R3 | R4 | R5 | Median |
|---|---|---|---|---|---|---|
| cold, no prewarm | 1081 | 1212 | 1261 | 1201 | 1078 | 1201 |
| tap (shipping): prewarm a throwaway session | 852 | 920 | 978 | 921 | 822 | 920 |
| keep 2s: also prewarm every 2 s while typing | 825 | 875 | 995 | 955 | 824 | 875 |
| keep 4s | 810 | 931 | 966 | 905 | 826 | 905 |
| keep 8s | 802 | 941 | 965 | 924 | 822 | 924 |
| **tap+reuse: the fix uses the prewarmed session** | 744 | 840 | 888 | 807 | 691 | **807** |
| tap+reuse+prefix: also prewarm the opening tag | 748 | 830 | 879 | 830 | 729 | 829 |
| keep 2s+reuse | 709 | 846 | 921 | 807 | 730 | 807 |
| keep 4s+reuse | 726 | 829 | 902 | 830 | 722 | 829 |
| keep 8s+reuse | 715 | 833 | 893 | 806 | 729 | 806 |
| hold: one prewarm, hold the session ~25 s, no tap prewarm | 1043 | 1152 | 1172 | 1121 | 1019 | 1121 |

Faster double-tap, first tap 0.15 s before the request:

| Strategy | R1 | R2 | R3 | R4 | R5 | Median |
|---|---|---|---|---|---|---|
| cold | 1082 | 1236 | 1230 | 1157 | 1093 | 1157 |
| tap (shipping) | 905 | 1024 | 973 | 915 | 820 | 915 |
| keep 2s | 808 | 864 | 966 | 902 | 818 | 864 |
| tap+reuse | 763 | 929 | 925 | 835 | 808 | 835 |
| keep 2s+reuse | 712 | 823 | 894 | 811 | 699 | 811 |

## What the data says

1. **Reusing the prewarmed session (option 2) wins.** It beat shipping in all ten pairs, by 12–142 ms
   and 90 ms on average (about 10%). It comes within about 60 ms of a fully warm model and costs nothing extra: the
   app already makes one prewarm per double-tap. Most of the cold penalty left after the first-tap
   prewarm is the new session processing the instructions again.
2. **Keep-alive (option 1) adds little.** With a 0.3 s tap it changed nothing, with or without
   reuse. With a 0.15 s tap, keep 2s+reuse beat tap+reuse by 24–109 ms per round, 64 ms on average. The price is 33–49 ms of model CPU every 2 s while typing, about 470 MB held in memory,
   and a hook on every keystroke. It also stops helping if the user pauses more than about 5 s
   before the double-tap.
3. **Holding a session does not pin the model.** macOS unloads it on schedule regardless.
4. **Prefix prewarm adds nothing** over plain reuse.

Caveat for option 2: the prewarmed session's instructions must match the fix exactly. Known-word
hints and a changed delimiter tag change the instructions, so those fixes would still need a fresh
session unless the hints move into the prompt.

Raw CSVs from these runs: `/tmp/twb/run1.csv`, `run2.csv` and `run3.csv` (not kept in the repo).

## After shipping option 2

An A/B through `ProviderClient` (first-tap prewarm, 0.3 s gap, then the fix, from 15 s idle) compared the old
throwaway-session prewarm with the new handoff. The new path was faster in all 6 pairs, saving 13–151 ms and
81 ms on average (905 → 824 ms).
