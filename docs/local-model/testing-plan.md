# Built-in local model: testing plan

What we test, how, and what counts as a pass. Record every run in [testlog.md](testlog.md) and results in [eval.md](eval.md). The scope and gates come from [plan.md](plan.md).

## 1. Unit tests (every change)

```sh
swift test --no-parallel -Xswiftc -warnings-as-errors
swift test --no-parallel -Xswiftc -warnings-as-errors -Xswiftc -DTYPEEE_LOCAL_DIAGNOSTICS   # also the log tests
```

Known issues on the development Mac:
- `ProviderCLITests.missingCLIIsFoundAfterItIsInstalled` always fails, because Claude Code is installed.
- PracticeTests and the KeyListener first-tap tests fail while the screen is locked (`CGSSessionScreenIsLocked`).

Compare any other failure against a detached `origin/dev` worktree.

New coverage, in `Tests/TypeeeCoreTests/LocalModelTests.swift` and `Tests/TypeeeTests/SetupTests.swift`:

| Area | Checks |
|---|---|
| Request | Loopback URL, bearer key, greedy and neutral sampling, `cache_prompt`, thinking off, `max_tokens` from `LocalModel.outputLimit`, system then user messages, no `extraJSON` |
| Provider | `.local` identity, timeout, validation (no key, no extras), the online prompt, and streaming replies parsed through the OpenAI-compatible path with every guard |
| Code guard | Fenced and inline code unchanged passes. Edited, dropped, moved or added code is rejected with `.code`. CRLF before a fence counts as a break. Typed tags (`</text>`) and `<think>` blocks are covered too. |
| Script, word and names guards | Translation, Simplified-to-Traditional rewrites, dropped instructions, name swaps and softened capitals are rejected. Heavy typos, added missing words, self-corrections, "i" to "I" and "monday" to "Monday" pass. |
| Store | Installed only with the right size and a matching marker. An unverified file of the right size is verified, not downloaded. A mismatch is removed. Remove clears partial and resume files. |
| Download | Served through a stub `URLProtocol`: progress, SHA mismatch rejected, HTTP error rejected, cancellation keeps no partial install |
| Runtime | Arguments (loopback host, `--offline`, `--no-webui`, `--no-slots`, `--log-disable`, `-np 1`, 8K context, idle sleep); free port; random key; issue order (memory, runtime, download) |
| Hardware | 8 GB is rejected, 16 GB (reported a little under 16 GiB) is accepted |
| Default | A new install on a capable Mac starts on `.local`. Otherwise Apple, then OpenAI. A saved choice always wins. |
| Setup | The Download button while missing, Downloading… while busy, and Test once installed |

## 2. Runtime integration (each runtime or model change)

Uses the real server and model on this Mac.

```sh
bash scripts/fetch-llama-helper.sh
sh scripts/eval-local.sh --local --suite kit --ids 01,04,10,13 --verbose   # smoke test; verifies an existing download first
TYPEEE_LLAMA_SERVER= sh scripts/eval-local.sh --local  # installs the runtime exactly as setup does, then uses it
```

| Check | How | Pass |
|---|---|---|
| Start and stop | Run the eval, then `pgrep -f llama-helper/llama-server` | No server is left after the eval exits |
| Crash cleanup | Start an eval, `kill -9` the eval process, check `pgrep` within 3 s | The server and watchdog are both gone |
| Prefix cache | Two requests with the same system prompt and different text, `timings.cache_n` | The second request reuses at least 90% of the system prompt |
| Thinking off | `python3 -I scripts/eval/kit/audit.py --qwen35 --port N --out new.jsonl` against a plain server | Empty closed think block in the rendered prompt, no reasoning tokens generated |
| Context | `typeee:17` (3,897 CJK characters with emoji) | Finishes or is rejected. Never a cut-off reply. |
| Memory pressure | `memory_pressure -S -l critical` while warm | The server stops, and the next fix restarts it |

## 3. Quality and latency eval (each model, prompt, quant or runtime change)

```sh
sh scripts/eval/sweep.sh      # every candidate, 3 repeats, outputs in docs/local-model/runs
```

Suites:

- `typeee`: Typeee's 16 regression cases plus the 4,000-character CJK case.
- `kit`: the brief's 15 synthetic adversarial cases. They are scored like the kit's `validate()`: exact match against the references, plus protected literals, layout, digits, emoji, wrappers, reasoning markup and clean-text retention.

Every case runs through `ProviderClient`, which means Typeee's real prompt, request, stream parser and reply guards.

Report for each candidate:

- Cases passed.
- Accepted, rejected (safe) and errors.
- **Unsafe accepted**: replies that passed the guards with a severe flag. Each one needs review.
- Clean texts kept exactly.
- First visible and total time, p50 and p95, by length group.

Pass for the shipped model:

- Zero unsafe accepted replies on both suites.
- Clean retention at least equal to Apple Foundation Models.
- No errors other than guard rejections.
- Stable outputs across repeats.

Prompt lookup must also match the plain run byte for byte (`parity.py`) and cut medium p95 by at least 15%.

## 4. App checks on this Mac (each UI or flow change)

```sh
bash scripts/build-local.sh debug && open .build/Typeee.app
```

Use a fresh settings domain (`defaults delete io.wozi.typeee-mac.local`) or a new user account.

1. On a new install, setup selects **Built-in Model**, and the main button reads **Download**.
2. The download shows progress. Cancel and download again, and it resumes. Turning off Wi-Fi shows a failure, and Download retries.
3. When the download ends, the test runs by itself, and the button reads **Continue**.
4. Practice and real fixes work in TextEdit, Notes, Safari and Slack. The first fix after launch includes the model load.
5. Activity Monitor shows `llama-server` only after the first tap. It drops to a small footprint 5 minutes after the last fix. Quitting Typeee removes it.
6. Switching to another provider and back works. Saved providers are never changed on upgrade.

## 5. Device tests

On a MacBook Air (M5, 2026, 16 GB), which runs the 2B model, and an 8 GB Mac for the fallback.

| Measure | Method | Gate |
|---|---|---|
| Model choice | New install, setup panel | The Air shows "Qwen3.5 2B" and a 1.3 GB download. A Pro, Max or Ultra Mac shows "Qwen3.5 4B" and 2.7 GB. |
| Projection check | `sh scripts/eval/sweep.sh` with the 2B (and the 4B for comparison); compare with the projection in eval.md | Measured short p95 and medium first visible fall within the projected ranges, or the eval explains why not |
| Cold start | Quit Typeee, purge the file cache (`sudo purge`), time the first fix | First change in under 5 s |
| Wake | Wait 6 minutes after a fix, then fix again | First change in under 2 s |
| Warm short | 100 distinct short fixes (`sweep.sh` with `REPEAT=3`, plus the app) | p95 under 1.5 s |
| Medium | `typeee:16`, `kit:14` | First visible change under 400 ms |
| Memory | Activity Monitor footprint, active and idle; `vm_stat` swap before and after | Under 4.5 GB active, under 300 MB idle, no swap growth |
| Thermals | 100 fixes in a row on battery | No throttling-driven p95 regression over 25% |
| Lookup | `sweep.sh` lookup arm and `parity.py` | Byte parity and medium p95 down 15% or more, or it stays off |
| 8 GB Mac | New install | Defaults to Apple Foundation Models, and the Built-in Model row explains the 16 GB requirement |

| Runtime install | Remove `~/Library/Application Support/Typeee/Runtime`, then run the line above | The archive's SHA-256 matches, exactly the 12 kept files are unpacked, the server runs, and the archive is deleted |
| App size | `du -sh .build/Typeee.app` after `build-local.sh` | About 9 MB, with no `Contents/Helpers` |

## 6. Distribution

```sh
bash scripts/build-distribution.sh rehearse
```

- `verify_app` passes and finds no `Contents/Helpers`. The runtime comes from setup's download, not the app.
- A notarized test build runs a fix on a clean Mac with Gatekeeper on.
- The model file's Apache 2.0 license and source are linked from the guide.
