// All examples are local. No text entry or network requests are needed.
const copy = JSON.parse(document.querySelector("#sample-data").textContent);
const { examples } = copy;

const demo = document.querySelector(".demo");
const message = demo.querySelector(".message p");
const caret = message.querySelector("i");
const action = demo.querySelector("#action");
const actionLabel = action.querySelector(".keycap");
const shuffle = demo.querySelector(".shuffle");
const shiftKey = demo.querySelector(".shortcut");
const hud = demo.querySelector(".hud");
const statusText = hud.querySelector('[role="status"]');
const face = hud.querySelector("img");
const undo = hud.querySelector("#undo");
const assets = new URL(".", face.src);
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
// The reply starts after a short wait, then streams in. Together they're a typical fix.
const replyDelay = 600;
const streamTime = 1100;

let example = 0;
let state = "ready";
let timer;
let frame;
let remaining;
let deadline;
let hovering = false;

function showOriginal() {
  const parts = examples[example].map(part => {
    if (typeof part === "string") return part;
    const [before, , underlined] = part;
    const change = document.createElement("span");
    change.textContent = before;
    if (underlined) change.className = "typo";
    return change;
  });
  message.replaceChildren(...parts, caret);
}

// Keep accents and joined letters whole while typing through a word.
const segmenter = window.Intl?.Segmenter && new Intl.Segmenter(document.documentElement.lang);
function letters(text) {
  return segmenter ? Array.from(segmenter.segment(text), part => part.segment) : [...text];
}

// The app edits the field as the model's reply streams in, with the rest of the draft still
// in place. Type over each change letter by letter and let the caret follow the edits.
function streamCorrection(finish) {
  const changes = [];
  let length = 0;
  examples[example].forEach((part, index) => {
    if (typeof part === "string") {
      length += letters(part).length;
      return;
    }
    const before = letters(part[0]);
    const after = letters(part[1]);
    const size = Math.max(before.length, after.length);
    changes.push({ node: message.childNodes[index], before, after, size, start: length });
    length += size;
  });

  const started = performance.now();
  message.setAttribute("aria-busy", "true");
  function step(now) {
    const position = reducedMotion.matches ? length : (now - started) / streamTime * length;
    while (changes.length && position > changes[0].start) {
      const { node, before, after, size, start } = changes[0];
      const typed = Math.floor(position - start);
      if (typed < size) {
        node.replaceChildren(after.slice(0, typed).join(""), caret, before.slice(typed).join(""));
        break;
      }
      // Leave a trailing space outside the highlight.
      const text = after.join("");
      node.textContent = text.trimEnd();
      node.className = "fix";
      node.after(text.slice(node.textContent.length), caret);
      changes.shift();
    }
    if (position < length) {
      frame = requestAnimationFrame(step);
      return;
    }
    message.append(caret);
    message.removeAttribute("aria-busy");
    finish();
  }
  step(started);
}

function showHUD(name, label, icon) {
  const previousWidth = hud.offsetWidth;
  state = name;
  hud.className = "hud " + state;
  face.src = new URL(icon + ".svg", assets).href;
  undo.hidden = state !== "fixed";
  hud.hidden = false;
  statusText.textContent = label;
  if (name === "fixed") {
    const width = hud.offsetWidth;
    const direction = document.documentElement.dir === "rtl" ? -1 : 1;
    hud.style.setProperty("--hud-scale", previousWidth / width);
    hud.style.setProperty("--face-offset", direction * (width - previousWidth) / 2 + "px");
  }
}

function reset() {
  clearTimeout(timer);
  cancelAnimationFrame(frame);
  message.removeAttribute("aria-busy");
  hovering = false;
  state = "ready";
  hud.hidden = true;
  statusText.textContent = "";
  actionLabel.textContent = copy.tryIt;
  action.removeAttribute("aria-disabled");
  shiftKey.removeAttribute("aria-disabled");
  showOriginal();
}

function resumeTimer() {
  if (state !== "fixed" || deadline || hovering || document.hidden || hud.contains(document.activeElement)) return;
  deadline = performance.now() + remaining;
  timer = setTimeout(() => {
    state = "done";
    hud.hidden = true;
    statusText.textContent = "";
    actionLabel.textContent = copy.replay;
  }, remaining);
}

function pauseTimer() {
  if (state !== "fixed" || !deadline) return;
  clearTimeout(timer);
  remaining = Math.max(0, deadline - performance.now());
  deadline = 0;
}

function restore() {
  if (state !== "fixed") return;
  clearTimeout(timer);
  if (document.activeElement === undo) action.focus({ preventScroll: true });
  showOriginal();
  actionLabel.textContent = copy.tryIt;
  showHUD("restored", copy.restored, "undo");
  timer = setTimeout(() => {
    hovering = false;
    hud.hidden = true;
    state = "ready";
  }, 1500);
}

function runExample() {
  if (state === "working") return;
  if (state === "fixed") return restore();
  clearTimeout(timer);
  showOriginal();
  action.setAttribute("aria-disabled", "true");
  shiftKey.setAttribute("aria-disabled", "true");
  actionLabel.textContent = copy.fixing;
  showHUD("working", copy.fixing, "working");
  timer = setTimeout(streamCorrection, replyDelay, () => {
    action.removeAttribute("aria-disabled");
    shiftKey.removeAttribute("aria-disabled");
    actionLabel.textContent = copy.undo;
    showHUD("fixed", copy.fixed, "fixed");
    remaining = 5000;
    deadline = 0;
    resumeTimer();
  });
}

shuffle.addEventListener("click", () => {
  cancelTaps();
  example = (example + 1) % examples.length;
  reset();
});
action.addEventListener("click", () => {
  if (state === "working") return;
  cancelTaps();
  demonstrateTaps();
  runExample();
});
undo.addEventListener("click", restore);
hud.addEventListener("pointerenter", event => {
  if (event.pointerType === "touch") return;
  hovering = true;
  pauseTimer();
});
hud.addEventListener("pointerleave", () => {
  hovering = false;
  resumeTimer();
});
hud.addEventListener("focusin", pauseTimer);
hud.addEventListener("focusout", () => queueMicrotask(resumeTimer));
document.addEventListener("visibilitychange", () => {
  if (document.hidden) {
    cancelTaps();
    pauseTimer();
  } else {
    resumeTimer();
  }
});

// A tap on the on-screen key can't complete a physical keyboard shortcut.
let pressedAt = 0;
let lastTap = 0;
let source;
let tapTimer;
const tapWindow = 500;

function cancelTaps() {
  clearTimeout(tapTimer);
  shiftKey.classList.remove("held");
  delete shiftKey.dataset.taps;
  pressedAt = lastTap = 0;
  source = null;
}

function showTap(count) {
  shiftKey.dataset.taps = count;
  tapTimer = setTimeout(cancelTaps, count === 1 ? tapWindow : 320);
}

function tap(input) {
  if (state === "working") return;
  const now = performance.now();
  const double = source === input && now - lastTap < tapWindow;
  cancelTaps();
  if (double) {
    showTap(2);
    runExample();
  } else {
    source = input;
    lastTap = now;
    showTap(1);
  }
}

// Replay two presses on the same switch used for real input.
function demonstrateTaps(count = 1) {
  shiftKey.classList.add("held");
  shiftKey.dataset.taps = count;
  tapTimer = setTimeout(() => {
    shiftKey.classList.remove("held");
    if (count === 1) tapTimer = setTimeout(() => demonstrateTaps(2), 130);
    else tapTimer = setTimeout(cancelTaps, 200);
  }, 100);
}

shiftKey.addEventListener("click", () => tap("screen"));
window.addEventListener("blur", cancelTaps);
window.addEventListener("pointerdown", event => {
  if (!shiftKey.contains(event.target) || source !== "screen") cancelTaps();
});
window.addEventListener("pointercancel", cancelTaps);
window.addEventListener("keydown", event => {
  if (event.target === shiftKey && (event.key === "Enter" || event.key === " ")) {
    if (event.repeat || event.isComposing) event.preventDefault();
    if (source !== "screen") cancelTaps();
    return;
  }
  if (event.code !== "ShiftRight" || event.ctrlKey || event.altKey || event.metaKey || event.repeat || event.isComposing) {
    cancelTaps();
    return;
  }
  if (source !== "physical") cancelTaps();
  clearTimeout(tapTimer);
  shiftKey.classList.add("held");
  pressedAt = performance.now();
});
window.addEventListener("keyup", event => {
  if (event.code !== "ShiftRight" || !pressedAt) return;
  const bounds = message.getBoundingClientRect();
  if (performance.now() - pressedAt > 400 || bounds.top < 0 || bounds.bottom > window.innerHeight || state === "working") {
    cancelTaps();
    return;
  }
  tap("physical");
});

action.hidden = shuffle.hidden = shiftKey.hidden = false;
