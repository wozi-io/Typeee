// One clock drives both the browser loop and the frame-by-frame recording.
const get = id => document.getElementById(id);
const duration = 15000;
const fixing = 3000;
const fixed = fixing + 2 * 1400;
const restored = 10000;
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

// The bubble stays centered and grows from the middle over 240 ms, as on typeee.com.
// Fades and the delayed label follow HUD.swift. FixController holds notices for 1.5 s.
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
  get("key").style.transform = "translateY(" + depth * 8 + "px)";
  get("key").style.filter = "brightness(" + (1 - depth * .11) + ")";
  document.querySelectorAll(".lamps i").forEach((lamp, i) => {
    lamp.classList.toggle("on", t >= (i ? -140 : -460) && t < 400);
  });
}

function correct(id, before, after, elapsed) {
  const word = get(id);
  const changed = elapsed >= 0;
  word.textContent = changed ? after : before;
  word.classList.toggle("corrected", changed);
  const flash = elapsed < 80 ? clamp(elapsed / 80) : 1 - easeOut((elapsed - 80) / 280);
  word.style.setProperty("--flash", flash * .24);
}

function render(ms) {
  const editTime = ms < restored ? ms : 0;
  correct("spelling", "recieved", "received", editTime - 4100);
  correct("grammar", "looks", "look", editTime - 5420);
  get("ending").textContent = "amazing!".slice(0, Math.floor(ms / 110));
  get("caret").style.opacity = ms < 1000 || ms % 1000 < 500 ? 1 : 0;
  // Clear the first headline before the second arrives, so they never overlap.
  const leave = easeOut((ms - 7300) / 180);
  const swap = easeOut((ms - 7420) / 340);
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
