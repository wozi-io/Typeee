# Typeee for Mac

Double-tap **Right Shift** to fix spelling and grammar in the app you're writing in. Double-tap again while **Fixed** is on screen to bring back your original text.

[**Download for Mac**](https://github.com/wozi-io/Typeee/releases/latest) · [Try it in your browser](https://typeee.com/#demo) · [Privacy](https://typeee.com/privacy.html) · [Report an issue](https://github.com/wozi-io/Typeee/issues)

[![Typeee corrects a hurried message in place, from left to right. It fixes the spelling and grammar, adds a missing word and keeps “u” and “lol”. A second double-tap restores the original.](docs/fix-and-undo.gif)](https://typeee.com/#demo)

## Get started

You'll need an **Apple silicon Mac running macOS 26 or later**. Typeee is free and [open source](LICENSE). You don't need a Typeee account.

1. Download the `.dmg` from the [latest release](https://github.com/wozi-io/Typeee/releases/latest). Open it, drag Typeee to Applications and launch it.
2. Allow Accessibility access so Typeee can read and edit the focused field. If macOS also asks for Input Monitoring, allow it so the shortcut works. Choose a proofreading model and try the shortcut on the practice text.
3. In your editor, select a passage or leave the cursor in the field to check the whole draft. Double-tap **Right Shift**. Keep writing to accept the changes. To undo, double-tap again or click **Undo** within five seconds.

Coming from Typeee 1? Version 2 starts with fresh settings, so choose your provider and enter any key again. Your Typeee 1 settings stay on your Mac.

Typeee lives in the menu bar. Open **Settings** to change the shortcut, add names to your personal dictionary or tell the model how you like to write.

## Where does my text go?

- **On your Mac** · New installs on Macs with Apple silicon and 16 GB of memory, including the 2026 MacBook Air, start with **Local Model**, which downloads and runs an open-weight [Qwen3.5 model via llama.cpp](docs/local-models.md) (not built into Typeee or owned by us). Pick **Qwen3.5 2B** (1.3 GB, faster — recommended on base chips) or **Qwen3.5 4B** (2.7 GB, higher quality — recommended on Pro, Max and Ultra chips, and selectable on any 16 GB+ Apple silicon Mac). It needs no API key or account and works offline after the one-time download. You can also choose [Apple Foundation Models](docs/apple-foundation-models.md), which is built into macOS, or connect a local OpenAI-compatible server.
- **With your own provider** · Connect OpenAI, OpenRouter, Amazon Bedrock or an OpenAI-compatible endpoint, or use your signed-in [Codex CLI or Claude Code](docs/guide.md#codex-cli-and-claude-code). Your provider's fees and data policies apply.

No Typeee server handles your writing. You can check up to 4,000 characters at a time in fields that support macOS Accessibility. Typeee skips recognized terminals and password fields. Replacements use plain text and can remove formatting. [See editing limits and privacy details](docs/guide.md#privacy-and-editing-limits).

## Build from source

With Xcode and Swift 6.2 or later, run these commands from the repository root.

```sh
bash scripts/build-local.sh debug --no-diagnostics
open .build/Typeee.app
```

This builds a separate local copy without the [development log](docs/guide.md#local-activity-log), which otherwise records original and corrected text.

[Design principles](docs/design.md) · [Setup and troubleshooting](docs/guide.md#set-up-typeee) · [Run tests](docs/guide.md#local-verification) · [Release guide](docs/distribution.md)
