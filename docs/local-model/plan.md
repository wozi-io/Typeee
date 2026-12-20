# Built-in local model: plan

Started 19 December 2026. The work is uncommitted on `dev` in the main checkout. Inputs:

- *Typeee-Local-Correction.pdf*, the 18 December research brief.
- The Typeee-Eval kit, now vendored in `scripts/eval/kit`.
- The 18 December benchmark run on this Mac.

Track progress in [tracker.md](tracker.md). Tests and pass criteria are in [testing-plan.md](testing-plan.md), results in [eval.md](eval.md), and every run in [testlog.md](testlog.md).

## Goal

Typeee fixes text with a model that runs on the user's Mac. It is the default for new installs on any Mac that can run it, including the base 2026 MacBook Air. The user needs no account, key or server. The text never leaves the Mac. After setup, fixes stay as fast and as faithful as with Apple Foundation Models or better.

## Target hardware

| Mac | What it means for the design |
|---|---|
| MacBook Air (M5, 2026), 13" and 15" | The base model has 16 GB, a 10-core CPU, an 8- or 10-core GPU and 153 GB/s of memory bandwidth ([Apple](https://support.apple.com/126320)). It is fanless. This is the floor we design for. It gets Qwen3.5 2B. |
| Any Apple silicon Mac with 16 GB or more | Base chips get the 2B. Pro, Max and Ultra get the 4B. Same settings and guards. |
| 8 GB Macs (M1/M2 base) | Not a default. They keep Apple Foundation Models, as the brief recommends, until a 2B model passes the voice and safety tests. |
| Intel Macs | Not supported. Typeee already requires macOS 26. |

We expect decoding on the Air to run about four times slower than on the M5 Max development Mac, because it has a quarter of the memory bandwidth. The M5 Max numbers in [eval.md](eval.md) are therefore an upper bound. They are not a promise for the Air. The brief's public M4 and M5 base results are the closest proxy until we test on a real Air ([testing-plan.md](testing-plan.md#device-tests)).

## Decisions

| Decision | Choice | Why |
|---|---|---|
| Model | Per chip, with no setting. **Qwen3.5 2B** Q4_K_M (1.28 GB) on base M-series chips, including every MacBook Air. **Qwen3.5 4B** Q4_K_M (2.74 GB) on Pro, Max and Ultra. Both Apache 2.0, pinned by revision and SHA-256. | Both had no unsafe replies, scored the same on both suites, and beat Apple's model. A calibrated projection for the M5 Air shows the 2B clearing the speed gates with margin while the 4B sits at the edge. Pro chips keep the 4B, which the brief's 401-case study favours on precision. See [eval.md](eval.md#decision). |
| Runtime | llama.cpp `llama-server` b11146 (commit 7fe450e19), the official macOS arm64 build, **downloaded during setup**. It is never bundled. | The brief's first choice, and the build we benchmarked. Leaving it out keeps the app at 9 MB instead of 33 MB, and the DMG at 2.5 MB instead of 14.6 MB. |
| Decoding | Greedy, neutral penalties, thinking off, one slot, 8K context, prompt cache on | These are the brief's settings. An 8K context fits 4,000 CJK characters in and out. |
| Prompt lookup (ngram) | Off | It failed the brief's bar on our run: medium p95 needs to fall at least 15% with byte parity. Retest on the Air, where decoding is slower and lookup could help (T-14). |
| Default | New installs on capable Macs start on the built-in model, even before the download. Saved choices never change. | That is the goal. Existing users keep their provider. |
| Download | One **Download** step in setup. It fetches the runtime archive (11 MB, GitHub) and the model (Hugging Face), each by pinned URL, resumable and SHA-256 verified. Then it starts the model once to take the one-time first-launch cost before the test. | The user asked to keep the app small and download during onboarding. Hugging Face and GitHub see the download requests, but never any text. |

## Model per chip

`LocalModel.current` reads `machdep.cpu.brand_string`:
- "Pro", "Max" or "Ultra" in the name selects the 4B (`LocalModel.standard`).
- Anything else selects the 2B (`LocalModel.compact`).

| Model | File | Bytes | Revision | SHA-256 |
|---|---|---:|---|---|
| Qwen3.5 2B | `unsloth/Qwen3.5-2B-GGUF` · `Qwen3.5-2B-Q4_K_M.gguf` | 1,280,835,840 | `f6d5376` | `aaf42c8b…9223` |
| Qwen3.5 4B | `unsloth/Qwen3.5-4B-GGUF` · `Qwen3.5-4B-Q4_K_M.gguf` | 2,740,937,888 | `e87f176` | `00fe7986…11a4` |

If a Mac ends up with the other tier's model, as after Migration Assistant, the runtime uses whichever verified model is installed. If the Air measurements in T-24 show the 4B also clears the gates there, switching base chips back to the 4B is a one-line change in `LocalModel.recommended`.

## How it works

- `ProviderKind.local` (TypeeeCore). This is a provider with no settings. It uses the online prompt, because Qwen follows it well. Fixes go through `ProviderClient` like any OpenAI-compatible server, so streaming, `<names>` parsing and every reply guard apply unchanged.
- `LocalModel` (spec), `LocalModelStore` (path, install, verify) and `LocalModelDownload` (URLSession download with resume data), in `Sources/TypeeeCore/LocalModel.swift`.
- `LocalModelRuntime`, in `Sources/TypeeeCore/LocalModelRuntime.swift`:
  - It starts `llama-server` on 127.0.0.1 at a free port, with a fresh 256-bit key passed through `LLAMA_API_KEY`, so it never appears in `ps`.
  - It runs with `--offline`, `--no-webui`, `--no-slots` and `--log-disable`, and its output goes to /dev/null.
  - It waits for `/health`.
  - The first tap of the shortcut (`FixController.prepare`) loads the model and caches the system prompt, unless the server ran a fix in the last 4.5 minutes.
  - The server unloads the model after 5 idle minutes.
  - Typeee stops the server on quit and on critical memory pressure.
  - A `/bin/sh` watchdog blocks on a pipe and stops the server if Typeee crashes. A stale-PID check at the next launch covers anything that still slips through.
- Guards for every provider, each added after a failure in the eval:
  - Code and tags.
  - Script, against translation and Simplified-to-Traditional rewrites.
  - Word retention, against dropped instructions.
  - Names and capitals.

  The built-in model also gets Apple's layout guard. It may leave out the names line in learning mode.
- App: `Preset.local` ("Built-in Model") and `AppModel.localDownload`. `LocalModelPanel` shows what the model is, where text goes, and download progress. The main button reads Download until the model is installed, then Test and Continue.
- Packaging: the app ships without the runtime or a model.
  - `LocalModelStore.installRuntime` downloads the pinned archive, checks its SHA-256 and unpacks only the server, its libraries and the MIT notice into `~/Library/Application Support/Typeee/Runtime/llama-<tag>`. It removes older versions.
  - `verify_app` fails if `Contents/Helpers` appears.
  - `scripts/fetch-llama-helper.sh` fetches the same archive for development evals only.

## Phases

| Phase | Scope | Exit criteria |
|---|---|---|
| P0 Setup | Worktree, kit vendored, plan, tracker, testing plan | Docs in place, work moved off `dev` |
| P1 Evidence | Sweep Qwen 2B and 4B, Gemma E4B and 12B, and Apple on Typeee's 16 cases, the kit's 15 and a 4,000-character CJK case; lookup arm; prefix-cache check | Results in [eval.md](eval.md), model chosen |
| P2 Core | Provider kind, request, runtime, store, download, unit tests | `swift test` green, eval runs through `.local` |
| P3 App | Default selection, setup and settings panel, prewarm, quit, logs | App tests green, manual setup run on this Mac |
| P4 Packaging | Runtime and model downloaded and verified during setup; no helpers in the app | A runtime installed from GitHub serves a live eval; rehearsal build passes `verify_app` at about 9 MB |
| P5 Device | MacBook Air M5 16 GB: cold start, wake, 100 warm fixes, memory, thermals, lookup retest | Release gates below, measured on the Air |
| P6 Release | Guide and privacy docs, release notes, larger frozen holdout | Holdout reviewed, gates met |

## Release gates

From the brief, adapted to Typeee.

- Zero unsafe commits across the eval suites. Measure it on the frozen holdout before release (T-16).
- Clean retention at least equal to Apple Foundation Models on the same cases.
- On the MacBook Air: short-text p95 under 1.5 s and medium first visible change under 400 ms with a warm model. Cold start to first change under 5 s.
- Memory: under 4.5 GB footprint while active, under 300 MB after idle unload, and no swap growth during a 100-fix run alongside Safari, Slack and Xcode.
- A crash or force quit never leaves a server running for more than a few seconds.

## Risks and open questions

- **Under-correction.** Qwen 4B sometimes leaves heavily garbled text alone (kit case 01). That is the safer error, but it is a quality gap. Options: prompt tuning for the local model, Q5_K_M, or Gemma E4B as an opt-in for more recovery.
- **No Air on hand.** Nothing here has run on an M5 Air yet. The per-chip choice rests on a projection calibrated on this Mac ([eval.md](eval.md#projected-latency-on-an-m5-macbook-air)). P5 is blocked on access to an Air, or on the user's MacBook Air if it has an M5 and 16 GB.
- **8 GB Macs.** They stay on Apple's model. Revisit with Qwen3.5 2B after its safety results (T-15).
- **Runtime updates.** llama.cpp moves fast (v1.2.0 shipped 16 December). Pin it, and rerun the eval and parity checks before any bump.
- **Download size.** 2.7 GB over slow Wi-Fi takes a while. The download resumes after a failure, and setup can switch to another provider meanwhile.
