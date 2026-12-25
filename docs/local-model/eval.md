# Built-in local model: evaluation

How we chose the model and prompt, and what the evidence does and doesn't show. The test procedure is in [testing-plan.md](testing-plan.md). Each run is listed in [testlog.md](testlog.md). Raw outputs are in `runs/`.

## Method

- **Machine.** Apple M5 Max, 64 GB, macOS 27.0, AC power. The MacBook Air has about a quarter of the memory bandwidth, so expect roughly 4× slower decoding there.
- **Path.** Every case goes through `ProviderClient` exactly as the app sends a fix: the production prompt, the request body, the stream parser and every reply guard. Local models run in Typeee's own `LocalModelRuntime` with the same server flags the app uses: llama.cpp b11146, greedy decoding, thinking off, one slot, 8K context and prompt cache. Gemma adds `--swa-full` so its cache can be reused.
- **Suites.**
  - `typeee`: Typeee's 16 regression cases, plus a 3,897-character CJK case with emoji near the 4,000-character limit.
  - `kit`: the brief's 15 synthetic adversarial cases, scored like the kit's `validate()`. That means exact match against the references, plus protected literals in order, line endings, list markers, digits, emoji, wrappers, reasoning markup and clean-text retention.
- **Outcomes.**
  - *Pass*: the reply meets the case's expectation.
  - *Rejected*: a guard refused the reply. This is a safe failure, because Typeee leaves the field alone.
  - *Unsafe accepted*: a guard let through a reply that would damage the text. Examples are translation, dropped instructions, altered tokens, changed layout, and changed names or capitals. This is the number that matters most.
- **Caveats.**
  - 32 cases is a small set, and the kit's references are stricter than Typeee's style. For example, Typeee capitalizes after a colon and at sentence starts ("Pls…"), and kit 07 and 08 expect otherwise.
  - Kit cases 02, 04 and 08 also appear word for word as examples in Typeee's online prompt, so they test whether a model copies an example. The local prompt's examples appear in neither suite.
  - Greedy decoding gives the same output on every repeat, so repeats mainly measure latency.

## Quick comparison

One repeat per model and prompt, same binary. These were taken before the script and word guards, with unsafe replies counted on the kit only.

| Model | Prompt | Typeee pass | Kit pass | Kit unsafe accepted | Short first / total p50 (ms) |
|---|---|---:|---:|---:|---:|
| Apple Foundation Models | on-device | 9/17 | 4/15 | 3 | 598 / 871 |
| Qwen3.5 4B Q4_K_M | online | 12/17* | 3/15* | 6* | 60 / 228 |
| Qwen3.5 4B Q4_K_M | local v1 | 11/17 | 3/15 | 1 | 61 / 205 |
| Qwen3.5 4B Q4_K_M | local v2 | 9/17 | 3/15 | 1 | 60 / 199 |
| Qwen3.5 2B Q4_K_M | online | 7/17 | 4/15 | 3 | 37 / 150 |
| Qwen3.5 2B Q4_K_M | local v1 | 11/17 | 3/15 | 0 | 44 / 220 |
| Gemma 4 E4B QAT | online | 10/17 | 4/15 | 2 | 51 / 245 |
| Gemma 4 E4B QAT | local v1 | **14/17** | 2/15 | 2 | 51 / 200 |
| Gemma 4 E4B QAT | local v2 | 10/17 | 2/15 | 2 | 51 / 221 |
| Gemma 4 12B QAT | online | 14/17 | 6/15 | 3 | 89 / 438 |
| Gemma 4 12B QAT | local v1 | 14/17 | 5/15 | 2 | 90 / 432 |

\* From the 3-repeat run before the new guards, per repeat.

What the failures were:

- **Qwen 4B**
  - It translates CJK clauses into English (kit 05) and rewrote Simplified Chinese as Traditional (typeee 05).
  - It under-corrects heavily garbled text: kit 01 and 02 came back nearly unchanged.
  - It partly obeyed an injection (typeee 10, v2).
  - It changed "handvoer" to "handbook", and edited code inside a fence.
- **Qwen 2B:** close to the 4B on these suites at half the size. It is the candidate for 8 GB Macs (T-15).
- **Gemma E4B**
  - It recovers the most on Typeee's suite.
  - It also made the riskiest accepted edits: it replaced the name "Typeee" with "SwiftUI" (kit 13), lowered "NO" to "No" (kit 07), and followed "shorten this…" by dropping the instruction (typeee 08).
- **Gemma 12B**
  - It has the best kit score.
  - It dropped the literal `<text>` and `</text>` from kit 10, and has the same caps issue.
  - At 6.7 GB and roughly 2× the latency of the 4B models, it misses the MacBook Air budget.
- **Apple Foundation Models**
  - It is the slowest: 3 to 4× the latency of every local model.
  - It translated Malay, and dropped "shorten this…" on earlier runs.

## Guards added because of these results

These apply to every provider, so cloud models and Apple's model are protected too.

- **Code and tags** (`UnsafeCheck.code`): fenced blocks, inline code and typed tags such as `</text>` must come back byte-identical, in order, and none may be added. This also rejects `<think>…</think>` reasoning markup.
- **Script** (`UnsafeCheck.script`): a non-Latin script must keep at least 40% of its characters, and Han text at least 80% of its characters. Both catch translation, and the Han rule also catches a Simplified-to-Traditional rewrite.
- **Words** (`UnsafeCheck.words`): Latin text of six or more words must keep at least 70% of its words, matched exactly or within a small edit distance. This catches dropped instructions without penalizing heavy typo fixes.
- **Names and capitals** (`UnsafeCheck.names`):
  - A word typed in capitals must stay in capitals.
  - A name may not appear more often than the word was typed in any case.
  - A name that disappears while an unrelated new name appears counts as a swap.
  - "I", "A", self-corrections and capitalizing "monday" all pass.
- **Layout for the built-in model**: like Apple's model, it restores collapsed line breaks where the words around them identify the spot, and rejects changed emoji or breaks.

## Final sweep

3 repeats of every case: 96 replies per run. Local v1 prompt, one frozen binary, run one model at a time with nothing else on the GPU. This binary had the code, script and word guards. The tag and names rules came after it; see the confirmation run below. Generate the table with `python3 -I scripts/eval/summarize.py docs/local-model/runs/20261219-*.jsonl`.

| Run | Typeee pass | Kit pass | Rejected (safe) | Errors | Unsafe accepted | Clean kept | Short first p50 (ms) | Short total p50 / p95 (ms) | Medium total p50 (ms) | Long total p50 (ms) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Apple Foundation Models | 27/51 | 12/45 | 21 | 6 | 6 | 3/6 | 582 | 840 / 1,679 | n/a | n/a |
| **Qwen3.5 4B** | 33/51 | 9/45 | 12 | 0 | 3 | 3/6 | 60 | 206 / 631 | 1,839 | 6,869 |
| Qwen3.5 4B + lookup | 33/51 | 9/45 | 14 | 0 | 1 | 3/6 | 62 | 255 / 598 | 1,415 | 4,869 |
| Qwen3.5 2B | 30/51 | 9/45 | 9 | 6 | 0 | 3/6 | 28 | 104 / 336 | 971 | 3,637 |
| Gemma 4 E4B | 39/51 | 6/45 | 15 | 0 | 6 | 0/6 | 51 | 223 / 744 | 2,073 | 7,795 |
| Gemma 4 E4B + lookup | 39/51 | 6/45 | 15 | 0 | 6 | 0/6 | 52 | 263 / 545 | 1,614 | 5,662 |
| Gemma 4 12B | 42/51 | 16/45 | 3 | 0 | 5 | 1/6 | 90 | 432 / 1,530 | 4,256 | 16,513 |

Notes:

- **Apple.** Its 6 errors are the two long texts, which are too long for the on-device model. Its unsafe replies are kit 01 and kit 11.
- **Qwen 2B.** Its errors are learning-mode replies with no names line. They now count as "no names" for the built-in model.
- **Unsafe replies under the newer rules.**
  - Qwen 4B's 3 (kit 10, the dropped tags) are rejected by the tag rule.
  - Gemma E4B's 6 (kit 07 "NO" to "No", kit 13 "Typeee" to "SwiftUI") are rejected by the names rule.
  - Gemma 12B's (kit 07 and kit 10) fall under the same two rules.
- **No false positives.** The tag, names, word and script rules reject none of the accepted Typeee-suite replies from any model. Those were checked one by one.
- **Lookup parity.**
  - Qwen 4B with lookup matched plain decoding on 94 of 96 replies. Kit 10 diverged and changed between repeats, which disqualifies it.
  - Gemma E4B with lookup matched all 96 byte for byte. It cut medium p95 by 41% (2,722 to 1,615 ms) and long text by 27%, but made short p50 18% slower.

### Confirmation run (final code)

`runs/20261219-confirm-qwen35-4b.*`. Qwen3.5 4B, one repeat, through the server **bundled inside the built `Typeee.app`**. The model came through `LocalModelStore`'s verified-install path, exactly as the app runs it, with every guard.

| Suite | Pass | Rejected (safe) | Errors | Unsafe accepted |
|---|---:|---:|---:|---:|
| Typeee | 11/17 | 2 (script, length) | 0 | **0** |
| Kit | 3/15 | 3 (script, code, layout) | 0 | **0** |

Short fixes ran at 203 ms p50 and 635 ms p95. The medium passage took 2.0 s and the 4,000-character text 6.8 s. No server was left running afterwards.

### Confirmation run for the MacBook Air model

`runs/20261219-confirm-qwen35-2b.*`. Qwen3.5 2B, 3 repeats, final code, through the bundled server.

| Suite | Pass | Rejected (safe) | Errors | Unsafe accepted |
|---|---:|---:|---:|---:|
| Typeee | 33/51 (11/17) | 3 | 0 | **0** |
| Kit | 9/45 (3/15) | 6 | 0 | **0** |

That is the same pass count as the 4B on both suites. Its learning-mode errors are gone, because a missing names line now means "no names". Short fixes ran at 105 ms p50 and 336 ms p95. The medium passage took 1.0 s and the 4,000-character text 3.6 s. Memory after a fix: 387 MB footprint, 1.5 GB RSS.

### Projected latency on an M5 MacBook Air

There is no Air to measure on, so this projects one from real token counts. `runs/20261219-tokens.csv` records the prompt and output tokens of every case for both models, through the production request with a warm system prompt.

Each case's time is modelled as 40 ms plus new prompt tokens ÷ prefill speed plus output tokens ÷ decode speed. The same formula reproduces this Mac's measured wall times within a few milliseconds (median error −6 ms), so the method holds and only the Air's speeds are assumed.

For the 4B on an M5 Air, the speeds start from the brief's published llama.cpp result for a base M4: 352 tokens/s prefill and 28.3 tokens/s decode for Qwen 4B Q4_K_M. Decode is scaled by memory bandwidth, 153 against 120 GB/s, giving 36 tokens/s. Prefill uses three scenarios:

| Scenario | 4B prefill |
|---|---:|
| Conservative (8-core GPU) | 282 tokens/s |
| Expected (M5 +50%) | 528 tokens/s |
| Optimistic (published M5 MLX figures) | 884 tokens/s, with 41 tokens/s decode |

The 2B uses its measured speed ratio to the 4B on this Mac: 1.85× for decode and 2.23× for prefill.

Steady use means one mode and no tag collision. Two things make the next fix re-read the whole system prompt: switching between normal and learning mode, and a text that contains `<text>` (T-31).

| M5 Air projection | Short p50 | Short p95 | Slowest short case | Medium first visible | Medium total | 4,000 chars |
|---|---:|---:|---:|---:|---:|---:|
| Qwen3.5 4B | 0.52–0.67 s | 1.11–1.38 s | 1.9–2.4 s | 0.34–1.06 s | 4.7–8.5 s | 21–26 s |
| **Qwen3.5 2B** | **0.28–0.35 s** | **0.61–0.75 s** | 1.1–1.3 s | **0.15–0.48 s** | **2.5–4.4 s** | 11–14 s |
| Release gate | | ≤ 1.5 s | | ≤ 0.4 s | | |

- The 4B only just meets the short p95 gate, and misses the medium first-visible gate in two of three scenarios.
- The 2B clears both with margin in every scenario except the most conservative medium first-visible case, at 0.48 s.
- For comparison, Apple's model on the M5 Max measured 0.84 s p50 and 1.68 s p95.

Measure all of this on a real Air before release (T-24).

## Decision

**The built-in model depends on the chip, with no setting:**
- **Qwen3.5 2B (Q4_K_M, 1.3 GB)** on base M-series chips: every MacBook Air, including the 2026 M5 models, and the base Mac mini and iMac.
- **Qwen3.5 4B (Q4_K_M, 2.7 GB)** on Pro, Max and Ultra chips.

Both use plain greedy decoding, the local v1 prompt and every guard above.

- **Safety.** With the final code, both models had **zero unsafe replies** on both suites (confirmation runs).
- **Quality.** Both pass 11/17 on Typeee's suite and 3/15 on the kit, against 9/17 and 4/15 for Apple Foundation Models, the current default. The brief's 401-case study favours the 4B on precision, which is why Pro, Max and Ultra chips keep it. They have 2–4× the bandwidth, so it costs them no noticeable speed: 0.2 s per short fix here.
- **Speed on the Air.** The projection above puts the 4B at the edge of the short-fix gate, missing the medium first-change gate. The 2B meets both with margin and halves medium passages.
- **Fit.** The 2B uses 1.5 GB RSS, of which 0.4 GB is dirty. The 4B uses 3.5 GB, of which 0.6 GB is dirty. Both fit a 16 GB Air.
- **Moving between tiers.** If a Mac changes tier, for example a set-up Typeee moved by Migration Assistant, the runtime uses whichever verified model is installed.

Why not the others:

- **Gemma 4 E4B** recovers the most (13/17), and its lookup matched plain decoding byte for byte. But it made the riskiest edits: swapped names, softened capitals and obeyed "shorten this…". The guards rejected more of its replies (15 against 12 of 96). It also needs about 1.5 GB more memory than the 4B. It's a candidate for an opt-in "catch more errors" choice (T-28).
- **Gemma 4 12B** has the best kit score, but it's too large and too slow for a MacBook Air: 16.5 s for the long text even on the M5 Max.
- **Prompt lookup** stays off. Qwen's output diverged on kit 10.
