# Proofread on your Mac with the built-in model

Typeee can run its own proofreading model on your Mac. You don't need an account, an API key or a server. After a one-time download, it works offline, and your text never leaves the Mac.

## Requirements

- A Mac with Apple silicon and 16 GB of memory or more. That includes the base 2026 MacBook Air.
- About 2 GB of free disk space, or 3.5 GB on a Pro, Max or Ultra chip.

On a Mac with 8 GB of memory, Typeee starts with Apple Foundation Models instead. The built-in model would leave too little memory for your other apps.

## Set it up

1. In setup, or in **Settings → AI provider**, choose **Built-in Model**. New installs on a supported Mac start with it selected.
2. Click **Download**. Typeee fetches two things:
   - The [llama.cpp](https://github.com/ggml-org/llama.cpp) runtime (11 MB, MIT license) from GitHub.
   - The model that suits your Mac, from Hugging Face. Both models are Q4_K_M and licensed under Apache 2.0.

   The app itself stays small because neither is built in. If the download stops, click **Download** again and it picks up where it left off.

   | Your Mac's chip | Model | Download |
   |---|---|---|
   | M-series base chip: every MacBook Air, Mac mini and iMac with a base chip | Qwen3.5 2B | 1.3 GB |
   | Pro, Max or Ultra | Qwen3.5 4B | 2.7 GB |

   A base chip has less memory bandwidth, so the smaller model keeps fixes quick. On Typeee's tests, both models scored the same.
3. Typeee checks both files against their published SHA-256 and starts the model once. The first start takes a little longer, about 17 seconds on an M5 Max, while macOS checks the new runtime. Then Typeee runs the test sample by itself. When "I received the message." appears, click **Continue**, or **Connect** in Settings.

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

Short messages take a fraction of a second on recent Macs. A long passage streams into the field as it goes, and you can cancel at any time by typing or clicking. The first fix after you log in takes a second or two longer while the model loads.

## If a fix looks wrong

Typeee checks every reply before it changes your text. It rejects a reply that:
- drops or adds code
- translates part of your text
- leaves out a request it should have corrected
- changes links, numbers or line breaks

You then see **The result looked wrong, so it wasn't applied**. Your text stays as it was.
