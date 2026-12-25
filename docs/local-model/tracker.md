# Built-in local model: work tracker

Status: **done**, **in progress**, **todo**, **blocked**. The phases are in [plan.md](plan.md). Evidence goes in [testlog.md](testlog.md).

| ID | Phase | Item | Status | Notes |
|---|---|---|---|---|
| T-01 | P0 | Keep the work in one place | done | On 19 Dec it moved into a worktree. On 20 Dec it moved back onto `dev` in the main checkout, uncommitted and rebased onto PR #42 (`6e0d5b2`), following the rule to work only on the main branch. The worktree was removed. |
| T-02 | P0 | Vendor the eval kit into `scripts/eval/kit` | done | Includes cases, prompt, bench/audit/parity scripts and sources |
| T-03 | P0 | Plan, tracker, testing plan, eval and test log | done | `docs/local-model/` |
| T-04 | P1 | Launcher matches the brief: plain by default, lookup opt-in, hardening flags, Q4_K_M presets, 8K context | done | `scripts/local-model.sh` |
| T-05 | P1 | Eval harness: kit cases with kit scoring, repeats, JSONL output, `--local` path, CJK limit case | done | `scripts/eval-local.swift`, `scripts/eval/typeee-cases.swift` |
| T-06 | P1 | Prefix-cache check for Qwen3.5 hybrid layers | done | Default checkpoints reuse 771/792 tokens: 495 ms cold, ~125 ms warm |
| T-07 | P1 | Sweep: Qwen 4B (plain and lookup), Qwen 2B, Gemma E4B (plain and lookup), Gemma 12B, Apple | done | 3 repeats each. Results and decision in [eval.md](eval.md). The model depends on the chip: 2B on base chips (MacBook Air), 4B on Pro, Max and Ultra. |
| T-08 | P1 | Local prompt tuned for the built-in model, measured on both suites | done | v1 kept: it beat v2 on Qwen 4B (11 vs 9 of 17) and E4B (14 vs 10). See eval.md |
| T-09 | P2 | `ProviderKind.local`, `localRequest`, `ProviderClient` routing, error mapping | done | |
| T-10 | P2 | `LocalModel`, `LocalModelStore`, `LocalModelDownload` (resume, SHA-256, backup exclusion) | done | |
| T-11 | P2 | `LocalModelRuntime`: loopback, random key in env, offline, health wait, idle sleep, memory pressure, quit, crash watchdog, stale PID | done | Watchdog verified with `kill -9` |
| T-12 | P2 | Guards for all providers: code and tags (`.code`), script (`.script`), word retention (`.words`), names and capitals (`.names`); layout guard and optional names line for `.local` | done | Each comes from a failure in eval.md. No false positives on any model's accepted replies. |
| T-13 | P2 | Unit tests for the request, provider, guards, store, download, runtime, hardware, default and setup flow | done | `LocalModelTests.swift`, `SetupTests` |
| T-14 | P5 | Retest prompt lookup on the MacBook Air | blocked | M5 Max: medium p95 down 28%, but kit:10 diverged and was unstable across repeats, so it stays off. Needs an Air and a newer llama.cpp. |
| T-15 | P6 | 8 GB Macs: evaluate Qwen3.5 2B as their default | todo | Apple stays the default there for now. The 2B is already the MacBook Air model at 16 GB, with 0 unsafe replies and 1.5 GB RSS. |
| T-16 | P6 | Frozen holdout of 500+ texts, a third of them clean, with two blind reviewers | todo | From the brief's validation plan |
| T-17 | P3 | Default to `.local` for new installs on capable Macs | done | `AppModel.init(localReady:)` |
| T-18 | P3 | Setup and Settings: Built-in Model panel, Download/progress/verify/failure, auto-test after download | done | `LocalModelPanel` |
| T-19 | P3 | Prewarm on first tap, stop on quit, `protocol=local-llama` in the activity log | done | |
| T-20 | P3 | Reply timeout for the built-in model: 120 s, plus 1 s per 60 bytes of text | done | The CJK limit case takes 19 s on M5 Max but 112–123 s on an M4 Air, so a flat 120 s was too short |
| T-21 | P4 | Runtime downloads during setup, not bundled; `verify_app` rejects helpers in the app | done | The app went from 33 MB to 9 MB and the DMG from 14.6 MB to 2.5 MB. `LocalModelStore.installRuntime` was tested with a stub archive and live from GitHub. |
| T-22 | P4 | Manual setup pass in the built app on this Mac | blocked | The screen is locked, and new local builds have no Accessibility permission, so setup can't get past its first step. Covered instead by: the bundled-runtime evals through the built app's server, the verified-install path, and `SetupTests.builtInModelVerifiesItsFileThenTestsThenContinues`. |
| T-23 | P4 | Rehearsal distribution build passes `verify_app` | done | It also passes the new runtime and notice checks. The DMG verified. |
| T-24 | P5 | MacBook Air M5 16 GB device tests: cold start, wake, 100 warm fixes, memory, thermals | blocked | Needs the device. A calibrated projection puts the 2B at 0.6–0.75 s short p95 and 0.15–0.48 s medium first visible on an M5 Air. |
| T-25 | P6 | Guide, README and built-in-model page; release notes | in progress | `docs/built-in-model.md` written. Release notes pending. |
| T-26 | P6 | Evaluate llama.cpp v1.2.0 against b11146 (parity and speed) | todo | |
| T-27 | P6 | "Remove download" control for users who switch away from the built-in model | todo | Frees 2.7 GB |
| T-28 | P6 | Opt-in "catch more errors" model: Gemma 4 E4B with byte-identical lookup | todo | Best recovery (13/17) and 41% faster medium p95 with lookup. Needs about 1.5 GB more memory, and the names guard on. |
| T-29 | P3 | Show which guard rejected a fix in the Debug Log | todo | `ReplacementLog` already records `check(UnsafeCheck)`. Add the new cases to the guide's troubleshooting. |
| T-30 | P5 | Idle unload and wake on this Mac | done | 97 MB footprint and 181 MB RSS after idle. The wake fix took 584 ms. Repeat on the Air. |
| T-31 | P6 | Move the collision delimiter (`text-<UUID>`) out of the system prompt | todo | A text containing `<text>` makes its fix and the next one re-read the whole system prompt (690 tokens). The brief says a fresh delimiter belongs after the cached prefix. |
| T-32 | P6 | One system prompt for normal and learning modes | todo | Switching modes re-reads about 500 tokens. Move the names instruction into the user message, then re-run the eval. |
| T-33 | P2 | Per-chip model: 2B on base chips, 4B on Pro, Max and Ultra; fall back to an installed model | done | `LocalModel.current`, `LocalModelRuntime.installed`. Unit tests cover the chip names and the migration case. |
| T-34 | P3 | Take the one-time first start of a newly downloaded runtime inside setup ("Getting the model ready…") | done | That first start took 17 s here, while macOS checked the new binaries and Metal compiled its shaders. Later starts take 0.8–0.9 s. |
