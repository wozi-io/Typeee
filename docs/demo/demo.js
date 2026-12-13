// One clock drives both the browser loop and the frame-by-frame recording.
const get = id => document.getElementById(id);
const duration = 15000;
const fixing = 2800;
// The reply starts after a short wait, then streams in, as in the demo on typeee.com.
const reply = fixing + 600;
const streamTime = 1100;
const fixed = reply + streamTime;
const restored = 9000;
// The first English sample on typeee.com. [before|after] is a change and ~ marks a misspelling.
const draft = "[hey maya|Hey Maya,] can u [|send ]the [photos i|photos? I] only [~recieved|received] [one|one.]\n"
  + "[the|The] lake ones u showed me [was|were] [amazing|amazing.]\n"
  + "[lets|Let’s] go [their|there] again soon [lol|lol.]";
const typedLast = 15; // Characters of the original still to type when the loop starts.
const clamp = x => Math.max(0, Math.min(1, x));
const easeOut = x => 1 - (1 - clamp(x)) ** 4;
const mix = (a, b, t) => a + (b - a) * t;

const faces = ["FaceFixing", "FaceFixed", "FaceNeutral"].map(name => {
  const image = new Image();
  image.src = "assets/" + name + ".png";
  return image;
});
const context = document.querySelector("canvas").getContext("2d");
context.scale(8, 8);
context.imageSmoothingQuality = "high";

// HUDFace.swift uses a 32-point tile. Move the eyes and mouth independently,
// leaving the tile and cursor still, including while the panel changes width.
function drawFace(state, elapsed) {
  const ctx = context;
  const art = faces[state];
  ctx.clearRect(0, 0, 32, 32);
  ctx.drawImage(art, 0, 0, 32, 32);
  const settle = clamp(elapsed / 250);
  if (state && settle === 1) return;
  ctx.fillStyle = "white";
  if (state && settle >= .32) {
    ctx.fillRect(7, 17, 16, 9);
    const s = .7 + .3 * easeOut((settle - .32) / .68);
    ctx.drawImage(art, 7 * 8, 17 * 8, 16 * 8, 9 * 8, 15 - 8 * s, 21.5 - 4.5 * s, 16 * s, 9 * s);
    return;
  }

  const p = (elapsed % 1400) / 1400;
  let gaze = 0, mouth = 16.46, radius = 1.54;
  if (!state) {
    const first = easeOut((p - .08) / .09);
    const second = easeOut((p - .28) / .09);
    const third = easeOut((p - .48) / .09);
    const reset = (1 - Math.cos(Math.PI * clamp((p - .74) / .16))) / 2;
    const head = (-22 + 16 * (first + second + third) - 48 * reset) * 32 / 912;
    gaze = head + (-50 + 36 * first + 38 * (second + third) - 112 * reset) * 32 / 912;
    mouth += head;
    for (const [beat, strength] of [[.15, .45], [.35, .25], [.55, .55]]) {
      const t = (p - beat) / (p < beat ? .07 : .1);
      radius += 1.54 * strength * Math.max(0, 1 - t * t);
    }
    ctx.globalAlpha = clamp(Math.min((p - .58) / .03, (.73 - p) / .03));
    ctx.fillRect(24, 4, 3.5, 24.5);
    ctx.globalAlpha = 1;
  } else {
    radius *= 1 - settle;
  }

  ctx.fillRect(4, 6, 20, 20);
  ctx.fillStyle = ctx.strokeStyle = "#0c0c0c";
  if (state || (p >= .77 && p < .86)) {
    ctx.lineCap = "round";
    ctx.lineWidth = 1.54;
    for (const x of [9.55 + gaze, 16.14 + gaze]) {
      ctx.beginPath();
      ctx.moveTo(x - 1.9, 11.1);
      ctx.bezierCurveTo(x - 1, 13.2, x + 1, 13.2, x + 1.9, 11.1);
      ctx.stroke();
    }
  } else {
    ctx.drawImage(art, 6 * 8, 6 * 8, 15 * 8, 10 * 8, 6 + gaze, 6, 15, 10);
  }
  ctx.beginPath();
  ctx.arc(mouth, 21.75, radius, 0, 2 * Math.PI);
  ctx.fill();
}

const letters = [..."Fixing…"].map(letter => {
  const span = document.createElement("span");
  span.textContent = letter;
  get("working").append(span);
  return span;
});

function wave(elapsed) {
  const base = [0, 0, 0, .58], blue = [54, 99, 242, 1], full = [0, 0, 0, .85];
  const blend = (a, b, t) => a.map((v, i) => mix(v, b[i], t));
  letters.forEach((letter, index) => {
    const p = ((elapsed % 1400) - index * 90) / 1400;
    const color = p < .08 || p >= .48 ? base :
      p < .17 ? blend(base, blue, (p - .08) / .09) :
      p < .26 ? blend(blue, full, (p - .17) / .09) :
      blend(full, base, (p - .26) / .22);
    letter.style.color = "rgba(" + color.join(",") + ")";
  });
}

// HUD.swift keeps the bubble centered, grows it from the middle over 240 ms, and
// waits 70 ms to reveal the label on expansion. FixController holds notices for 1.5 s.
function showHUD(ms) {
  const hud = get("hud");
  hud.hidden = ms < fixing || ms >= restored + 1600;
  if (hud.hidden) return;
  const state = ms < fixed ? 0 : ms < restored ? 1 : 2;
  const elapsed = ms - [fixing, fixed, restored][state];
  const widths = [113, 167, 168];
  const fade = easeOut(elapsed / 140);
  const width = state ? mix(widths[state - 1], widths[state], easeOut(elapsed / 240)) : widths[0];
  hud.style.width = width + "px";
  hud.style.opacity = state ? 1 - easeOut((ms - restored - 1500) / 100) : .35 + .65 * fade;
  get("working").hidden = state !== 0;
  get("status").hidden = state === 0;
  get("undo").hidden = state !== 1;
  if (state === 0) wave(elapsed);
  else {
    const reveal = easeOut((elapsed - 70) / 130);
    get("status").textContent = state === 1 ? "Fixed" : "Original restored";
    get("status").style.opacity = reveal;
    get("undo").style.opacity = Math.max(.02, reveal);
  }
  drawFace(state, elapsed);
}

// 140 ms down, 180 ms gap, 140 ms down. Trigger on the second key-up.
function press(ms) {
  const t = ms - (ms < fixed ? fixing : restored);
  const down = (t >= -460 && t < -320) || (t >= -140 && t < 0);
  const depth = down ? 1 : t < -460 ? 0 : 1 - easeOut((t < 0 ? t + 320 : t) / 120);
  get("key").style.transform = "translateY(" + depth * 3 + "px)";
  get("key").style.filter = "brightness(" + (1 - depth * .07) + ")";
  document.querySelectorAll(".lamps i").forEach((lamp, i) => {
    lamp.classList.toggle("on", t >= (i ? -140 : -460) && t < 400);
  });
}

const caret = document.createElement("i");
caret.id = "caret";
let total = 0;
const parts = draft.split(/(\[[^\]]*\])/).filter(Boolean).map(text => {
  const [, typo, before, after] = text.match(/^\[(~?)(.*)\|(.*)\]$/) || [, "", text, text];
  const size = Math.max(before.length, after.length);
  const part = { before, after, size, start: total, changes: before !== after, style: typo ? "typo" : "" };
  total += size;
  return part;
});
const originalLength = parts.reduce((sum, part) => sum + part.before.length, 0);

// Type over each change from left to right. The rest of the draft stays until the stream reaches it.
function renderDraft(ms) {
  const position = ms < restored ? clamp((ms - reply) / streamTime) * total : 0;
  // The loop opens with the end of the last line still being typed.
  let visible = originalLength - Math.max(0, typedLast - Math.floor(ms / 65));
  const nodes = [];
  let caretIndex = -1; // After the last finished change, unless the caret is inside the next one.
  for (const { before, after, size, start, changes, style } of parts) {
    const original = before.slice(0, Math.max(0, visible));
    visible -= before.length;
    if (!changes) {
      nodes.push(original);
      continue;
    }
    const span = document.createElement("span");
    const typed = Math.floor(position - start);
    nodes.push(span);
    if (typed < size) {
      span.className = style;
      if (position > 0 && typed >= 0) {
        span.append(after.slice(0, typed), caret, before.slice(typed));
        caretIndex = -1;
      } else span.append(original);
    } else {
      // Leave a trailing space outside the highlight.
      const landed = reply + (start + size) / total * streamTime;
      span.className = "fix";
      span.style.setProperty("--flash", 1 - easeOut((ms - landed) / 400));
      span.append(after.trimEnd());
      nodes.push(after.slice(after.trimEnd().length));
      caretIndex = nodes.length;
    }
  }
  if (position === 0 || position === total) nodes.push(caret);
  else if (caretIndex >= 0) nodes.splice(caretIndex, 0, caret);
  get("message").replaceChildren(...nodes);
}

function render(ms) {
  renderDraft(ms);
  const still = ms > typedLast * 65 && (ms < reply || ms >= fixed);
  caret.style.opacity = still && ms % 1000 >= 500 ? 0 : 1;
  // Clear the first headline before the second arrives, so they never overlap.
  const leave = easeOut((ms - 6900) / 180);
  const swap = easeOut((ms - 7020) / 340);
  get("fix").style.opacity = 1 - leave;
  get("restore").style.opacity = swap;
  get("fix").style.transform = "translateY(" + (-14 * leave) + "px)";
  get("restore").style.transform = "translateY(" + (14 * (1 - swap)) + "px)";
  press(ms);
  showHUD(ms);

  const close = easeOut((ms - 12000) / 360);
  const intro = easeOut((ms - 12300) / 440);
  get("scene").style.opacity = 1 - close;
  get("scene").style.transform = "translateY(" + (-22 * close) + "px)";
  get("outro").style.opacity = intro;
  get("outro").style.transform = "translateY(" + (24 * (1 - intro)) + "px)";
}

const stage = get("stage");
new ResizeObserver(([entry]) => {
  stage.style.transform = "scale(" + entry.contentRect.width / 1280 + ")";
}).observe(stage.parentElement);

async function start() {
  await Promise.all([document.fonts.ready, ...[...faces, ...document.images].map(img => img.decode())]);
  render(0);
  if (new URLSearchParams(location.search).has("capture")) {
    window.demo = { render, duration };
    return;
  }

  const button = get("playback");
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  let paused = reduced.matches, time = 0, last, frame;
  if (paused) render(2000);
  function tick(now) {
    if (paused || document.hidden) return;
    time = (time + (last === undefined ? 0 : now - last)) % duration;
    last = now;
    render(time);
    frame = requestAnimationFrame(tick);
  }
  function update() {
    button.textContent = paused ? "Play demo" : "Pause";
    last = undefined;
    cancelAnimationFrame(frame);
    if (!paused && !document.hidden) frame = requestAnimationFrame(tick);
  }
  button.hidden = false;
  button.onclick = () => { paused = !paused; update(); };
  reduced.onchange = () => { paused = reduced.matches; update(); };
  document.addEventListener("visibilitychange", update);
  update();
}
start();
