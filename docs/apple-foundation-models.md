# Proofread on your Mac with Apple Foundation Models

The model is built into macOS. Typeee talks to it through Apple's FoundationModels framework, so you don't install a model, a server or any other software, and you don't need an account. It proofreads in [the languages Apple Intelligence supports](https://support.apple.com/121115). That list depends on your macOS version.

In Typeee, open **Settings → AI provider** and choose **Apple Foundation Models**. During first-time setup, it's already selected if your Mac can run it. You don't need an API key.

Click **Test**. Typeee uses the sample "I recieved teh message." When you see "I received the message." and the elapsed time, click **Connect**, or **Continue** during setup. Until you connect, your previous provider stays active for regular fixes.

## If Typeee says the model isn't ready

Click **Setup Help** under **Apple Foundation Models**, or **?** during setup, for offline instructions. Check the language first. Two settings can both say English and still use different variants.

1. Open **System Settings → General → Language & Region**. Note the first language under **Preferred Languages**, including the variant in parentheses. Leave **Region** as it is.
2. Open **System Settings → Siri**. On macOS 26, the pane is called **Apple Intelligence & Siri**. Typeee's **Siri Settings…** link opens this pane.
3. Set **Language** in Siri to match the Mac's primary language. Changing **Voice** alone won't do this. If macOS also changes the voice, you can reselect your preferred voice.
4. Return to Typeee. Click **Check Again**, or **Test** if the model is ready. Once the sample succeeds, click **Connect**, or **Continue** during setup.

For example, on a Mac using **English (US)** with Siri set to **English (Singapore)**, choosing **English (United States)** for Siri made the model available. The Mac's region stayed Singapore and Siri stayed off on macOS 27. Use the variant that matches your own Mac.

## If the languages already match

- **The model is still preparing.** Connect the Mac to power and Wi-Fi, check free storage, and give macOS time to download the model. Then try **Check Again**. Typeee can't show download progress.
- **Apple Intelligence is off.** On macOS 26, enable it under **Apple Intelligence & Siri**. On eligible Macs with macOS 27, Apple Intelligence is included automatically.
- **This Mac or language isn't supported.** Check [Apple's hardware, software, language and region requirements](https://support.apple.com/121115).

## If the sample works but a fix fails

- **Apple Intelligence doesn't support this language.** The model only proofreads languages on [Apple's list](https://support.apple.com/121115). For other languages, choose a different provider.
- **The request timed out or the text is too long.** Select a shorter passage and try again. Long custom instructions also use part of the model's context.
- **Typeee offers Copy Fix.** If the model collapses a line break or blank line, Typeee restores the original spacing when the surrounding words identify where it belongs. If the location is ambiguous or the model changes an emoji, Typeee leaves the correction for you to review. For access issues, see the [Accessibility setup steps](guide.md#set-up-typeee).

After the model downloads, proofreading works offline. Each fix starts a fresh session. If the model becomes unavailable, Typeee leaves the text alone and never switches to a cloud provider automatically.
