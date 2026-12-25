# Proofread on your Mac with a local model

Typeee can download and run an open-weight **Qwen3.5** proofreading model on your Mac via **llama.cpp**. Neither the model nor the runtime is built into Typeee, and Qwen3.5 is an independent open-weight model (Apache 2.0), not Typeee's own model. You don't need an account, an API key or an external server. After a one-time download, it works offline, and your text never leaves the Mac.

## Requirements

- A Mac with Apple silicon and 16 GB of memory or more. That includes the base 2026 MacBook Air.
- About 2 GB of free disk space for Qwen3.5 2B, or 3.5 GB for Qwen3.5 4B.

On a Mac with 8 GB of memory, Typeee starts with Apple Foundation Models instead. A local model would leave too little memory for your other apps.

## Set it up

1. In setup, or in **Settings → AI provider**, choose **Local Model**. New installs on a supported Mac start with it selected.
2. Choose **Qwen3.5 4B** or **Qwen3.5 2B** in the **Model** menu. Typeee preselects **Qwen3.5 4B** on all 16 GB+ Apple silicon Macs, including MacBook Air, and you can switch models at any time:

   | Model | Download | Notes |
   |---|---|---|
   | **Qwen3.5 4B** (Q4_K_M, Apache 2.0) | 2.7 GB | Higher correction quality on keyboard typos, no-backspace retyping and garbled text. Recommended default on all 16 GB+ Apple silicon Macs. |
   | **Qwen3.5 2B** (Q4_K_M, Apache 2.0) | 1.3 GB | Smaller download, faster decoding and lower memory usage. Optional choice on any 16 GB+ Apple silicon Mac. |

3. Click **Download**. Typeee fetches two things:
   - The [llama.cpp](https://github.com/ggml-org/llama.cpp) runtime (11 MB, MIT license) from GitHub.
   - Your chosen open-weight Qwen3.5 model from Hugging Face.

   The app itself stays small because neither is bundled inside Typeee. If the download stops, click **Download** again and it picks up where it left off.
4. Typeee checks both files against their published SHA-256 and starts the model once. The first start takes a little longer, about 17 seconds on an M5 Max, while macOS checks the new runtime. Then Typeee runs the test sample by itself. When "I received the message." appears, click **Continue**, or **Connect** in Settings.

## What runs on your Mac

Typeee runs the llama.cpp server it downloaded, from `~/Library/Application Support/Typeee/Runtime`.

The server starts with your first fix. It stays out of the way:
- It listens only on the loopback address, with a key that changes every time it starts.
- It keeps no logs and never connects to the internet.

Memory and lifetime:
- While you fix text, it uses about 1.5 GB of memory with the 2B model, or 3.5 GB with the 4B. Most of that is the model file itself, which macOS can reclaim when another app needs the room. The server's own working memory is about 0.4 GB with the 2B, or 0.6 GB with the 4B.
- After five minutes without a fix, it unloads the model. The next fix takes a moment longer while the model reloads.
- It stops when Typeee quits, or when macOS runs short of memory.

The model file lives in `~/Library/Application Support/Typeee/Models` and is excluded from backups.

## Speed

Short messages take a fraction of a second on recent Macs. A long passage streams into the field as it goes, and you can cancel at any time by typing or clicking. With the 4B model on a MacBook Air, the longest texts can take about two minutes. Typeee keeps the display on until the fix finishes. The first fix after you log in takes a second or two longer while the model loads.

## If a fix looks wrong

Typeee checks every reply before it changes your text. It rejects a reply that:
- drops or adds code
- translates part of your text
- leaves out a request it should have corrected
- changes links, numbers or line breaks

You then see **The result looked wrong, so it wasn't applied**. Your text stays as it was.
