# Typeee setup and troubleshooting

[Back to Typeee](../README.md) · [Download for Mac](https://github.com/wozi-io/Typeee/releases/latest) · [Report an issue](https://github.com/wozi-io/Typeee/issues)

## Run locally

To develop Typeee on an Apple silicon Mac, install Xcode and Swift 6.2 or later. The following commands build a copy with diagnostics enabled. It saves original and corrected text in a [local activity log](#local-activity-log). Use `bash scripts/build-local.sh debug --no-diagnostics` to omit the log.

```sh
bash scripts/build-local.sh
open .build/Typeee.app
```

The app doesn't include a local model or its runtime. Setup downloads both. The local app has its own bundle ID, `io.wozi.typeee-mac.local`. It leaves an existing Typeee installation and its Keychain entries alone. Quit the running development copy before rebuilding it. The default ad-hoc signature can change with each build, which can invalidate the old permission entry. If you have an Apple Development identity, set `TYPEEE_LOCAL_SIGN_IDENTITY` to that same identity on each build to keep the signing identity consistent.

## Set up Typeee

1. Open System Settings from the welcome screen and allow Typeee to access other apps. Setup checks once a second and continues by itself when access works. If access is already on but nothing happens, click **?** and choose **Relaunch Typeee**. If the entry is stale after a rebuild, use **Show in Finder** to locate this copy. Remove the old Typeee entry in System Settings, drag the current app into the list, and enable it. On versions that offer per-app access, allow the apps you write in. Set each one to **At Any Time**. In an app Typeee isn't allowed to control, a double-tap shows **Allow in Settings**. If macOS withholds the shortcut, setup then asks for **Input Monitoring**. Turn on Typeee there and choose **Quit & Reopen** if macOS asks.
2. Choose your AI provider. On a Mac with Apple silicon and 16 GB of memory or more, such as the 2026 MacBook Air, **Local Model** is already selected. Neither the model nor its runtime is built into Typeee: you choose an open-weight **Qwen3.5** model (**Qwen3.5 4B**, 2.7 GB, higher quality and recommended by default on all 16 GB+ Apple silicon Macs; or **Qwen3.5 2B**, 1.3 GB, faster with lower memory usage) and click **Download** to fetch the model and the 11 MB llama.cpp runtime once. Typeee verifies both files by SHA-256, starts the model, and runs the test by itself. When the sample comes back, click **Continue**. You can switch between 4B and 2B anytime in **Settings → AI provider**. See [local models](local-models.md).

   On other Macs, **Apple Foundation Models** is selected if your Mac can run it. It proofreads on this Mac without a key, server address or model ID. On macOS 26, enable Apple Intelligence in System Settings. On macOS 27, it's included automatically on eligible Macs.

   If the model isn't ready, match Siri's language to your Mac's primary language, including the regional variant. You can leave **Region** unchanged. See [how to check the languages, finish the download and retest](apple-foundation-models.md).

   To use an existing developer account, choose **Codex CLI** or **Claude Code**. [Sign in through the installed CLI](#codex-cli-and-claude-code). Typeee won't ask for an API key.

   For OpenAI, OpenRouter, Amazon Bedrock or another OpenAI-compatible server, enter your key and an available model ID. For Bedrock, enter the region. Use a short-term key where possible. Long-term keys expire on the date chosen in AWS and should have only the permissions the model requires. If another tool renews your short-term key in a file, such as Raycast's `providers.yaml`, open the menu beside **API key** and choose **Read from a File…**. Typeee reads the newest key for your region each time and never changes or copies the file. A local server on `localhost`, `127.0.0.1` or `::1` may use HTTP and omit the key.
3. **Test** proofreads a short sample and shows how long the full reply took. **Continue** saves the provider and any required key. Then double-tap **Right Shift** to fix the practice sentence. To try another provider first, click **Change Provider**. You can change the provider and the shortcut later in Settings.

Typeee 2 keeps its own settings and Keychain entries. If you used Typeee 1, choose your provider and enter your key again. Typeee 1's settings stay on your Mac unchanged.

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

In **Personal dictionary**, edit one spelling per line. Use ⌘F to find a word and ⌘G or ⇧⌘G to move between matches. **Copy All** copies the full list. To merge a list, choose **Paste…** or **Paste Words…**, paste with ⌘V, then review the skipped lines. Choose **Add Words** and **Save** to keep the additions. Every AI provider uses the same dictionary. ⌘Return confirms either step. **Clear All…** asks for confirmation before deleting saved words.

## Live corrections in the text field

The floating bubble shows **Fixing…** while words change directly in your editor. As the model responds, Typeee matches the corrected passage to the text that follows it, leaving the unfinished part in place. If the match is ambiguous, Typeee waits for more text. A short correction may appear all at once.

- **Local Model** streams the correction from an open-weight Qwen3.5 model running on this Mac via llama.cpp.
- **Apple Foundation Models** streams the correction on this Mac.
- **Codex CLI and Claude Code** return a complete correction. Typeee waits for the command to finish successfully and checks its answer before editing.
- **OpenAI, OpenRouter and compatible servers** can stream a single text response through Chat Completions. Typeee waits for the complete reply when your extra request options ask for multiple choices, non-text output, `audio` or `best_of`. A server may also send one ordinary JSON reply to a streaming request.
- **Amazon Bedrock** needs a model that supports streaming. The setup test uses `Converse` with `bedrock:InvokeModel`. Live corrections use `ConverseStream` with `bedrock:InvokeModelWithResponseStream`. Check [both AWS permissions](https://docs.aws.amazon.com/bedrock/latest/userguide/conversation-inference.html) if the sample works but a live fix fails.

Typeee sends at most one request per fix. If the provider rejects streaming, Typeee reports the error without retrying or switching models. When the whole reply arrives before a usable partial, Typeee may apply separate word changes in sequence after validation.

Typing, clicking in your editor or switching apps cancels the fix. After an interruption or a failed response, Typeee tries to restore the original passage and selection only if the same field still matches its last verified edit. If that check fails, review the field. **Copy Original** lets you recover the passage without overwriting newer typing.

Turn on **Show fix status only in menu bar** in Settings to hide the floating bubble. The menu bar icon shows progress, a checkmark for a fix or an equals sign for no changes. Double-tap your shortcut while the checkmark is visible to undo. If a fix fails, open the menu for details and available actions.

When **Fixed** appears, double-tap your shortcut again or click **Undo** to restore the entire passage in one step. Hovering over the bubble pauses the five-second timer. If the bubble covers something, drag it up or down. Typeee remembers the position. Your editor's own Undo command may step through individual changes.

When enabled, the [local activity log](#local-activity-log) records `First inline correction verified` and `firstPreviewMs` for the first intermediate edit. Compare it with `Received correction` to see whether the field changed before the full reply arrived. Later intermediate edits show `Inline correction updated`. If the fix stops, look for `Restored original after interrupted correction` or `Editor changed during correction, original available`. The log omits partial text.

## Privacy and editing limits

Typeee never asks you to create a Typeee account or share your email address with us. Our [privacy principle](privacy.md) explains what we keep out of Typeee's systems.

With **Local Model**, the text, instructions and matching spelling hints go to a local llama.cpp server running an open-weight Qwen3.5 model on this Mac. It listens only on the loopback address, requires a key that changes on every launch, keeps no logs and never connects to the internet. The one-time download comes from GitHub (llama.cpp) and Hugging Face (Qwen3.5). They see a request for the downloaded files, never any text. If the model can't run, Typeee stops. It never switches to a cloud provider automatically.

With **Apple Foundation Models**, Typeee creates a fresh on-device session for each fix. The text, instructions and matching spelling hints stay on your Mac. After the system model downloads, proofreading works offline. If the model is unavailable or declines the request, Typeee stops. It never switches to a cloud provider automatically.

With **Codex CLI or Claude Code**, Typeee passes the text, instructions and matching spellings to the installed program through standard input. The CLI sends requests to its provider. Typeee requests a temporary session and leaves authentication to the CLI. The CLI's own diagnostics and the provider's retention policy still apply.

When you choose a server, Typeee sends the target text, instructions and any matching spelling hints directly to that server. That provider's terms and account settings govern what it retains. OpenRouter supports requiring zero data retention through the account or individual request options. Keep credentials in the key field. Extra request options and your writing instructions are stored as ordinary settings.

Typeee saves settings, credentials in this Mac's Keychain and one encrypted dictionary. Matching spellings go to whichever AI provider you're using, including words you saved with a different one. The [local activity log](#local-activity-log) saves original and corrected text when enabled. Logging is off by default in distributed builds. Local development builds with diagnostics enable it by default.

Distributed builds use Sparkle to check GitHub for updates automatically by default. GitHub can see request metadata such as your IP address and app version. System profiling is disabled. Sparkle keeps update settings and the last check time. Sparkle and macOS can write operational diagnostics to the system log.

The personal dictionary saves only starred spellings by default. A star right after a word, as in `Typeee*`, teaches the spelling and is removed, even if nothing else needs fixing. This works in any language, except for words written in Chinese, Japanese, Korean, Thai, Lao, Khmer or Burmese characters. The star stays if it closes `*some emphasis*` or if a footnote such as `*Terms apply` follows later in the text. A final correction such as `Try type today. *Typeee` can replace an unambiguous earlier word locally. Undo cancels a pending addition. Review, edit, delete or clear entries under Personal dictionary in Settings. Automatic learning is optional and off by default. With the dictionary disabled, star commands still work for the current fix without saving words or sending spelling hints.

Typeee checks the focused field, selection and text before sending a request and before each edit. It reads the field back after every change and checks the complete reply before finishing. If the editor cannot apply a complete correction, Typeee may offer **Copy Fix**. Changes use plain text, so styling, links and interactive mentions in the replaced range may be lost. Typeee never pastes over an attachment, such as an image, a table or a tag. It writes the text around it, and it turns away a reply that drops or adds one.

When AppKit reports no process ID for the active editor, Typeee asks Accessibility for the focused application. The process must match the original app and its bundle before Typeee reads a field.

Typeee can work in any app that exposes an editable text field, its text and a selection range that Typeee can set and verify. This includes editable combo boxes and custom controls that report they are editable. VS Code and Cursor support multiline selections and whole fields under the same rules.

Apps built with Electron, such as Slack, hide their text until another app asks for it. If Typeee can't read the field, it asks that app to turn on accessibility support and waits up to five seconds. Expect the first fix after opening such an app to take a few seconds longer. Support stays on until that app quits, and some apps may adapt their interface for screen readers.

Some editors expose only the first 10,000 bytes of a long field. Typeee checks the full text locally so it can verify that everything outside your selection stays intact. When you select text, Typeee sends just that passage for correction. If Typeee can't read the full field reliably, it stops.

Notes leaves collapsed sections out of the text it reports to other apps, and it can show Math Notes results differently from what's stored. Typeee then reads the note's stored text, so it lines up with your selection. It won't fix a whole note that has a collapsed section, or a selection that includes one or a calculation, because a paste there would overwrite text you can't see. Select the text you can see, then double-tap again. With nothing selected, Typeee can miss a calculation that Notes shows at the same length as what's stored, so select around calculations. While it fixes a note, Typeee rechecks only the note's length and the text around each change, not the whole note, and it pastes whole words, because Notes' Smart Copy/Paste can add a space next to part of a word.

Typeee skips macOS Secure Input, secure text controls and fields labeled as sensitive, such as passwords, PINs, verification codes and API keys. It checks field metadata before reading the text. An app that exposes an unlabeled secret as ordinary text can defeat this check.

Typeee uses **verified paste** in every external editor, including for live corrections and Undo. It selects the text through Accessibility, invokes the app's Paste command once and reads the field back before continuing. Typeee finds that command by its Command-V shortcut, so it works in any language, and it never uses Paste and Match Style. If the Edit menu has no Command-V, or Paste has another shortcut, Typeee doesn't paste. When the menu command is unavailable, Typeee can send Command-V directly to the same app if it can identify the correct key for the current keyboard layout. It never sends Return.

For each paste, Typeee temporarily places the changed text on the clipboard with transient, concealed and auto-generated markers, and names itself as the source. It restores the saved formats unless something newer was copied. Clipboard managers may ignore these markers. macOS can ask for clipboard access. If Typeee can't safely save the clipboard or prepare a paste, it stops and may offer **Copy Fix**. It never automatically replays an attempted edit.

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

Each line is one JSON object. For evaluation, filter for `event == "fix"` with both `original` and `corrected`. The row includes the selected passage or full field you triggered, the suggestion, the bundle ID of the app you fixed in (`app`), provider, model ID when applicable, outcome, duration in milliseconds and diagnostic steps. Review the suggestion before treating it as a reference answer.

The outcome is `applied`, `unchanged`, `rejected` when a response check turned the suggestion away, `failed` when nothing reached the field, `unconfirmed` when Typeee couldn't tell whether the edit landed, `cancelled` or `restored`. The steps name the check behind a rejection, such as `guard=tokens` for a changed link, @mention or number. They also show how many dictionary hints were sent (`hints=`), and where saving the clipboard stopped before a paste (`stage=`), with the pasteboard type involved but never its contents. Each startup line records the macOS and Typeee versions.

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
sh scripts/test-notes.sh
sh scripts/test-provider.sh
```

The tests use synthetic fixtures. Run the full suite with `--no-parallel`. The editor tests use the app's real deadlines and can time out when other suites compete for the main thread. Visual tests render offscreen windows, menu icons and the HUD into a temporary folder. The Accessibility smoke test uses a controlled text view. Cross-process checks run only when macOS permits the test runner to control the fixture. The Notes check is a live test against Apple Notes. It makes two throwaway notes in a folder of its own and runs Typeee's reading and writing code on them, around an image attachment and a collapsed section and next to Math Notes calculations. Then it deletes them, and Notes keeps them in Recently Deleted. If your default Notes account is iCloud, the notes sync while the test runs. Unlock the screen first. The first run asks you to allow TypeeeNotesProbe under Accessibility and to let it control Notes. Set `TYPEEE_LOCAL_SIGN_IDENTITY` to keep that permission across rebuilds. The test writes through Accessibility without the clipboard. `--paste` uses Typeee's real paste instead, saving and restoring the clipboard around each write, and `--whole` rechecks the whole note on every read, as Typeee did before, for comparison. It also checks through AppleScript that Notes saved a fix, and that one Notes Undo takes it back. `sh scripts/test-notes.sh --apps` prints how each running app answers Accessibility requests, as status codes only, which shows what macOS 27.3 returns for an app outside the grant. Both opt-in Apple tests require a [ready on-device model](apple-foundation-models.md). The provider test checks repeated corrections with and without automatic learning. The streaming test uses a hidden text editor to measure the first change, validation and final application in milliseconds. It reports the write count and checks that Undo restores the original sample. The server provider test uses a private loopback server and Python 3's standard library. No cloud credentials are needed.

The optional CLI test sends a synthetic sentence through each signed-in CLI and counts toward account usage. The regular suite uses temporary stand-in commands and requires no sign-in.

## Before release

For builds offering Claude Code, review Anthropic's [conditions for running Claude Code in a product](https://code.claude.com/docs/en/legal-and-compliance#can-customers-offer-claude-code-in-their-products). Typeee runs the user's unmodified installation and never handles its login tokens.

See the [release guide](distribution.md) for the isolated DMG rehearsal, Developer ID signing, Apple notarization and Sparkle updates. Local previews stay separate from the release app. Before public distribution, verify a clean install, review privacy requirements and complete the editor, live provider, quality and latency acceptance checks.

[MIT license](../LICENSE)
