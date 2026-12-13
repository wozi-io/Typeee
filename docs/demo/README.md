# Fix and undo in 15 seconds

[MP4 for sharing](fix-and-undo.mp4) · [Looping GIF for the README](fix-and-undo.gif)

Open [index.html](index.html) locally to play the same sequence. The example uses a scripted draft, so it works offline and never reads the keyboard or contacts a provider. The red underline marks the one word a spell checker would catch, and green marks every change. Playback starts paused when the viewer prefers reduced motion.

## Reuse on the site

Copy `index.html`, `demo.css`, `demo.js` and `assets/` together. The player scales to its container. Keep the Nunito license with the font. For example, if you put those files in `/demo/` on the site, embed the player like this.

```html
<iframe src="/demo/" title="Fix and undo with Right Shift in Typeee"
        loading="lazy" style="width:100%;aspect-ratio:16/9;border:0"></iframe>
```

For a video player, use the MP4 with `controls muted playsinline`. The MP4 and GIF contain the same silent demo. Neither file is required by the HTML player.

## Reproduce the recording

The draft, window and key copy the English demo on typeee.com at about twice the size, including how the correction streams in. The lines sit closer together so the text stays readable in a small player. If that demo changes, update `draft` in `demo.js` and the sizes in `demo.css`, then record again. The three HUD tiles come from [the app's resources](../../Resources/). On macOS, re-export them after a change with `swift docs/demo/faces.swift`. The scan, blink, color wave and transitions follow [HUDFace.swift](../../Sources/Typeee/HUDFace.swift) and [HUD.swift](../../Sources/Typeee/HUD.swift). The bubble stays centered and grows from the middle, as it does in the app and on typeee.com. The second pair of taps finishes 4.5 seconds after **Fixed** appears, within the [five-second undo window](../../Sources/Typeee/FixController.swift).

With Chrome, Node.js and FFmpeg installed, run from the repository root.

```sh
npm install --no-save --prefix .build/demo playwright-core@1.66.0
NODE_PATH="$PWD/.build/demo/node_modules" node docs/demo/record.cjs
```

The recorder steps through the HTML timeline at 60 fps. Review the exports in `.build/demo/` before copying them into this directory. Open `index.html?capture` and call `window.demo.render(6000)` in the browser console to check a particular frame in milliseconds.
