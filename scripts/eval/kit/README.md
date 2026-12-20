# Typeee local correction evaluation

This kit accompanies **Typeee-Local-Correction.pdf**. It includes 15 synthetic regression cases, an example system prompt, a local OpenAI-compatible SSE tester, a llama.cpp template and token probe, byte comparison, and a reproducible analysis of public proofreading results. It contains no model, engine, user text or cloud client.

The scripts need Python 3.9+ with the standard library. The server launcher also needs a recent Metal-enabled `llama-server` in PATH and one local text GGUF. Run commands in the extracted Typeee-Eval directory. Files passed to `--out` must be new. The launcher leaves the model and installation unchanged.

## 1. Establish a direct-mode baseline

In one terminal, check the test kit, record the runtime version and start the server.

```sh
python3 -B check.py
llama-server --version
llama-server --help
shasum -a 256 /path/to/Qwen3.5-4B-Q4_K_M.gguf
sh serve.sh /path/to/Qwen3.5-4B-Q4_K_M.gguf plain
```

The first comparison uses [Qwen3.5-4B Q4_K_M](https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/tree/main). Compare with [2B](https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/tree/main) for 8 GB or [Gemma 4 E4B IT Q4_0](https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF/tree/main) for recall. No image projector is needed. Keep the model hash, template, chip, RAM, OS build, engine commit and launch mode with every run. Check flags against the installed build. The settings target the linked [server documentation](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md) as reviewed on 18 December 2026.

The default launcher binds only to 127.0.0.1 on port 8080. Synthetic inputs can be used as supplied. For access control, set the same random secret in the server's `LLAMA_API_KEY` and the client's `TYPEEE_KEY` environment variables. Restrict local logs and caches. Localhost does not prevent another local process accessing an unauthenticated service. Confirm your selected server actually runs locally and disables any cloud routing. The client never follows redirects or uses a proxy. Output files contain plaintext responses. Use only synthetic fixtures when testing a new backend.

In a second terminal, run these commands separately. A nonzero review status is normal if a model fails a strict check.

```sh
python3 bench.py --out plain.jsonl --repeat 3
python3 bench.py --out bypass.jsonl --repeat 3 --no-cache
python3 audit.py --qwen35 --out direct.jsonl
```

- `--ids 01,03,04,10,14` selects cases. `--system path.txt` supplies a production system prompt. The default is a proposed prompt, distinct from the public study and Typeee's current prompt. It is read with Python's normal newline handling. Case 13 appends a trusted names instruction. Case 10 leaves literal delimiters in place to test failure. Also test escaped production input in the app.
- `--warmups 0` skips the default single synthetic warm-up. This does not start a cold model. For true cold timing measure process start, ready and end-to-end time separately. Try `TYPEEE_IDLE=180`, `TYPEEE_CTX=4096` or `TYPEEE_PORT=8080` on the server. Match a changed port with `--port` on the client.
- `--no-cache` requests `cache_prompt=false` on llama.cpp. Confirm with server counters. A warm-up does not guarantee a hit. Alternating cases prevents adjacent identical prompts in the default repeated run. A multi-entry cache may still reuse a whole earlier prompt. Audit cache counts, reject full-input hits for warm-prefix latency estimates and use many distinct production-like cases. Do not infer a p95 from 15 inputs.
- Direct mode caps completions at the lower of `--max-tokens` (default 1700) and the larger of 128 or the UTF-8 byte count plus 96. This is a test heuristic. Count prompt and response tokens with the actual tokenizer before using arbitrary examples. Reserve headroom for EOS and names. Check both 4K and 8K with the largest style and dictionary. A length finish is a failure.
- `--profile mlx --port 8080 --model MODEL_ID` sends template kwargs and stream usage without llama.cpp-specific cache knobs. For LM Studio or Ollama use `--profile minimal` with the correct model ID and port, commonly 1234 or 11434. Set thinking, neutral penalties and caching on the chosen server. Unsupported or ignored fields must be checked there.

## 2. Inspect direct mode

`audit.py` calls the native llama.cpp routes `/apply-template`, `/tokenize` and `/completion` with a token array and raw token reporting. It uses the supplied synthetic cases, default prompt and a 512-token cap. It records the rendered suffix, hash, output, raw IDs as returned, stop type and native timings. The Qwen3.5 option expects an empty closed think block at the end of the rendered prompt. Omit that option for other templates. Inspect the first generated IDs with the pinned tokenizer, including special tokens, and account for EOS reporting. Check for duplicate BOS and match native prompt counts with the chat route before interpreting differences.

This probes the model before chat response parsing. It cannot establish that the OpenAI-compatible route renders or filters identically. Compare the raw bytes with `bench.py` and inspect server-side generated IDs on the actual chat path. Empty reasoning fields alone do not establish zero generated reasoning.

For a paired thinking diagnostic, stop the server and restart in `diagnostic` mode using the same GGUF. Run the two arms on the same case IDs, once without and once with `--thinking`. Confirm that the template switch took effect. Use only the direct arm for the product. For a quality-only comparison allow the reasoning arm enough context and generation budget, using a larger --max-tokens value if needed. The --thinking diagnostic skips the short-input cap. Count truncations separately. Judge the final visible corrections blind and retain the observed time and token penalties. Do not infer equivalence from a handful of cases.

## 3. Test prompt lookup

Stop the previous server. In the first terminal use the same weights and a new launch mode.

```sh
sh serve.sh /path/to/Qwen3.5-4B-Q4_K_M.gguf lookup
```

In the second terminal run the matched tests.

```sh
python3 bench.py --out lookup.jsonl --repeat 3
python3 parity.py plain.jsonl lookup.jsonl
```

The comparison checks complete UTF-8 output, finish, input and system hashes, repeat stability and transport errors. Keep the engine, weights, sampling, template and case set fixed yourself. A first/second time ratio above one favors the second run. Compare p95 and maximum gaps separately in each run. A single unexplained output divergence disqualifies the optimization pending investigation. Equal outputs still require safety and quality review.

## 4. Read the results

Each request has a fresh HTTP connection. Timers start before the HTTP request. The client records the first nonempty text delta, first delta with non-whitespace, last delta, largest inter-chunk gap, time to the stream terminator, usage and any server timing data. Missing counters mean unknown. Raw native decode rate is reported only when the server exposes it. The printed latency distribution includes completed text requests even if their quality fails. Report failures separately. The runner does not measure Accessibility (AX), app focus, screen redraw, energy or working memory. Use the same monotonic clock in Typeee from hotkey through field readback.

Exact scoring uses the supplied references, respecting code points, line endings and whitespace. The names trailer is checked and removed only on the designated case. A review flag or transport failure returns exit status 1. Exact mismatch alone is a review candidate and may be a valid alternative. Rule checks use known literals, digits, common emoji components and simple layout patterns. They cannot detect every attack, translated phrase, changed meaning or Unicode grapheme. Never use this code to authorize a field write.

For offline Apple or approved synthetic cloud baselines, export one JSON object per line with string `id` and `output`. Include the names line for case 13. Optional `first_content_ms` and `total_ms` values are in milliseconds. A row may include `transport_flags` as an array. Keep output untrimmed. Use `--ids` if the file covers only a subset.

```sh
python3 bench.py --score apple.jsonl --out apple-checked.jsonl
```

## 5. Reproduce the public benchmark slices

[LLM Grammar Bench by Meboki](https://github.com/mebokihq/llm-grammar-bench) provides the cases, references and saved results under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The included `published-slices.csv` is a new aggregation of that data. No benchmark inputs or model response files are redistributed. The included `reanalyze.py` reads JSONL only. It verifies IDs and input equality and computes whitespace-based size groups, medians and exact saved-string counts without the benchmark scorer's normalization. The CSV lists the Git blob IDs of the source files so repository changes are detectable.

```sh
python3 reanalyze.py /path/to/llm-grammar-bench > recomputed.csv
diff -u published-slices.csv recomputed.csv
```

The English and European test sets are different. The Apple run was on a different Mac. These are full-call timings of third-party runs, with no SSE or AX timing. See `sources.md` for the model cards, benchmark records, papers, runtime sources and issue discussions.

## Verification boundary

Offline fixture checks, negative tests, mocked SSE, mocked native routes, exact parity checks, a loopback stand-in and the public data reanalysis were exercised during preparation. No Apple GPU, local model or live Typeee session was available. The presets remain experiments until the chosen engine build and the host apps pass local tests.
