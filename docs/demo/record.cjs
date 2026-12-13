// Optional export tool. No Node dependencies are needed to play the HTML.
const { chromium } = require("playwright-core");
const { execFileSync } = require("node:child_process");
const { mkdirSync, mkdtempSync, rmSync } = require("node:fs");
const { join } = require("node:path");
const { pathToFileURL } = require("node:url");

const fps = 60;
const output = join(__dirname, "..", "..", ".build", "demo");
mkdirSync(output, { recursive: true });
const frames = mkdtempSync(join(output, "frames-"));

async function capture() {
  const browser = await chromium.launch({ channel: "chrome" });
  try {
    const page = await browser.newPage({ viewport: { width: 1920, height: 1080 } });
    await page.goto(pathToFileURL(join(__dirname, "index.html")) + "?capture");
    await page.waitForFunction(() => !!window.demo);
    const duration = await page.evaluate(() => window.demo.duration);
    for (let i = 0; i < fps * duration / 1000; i++) {
      await page.evaluate(time => window.demo.render(time), i * 1000 / fps);
      await page.screenshot({ path: join(frames, i + ".png") });
    }
  } finally {
    await browser.close();
  }
}

function encode() {
  const run = (...args) => execFileSync("ffmpeg", [
    "-hide_banner", "-loglevel", "error", "-y", "-framerate", fps, "-i", join(frames, "%d.png"), ...args
  ], { stdio: "inherit" });
  run("-c:v", "libx264", "-crf", "16", "-preset", "medium", "-pix_fmt", "yuv420p",
      "-movflags", "+faststart", join(output, "fix-and-undo.mp4"));
  // GIF frames last a whole number of hundredths of a second, so 25 fps plays evenly.
  const filter = "fps=25,scale=1280:-2:flags=lanczos";
  // Quantize from the lossless frames. A fixed palette keeps the meadow still.
  const palette = join(frames, "palette.png");
  run("-vf", filter + ",palettegen", "-frames:v", "1", "-update", "1", palette);
  run("-i", palette, "-filter_complex", "[0:v]" + filter +
      "[small];[small][1:v]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle",
      "-loop", "0", join(output, "fix-and-undo.gif"));
}

capture().then(encode).finally(() => rmSync(frames, { recursive: true, force: true }));
