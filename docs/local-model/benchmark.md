# Local model: speed baseline

How fast Qwen3.5 4B runs on a MacBook Air, and how to tell whether a change made it faster. This covers speed only. Quality is in [eval.md](eval.md).

## Run it

```sh
sh scripts/bench-local.sh --quick --baseline docs/local-model/runs/20261223-speed-m4-air-qwen35-4b.json   # about 90 seconds
sh scripts/bench-local.sh --out /tmp/new --baseline docs/local-model/runs/20261223-speed-m4-air-qwen35-4b.json   # about 9 minutes
```

- Try server flags with `TYPEEE_LLAMA_EXTRA="--flag value"`. Try the 2B with `--model qwen3.5-2b`.
- It waits up to 10 minutes for the Mac to cool down before it starts. Straight after a full run, unchanged code measured 8 to 45% slower.
- Keep the lid open, and don't use Typeee's local model during a run. Fixes that overlap with another `llama-server` are flagged and left out. A run during which the Mac slept fails.
- Low Power Mode must be off. Compare runs on the same power source.
- It uses the runtime and model that setup installed, and downloads nothing.

Every fix goes through the app's prompt, request, stream parser, reply guards and server flags. Times start when the fix is sent, so they leave out reading and writing the text field.

## Baseline, 23 December 2026

MacBook Air (Mac16,12), Apple M4 with an 8-core GPU, 16 GB, macOS 27.0.1, on battery (77% to 71%), everyday apps open. Commit `5373e64`, llama.cpp b11146, Qwen3.5 4B Q4_K_M. Raw data: `runs/20261223-speed-m4-air-qwen35-4b.*`.

| Measure | First change | Total |
|---|---:|---:|
| **Short text, p50** | **254 ms** | **955 ms** |
| **Short text, p95** | 465 ms | **3,077 ms** |
| **Medium text (110–174 words), p50** | **803 ms** | **6,857 ms** |
| Short text after a prompt change, p50 | 2,424 ms | 3,292 ms |
| **First fix, server not running** | **3,247 ms** | 3,442 ms |
| First fix after the idle unload | 3,443 ms | 3,625 ms |
| Long text (736 words), one run | 3.4 s | 35.5 s |
| 3,900 Chinese characters, one run | 10.1 s | 111.8 s |

| Measure | Value |
|---|---:|
| Writing | 27.3 tokens/s |
| Reading the prompt, 400+ new tokens | 244 tokens/s |
| Server footprint, active / after the idle unload | 710 MB / 262 MB |
| Server resident, including the model file | 3.1 GB |
| Swap growth | none |

### When the Mac is hot

The Air has no fan. After about 1.5 minutes of constant work it starts to slow down. The same 25 short texts, straight after the long ones:

| | Cool | Hot, round 1 | Hot, round 2 |
|---|---:|---:|---:|
| Writing, tokens/s | 27.3 | 19.2 | 13.5 |
| All 25 texts | 29.7 s | 43.1 s | 59.3 s |

It was still slowing down when the run ended, so this isn't the floor. Fixes with pauses between them behave like the cool numbers.

## Against the release gates

The gates in [testing-plan.md](testing-plan.md) were written for an M5 Air. The M4 has about 20% less memory bandwidth.

| Gate | Result | |
|---|---:|---|
| Short p95 under 1.5 s | 3.1 s | Missed |
| Medium first change under 400 ms | 803 ms | Missed |
| Wake, first change under 2 s | 3.4 s | Missed |
| p95 up by 25% at most under sustained load | +64% | Missed |
| Cold start, first change under 5 s | 3.2 s | Met, but with the model file already in the file cache |
| Under 4.5 GB active, under 300 MB idle, no swap growth | 3.1 GB, 262 MB, none | Met |

This supports the 2B as the default on base chips. The 2B has not been measured on this Mac.

## Where the time goes

- **Short fixes: 74% writing, 25% reading.** Four texts take over 1.5 s, and they are the ones with the longest replies (40 to 74 tokens). They set the p95.
- **Reading a short text costs about 245 ms** for some 33 new tokens, even with the system prompt cached. That is about 7 ms per token, against 4 ms in bulk.
- **First fix and wake: about 0.8 s to launch the server, then about 2.8 s to read the 710-token prompt.** The prewarm on the first tap saves only the 0.3 s between the taps.
- **A prompt change costs about 2.2 s.** Learning mode and a typed `<text>` tag each change the system prompt (T-31, T-32).
- **The longest texts take about two minutes.** 3,900 Chinese characters took 111.8 s here, and 122.9 s on a warmer Mac in a trial run. The app gave up at 120 s then. Its limit now grows with the text, to 308 s for this one.

## What counts as faster

- **Noise.** Within the run, the two cool blocks differed by 0.7% (median per text). Three quick runs of unchanged code came within 4% of the baseline on short, medium, first-fix and wake times, and within 9% after a prompt change. Treat a cool change under 5% as noise, or under 10% after a prompt change. For a smaller gain, repeat both versions several times, alternating.
- **Hot results depend on the room and on what ran before.** Judge a change by its cool numbers first.
- **Replies must stay the same.** The benchmark lists every reply that differs from the baseline. If any does, rerun the quality eval. `kit:10` can differ by itself, because its tag is random on every run.

## Limits

- The idle unload is triggered after 3 s instead of the app's 5 minutes, so macOS has less time to drop the model file from memory. A real wake can be slower.
- The file cache wasn't purged (it needs `sudo purge`), so a first fix after a restart will be slower than 3.2 s.
- Long and Chinese texts run once, on a Mac that is already warming up.
