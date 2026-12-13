# Typeee for Mac

[![Fix typos in two taps](https://typeee.com/assets/share.png)](https://typeee.com/)

<!-- Put the 15-second fix-and-undo clip here once it's recorded. -->

Double-tap **Right Shift** and Typeee fixes the spelling and grammar in the field where you're writing. Double-tap again while **Fixed** is showing to get your original text back.

[Try it in your browser](https://typeee.com/#demo) · [Privacy](https://typeee.com/privacy.html) · [Send feedback](https://github.com/wozi-io/Typeee/issues)

- **It works where you write.** Select a passage, or leave the selection empty to check the whole field, up to 4,000 characters. Typeee runs in the menu bar and needs an app with a standard editable text field. It skips password fields and the terminals it recognizes.
- **You choose where the text goes.** Proofread on your Mac with Apple Foundation Models, or connect Codex CLI, Claude Code, OpenAI, OpenRouter, Amazon Bedrock or an OpenAI-compatible server. There's no Typeee server in between.
- **It's free and open source.** You don't need a Typeee account. Your AI provider may charge for usage.

## Get Typeee

You'll need an Apple silicon Mac with macOS 26 or later. Download the newest `.dmg` from [Releases](https://github.com/wozi-io/Typeee/releases). Its name includes the version, such as `Typeee-2.0.0.dmg`. If there isn't one yet, choose **Watch → Custom → Releases** on this page and GitHub will tell you when it's out. You can also [build it yourself](#run-locally).

See the [2.0.0 release notes](docs/releases/2.0.0.html) for what it does and how to set it up.

## Run locally

Use an Apple silicon Mac with Xcode and Swift 6.2 or later. Run these commands from the repository root.

```sh
bash scripts/build-local.sh
open .build/Typeee.app
```

The local app has its own bundle ID, `io.wozi.typeee-mac.local`. It leaves an existing Typeee installation and its Keychain entries alone. Quit the running development copy before rebuilding it. The default ad-hoc signature can change with each build, which can invalidate the old permission entry. If you have an Apple Development identity, set `TYPEEE_LOCAL_SIGN_IDENTITY` to that same identity on each build to keep the signing identity consistent.

1. Open System Settings from the welcome screen and allow Typeee to access other apps. Setup checks once a second and when you return. Click the refresh arrow to check immediately. If access is already on, choose Relaunch Typeee. If the entry is stale after a rebuild, use Show in Finder to locate this copy. Remove the old Typeee entry in System Settings, drag the current app into the list, and enable it. On versions that offer per-app access, allow the apps you write in.
2. Choose **Apple Foundation Models** to proofread on this Mac without a key, server address or model ID. On macOS 26, enable Apple Intelligence in System Settings. On macOS 27, it's included automatically on eligible Macs.

   If the model isn't ready, match Siri's language to your Mac's primary language, including the regional variant. You can leave **Region** unchanged. See [how to check the languages, finish the download and retest](docs/apple-foundation-models.md).

   To use an existing developer account, choose **Codex CLI** or **Claude Code**. [Sign in through the installed CLI](#codex-cli-and-claude-code). Typeee won't ask for an API key.

   For OpenAI, OpenRouter, Amazon Bedrock or another OpenAI-compatible server, enter your key and an available model ID. For Bedrock, enter the region. Use a short-term key where possible. Long-term keys expire on the date chosen in AWS and should have only the permissions the model requires. If another tool renews your short-term key in a file, such as Raycast's `providers.yaml`, open the menu beside **API key** and choose **Read from a File…**. Typeee reads the newest key for your region each time and never changes or copies the file. A local server on `localhost`, `127.0.0.1` or `::1` may use HTTP and omit the key.
3. **Test** proofreads a short sample and shows how long the full reply took. **Connect** saves the provider and any required key. To switch later, open **Settings → AI provider**. Click the practice text and double-tap **Right Shift**. You can change the shortcut later in Settings.

Select part of a field to limit the fix to that selection. With no selection, Typeee attempts the whole editable field. The limit is 4,000 characters.

### Checking response time

**Fast** means the sample took up to 1.5 seconds, **Moderate** means over 1.5 through 3 seconds, and **Slow** means over 3 seconds. These labels use Typeee's short-message targets as a guide. The timer includes CLI startup and stops when the full reply arrives. Streaming providers can start editing sooner, and longer passages can take more time.

Use **Test Again** to check a slow result, or change the model or provider and test it. Each test sends one sample. Changing the settings or closing the form clears the result. Typeee keeps no test history.

## Codex CLI and Claude Code

Install [Codex CLI](https://developers.openai.com/codex/cli/) or [Claude Code](https://code.claude.com/docs/en/setup). If you haven't already signed in, run `codex login` or `claude auth login` in Terminal. Under **Settings → AI provider**, choose the corresponding CLI. Check the **Command** path before testing. Typeee asks your login shell for its `PATH`, so a CLI that runs in Terminal is found wherever it's installed, including through nvm or a custom npm prefix. If the shell doesn't answer within five seconds, Typeee checks common install folders such as `~/.local/bin`, `~/.claude/local` and `/opt/homebrew/bin`.

Leave **Model** at **CLI default**, pick a suggestion, or type a model ID. Typeee reads the catalog bundled with Codex when available and offers [Claude Code aliases](https://code.claude.com/docs/en/model-config#model-aliases). These suggestions can include models your account can't use. **Test** sends a sample with the selected settings. Choose **Connect** to save them.

Each fix runs a fresh command in an empty directory. Typeee uses Codex's read-only sandbox with user configuration disabled, or Claude Code's safe mode with built-in tools disabled. The default model may differ from your customized Terminal session. Sign-in, usage limits and billing belong to the CLI account. Update the CLI if it reports unsupported options.

## Settings

Open **Settings** from the menu bar to change the double-tap shortcut or turn on **Open at login**. Choose **Writing style** to edit your instructions, reset them or read the full prompt.

Choose **Check for Updates…** from the Typeee menu bar icon. Local builds open GitHub Releases. In distribution builds, **Settings → About & Updates** lets you turn automatic checks on or off.

For troubleshooting, choose **Settings → Debug Log**. You can [save a local log](#local-activity-log), copy its path or delete it.

In **Personal dictionary**, edit one spelling per line. Use ⌘F to find a word and ⌘G or ⇧⌘G to move between matches. **Copy All** copies the full list. To merge a list, choose **Paste…** or **Paste Words…**, paste with ⌘V, then review the skipped lines. Choose **Add Words** and **Save** to keep the additions for this provider. ⌘Return confirms either step. **Clear All…** asks for confirmation before deleting saved words.

## Live corrections in the text field

The floating bubble shows **Fixing…** while words change directly in your editor. As the model responds, Typeee matches the corrected passage to the text that follows it, leaving the unfinished part in place. If the match is ambiguous, Typeee waits for more text. A short correction may appear all at once.

- **Apple Foundation Models** streams the correction on this Mac.
- **Codex CLI and Claude Code** return a complete correction. Typeee waits for the command to finish successfully and checks its answer before editing.
- **OpenAI, OpenRouter and compatible servers** can stream a single text response through Chat Completions. Typeee waits for the complete reply when your extra request options ask for multiple choices, non-text output, `audio` or `best_of`. A server may also send one ordinary JSON reply to a streaming request.
- **Amazon Bedrock** needs a model that supports streaming. The setup test uses `Converse` with `bedrock:InvokeModel`. Live corrections use `ConverseStream` with `bedrock:InvokeModelWithResponseStream`. Check [both AWS permissions](https://docs.aws.amazon.com/bedrock/latest/userguide/conversation-inference.html) if the sample works but a live fix fails.

Typeee sends at most one request per fix. If the provider rejects streaming, Typeee reports the error without retrying or switching models. When the whole reply arrives before a usable partial, Typeee may apply separate word changes in sequence after validation.

Typing, clicking in your editor or switching apps cancels the fix. After an interruption or a failed response, Typeee tries to restore the original passage and selection only if the same field still matches its last verified edit. If that check fails, review the field. **Copy Original** lets you recover the passage without overwriting newer typing.

Turn on **Show fix status only in menu bar** in Settings to hide the floating bubble. The menu bar icon shows progress, a checkmark for a fix or an equals sign for no changes. Double-tap your shortcut while the checkmark is visible to undo. If a fix fails, open the menu for details and available actions.

When **Fixed** appears, double-tap your shortcut again or click **Undo** to restore the entire passage in one step. Hovering over the bubble pauses the five-second timer. Your editor's own Undo command may step through individual changes.

When enabled, the [local activity log](#local-activity-log) records `First inline correction verified` and `firstPreviewMs` for the first intermediate edit. Compare it with `Received correction` to see whether the field changed before the full reply arrived. Later intermediate edits show `Inline correction updated`. If the fix stops, look for `Restored original after interrupted correction` or `Editor changed during correction, original available`. The log omits partial text.

## Privacy and editing limits

With **Apple Foundation Models**, Typeee creates a fresh on-device session for each fix. The text, instructions and matching spelling hints stay on your Mac. After the system model downloads, proofreading works offline. If the model is unavailable or declines the request, Typeee stops. It never switches to a cloud provider automatically.

With **Codex CLI or Claude Code**, Typeee passes the text, instructions and matching spellings to the installed program through standard input. The CLI sends requests to its provider. Typeee requests a temporary session and leaves authentication to the CLI. The CLI's own diagnostics and the provider's retention policy still apply. Each CLI has a separate Typeee dictionary shared across its models and sign-ins.

When you choose a server, Typeee sends the target text, instructions and any matching spelling hints directly to that server. That provider's terms and account settings govern what it retains. OpenRouter supports requiring zero data retention through the account or individual request options. Keep credentials in the key field. Extra request options and your writing instructions are stored as ordinary settings.

Typeee saves settings, credentials in this Mac's Keychain and encrypted dictionary spellings for each provider endpoint. The [local activity log](#local-activity-log) saves original and corrected text when enabled. Logging is off by default in distributed builds. Local development builds with diagnostics enable it by default.

Distributed builds use Sparkle to check GitHub for updates automatically by default. GitHub can see request metadata such as your IP address and app version. System profiling is disabled. Sparkle keeps update settings and the last check time. Sparkle and macOS can write operational diagnostics to the system log.

The personal dictionary saves only starred spellings by default. A star right after a word, as in `Typeee*`, teaches the spelling and is removed, even if nothing else needs fixing. This works in any language, except for words written in Chinese, Japanese, Korean, Thai, Lao, Khmer or Burmese characters. The star stays if it closes `*some emphasis*` or if a footnote such as `*Terms apply` follows later in the text. A final correction such as `Try type today. *Typeee` can replace an unambiguous earlier word locally. Undo cancels a pending addition. Review, edit, delete or clear entries under Personal dictionary in Settings. Automatic learning is optional and off by default. With the dictionary disabled, star commands still work for the current fix without saving words or sending spelling hints.

Typeee checks the focused field, selection and text before sending a request and before each edit. It reads the field back after every change and checks the complete reply before finishing. If the editor cannot apply a complete correction, Typeee may offer **Copy Fix**. Changes use plain text, so styling, links and interactive mentions in the replaced range may be lost.

When AppKit reports no process ID for the active editor, Typeee asks Accessibility for the focused application. The process must match the original app and its bundle before Typeee reads a field.

Typeee can work in any app that exposes an editable text field, its text and a selection range that Typeee can set and verify. This includes editable combo boxes and custom controls that report they are editable. VS Code and Cursor support multiline selections and whole fields under the same rules.

Apps built with Electron, such as Slack, hide their text until another app asks for it. If Typeee can't read the field, it asks that app to turn on accessibility support and waits up to five seconds. Expect the first fix after opening such an app to take a few seconds longer. Support stays on until that app quits, and some apps may adapt their interface for screen readers.

Typeee skips macOS Secure Input, secure text controls and fields labeled as sensitive, such as passwords, PINs, verification codes and API keys. It checks field metadata before reading the text. An app that exposes an unlabeled secret as ordinary text can defeat this check.

Typeee uses **verified paste** in every external editor, including for live corrections and Undo. It selects the text through Accessibility, invokes **Edit → Paste** once and reads the field back before continuing. When the menu command is unavailable, Typeee can send Command-V directly to the same app if it can identify the correct key for the current keyboard layout. It never sends Return.

For each paste, Typeee temporarily places the changed text on the clipboard with transient and concealed markers. It restores the saved formats unless something newer was copied. Clipboard managers may ignore these markers. macOS can ask for clipboard access. If Typeee can't safely save the clipboard or prepare a paste, it stops and may offer **Copy Fix**. It never automatically replays an attempted edit.

| Context | Local behavior and reason |
| --- | --- |
| Terminal, iTerm, Ghostty, Warp, Termius and other known terminals | Blocked before focus lookup to avoid reading shell history or editing commands. |
| Embedded terminals | Checks Accessibility metadata on the field and its ancestors before reading. Terminal, shell, REPL and console indicators block editing. Unlabeled or localized panes may evade this check. |

## Local activity log

Choose **Settings → Debug Log → Save a debug log on this Mac** before reproducing a problem. The switch is off by default in stable and beta releases. Typeee remembers your choice across launches. Turning it off stops new entries and leaves the file available for analysis.

Use **Copy Path** to give a local tool the file location, or **Show in Finder** to reveal it. The menu bar icon also offers **Debug Log → Open Log**. **Delete Log…** clears the file. If logging is still on, the next event starts a new file.

| Build | File |
| --- | --- |
| Stable and beta | `~/Library/Logs/Typeee/activity.private.jsonl` |
| Local development with diagnostics | `~/Library/Logs/Typeee-Local/activity.private.jsonl` |

Each line is one JSON object. For evaluation, filter for `event == "fix"` with both `original` and `corrected`. The row includes the selected passage or full field you triggered, the suggestion, provider, model ID when applicable, outcome, duration in milliseconds and diagnostic steps. Review the suggestion before treating it as a reference answer.

Usage events such as startup, access checks, failed requests and cancellations carry no text pair. An Undo row links back to the correction through `fixID` without saving the text again. Ordinary typing, partial results and setup tests are excluded.

This owner-only **plain text** file stays on the Mac and grows until deleted. It is excluded from backup. Any sensitive details in the passage are saved as written. Typeee never uploads the log. Review the contents before sharing it or giving a tool access. Build with `bash scripts/build-local.sh release --no-diagnostics` to omit the logger. Run `swift test --no-parallel -Xswiftc -DTYPEEE_LOCAL_DIAGNOSTICS` to test it.

## Local verification

```sh
swift test --no-parallel -Xswiftc -warnings-as-errors
TYPEEE_RENDER_UI=1 swift test --filter VisualTests
TYPEEE_TEST_APPLE_MODEL=1 swift test --filter liveAppleProviderTest
TYPEEE_TEST_APPLE_STREAM=1 swift test --filter inlineAppleStreamingTiming
TYPEEE_TEST_CLI=1 swift test --no-parallel --filter liveCLIProviderTest
sh scripts/test-ax.sh
sh scripts/test-provider.sh
```

The tests use synthetic fixtures. Run the full suite with `--no-parallel`. The editor tests use the app's real deadlines and can time out when other suites compete for the main thread. Visual tests render offscreen windows, menu icons and the HUD into a temporary folder. The Accessibility smoke test uses a controlled text view. Cross-process checks run only when macOS permits the test runner to control the fixture. Both opt-in Apple tests require a [ready on-device model](docs/apple-foundation-models.md). The provider test checks repeated corrections with and without automatic learning. The streaming test uses a hidden text editor to measure the first change, validation and final application in milliseconds. It reports the write count and checks that Undo restores the original sample. The server provider test uses a private loopback server and Python 3's standard library. No cloud credentials are needed.

The optional CLI test sends a synthetic sentence through each signed-in CLI and counts toward account usage. The regular suite uses temporary stand-in commands and requires no sign-in.

## Before release

For builds offering Claude Code, review Anthropic's [conditions for running Claude Code in a product](https://code.claude.com/docs/en/legal-and-compliance#can-customers-offer-claude-code-in-their-products). Typeee runs the user's unmodified installation and never handles its login tokens.

See the [release guide](docs/distribution.md) for the isolated DMG rehearsal, Developer ID signing, Apple notarization and Sparkle updates. Local previews stay separate from the release app. Before public distribution, verify a clean install, review privacy requirements and complete the editor, live provider, quality and latency [acceptance checks](docs/mvp-requirements.md).

[MIT license](LICENSE)

