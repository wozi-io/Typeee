// All examples are local. No text entry or network requests are needed.
const examples = [
  ["Hey Maya, did you ", ["recieve", "receive"], " the photos?\n\nI found a few more from ", ["teh", "the"], " lake.\n\nWant those too?"],
  ["I’ll ", ["definately", "definitely"], " be there ", ["tommorow", "tomorrow"], ".\n\nMeet you by the train station at 9.\n\nSee you then!"],
  ["The new ", ["desgin", "design"], " ", ["look", "looks"], " great!\n\nThanks for sending it over.\n\nCan we try it on the home page?"],
];

const demo = document.querySelector(".demo");
const message = demo.querySelector(".message");
const action = demo.querySelector("#action");
const shuffle = demo.querySelector(".shuffle");
const shiftKey = demo.querySelector(".shortcut kbd");
const hud = demo.querySelector(".hud");
const statusText = hud.querySelector('[role="status"]');
const face = hud.querySelector("img");
const undo = hud.querySelector("#undo");

let example = 0;
let state = "ready";
let timer;
let remaining;
let deadline;
let hovering = false;

function renderMessage(corrected) {
  const parts = examples[example].map(part => {
    if (typeof part === "string") return part;
    const word = document.createElement("span");
    word.textContent = part[corrected ? 1 : 0];
    return word;
  });
  message.classList.toggle("corrected", corrected);
  message.replaceChildren(...parts);
}

function showHUD(name, label, icon) {
  state = name;
  hud.className = "hud " + state;
  face.src = "assets/" + icon + ".svg";
  undo.hidden = state !== "fixed";
  hud.hidden = false;
  statusText.textContent = label;
}

function reset() {
  clearTimeout(timer);
  hovering = false;
  state = "ready";
  hud.hidden = true;
  statusText.textContent = "";
  action.textContent = "Try it";
  action.removeAttribute("aria-disabled");
  renderMessage(false);
}

function resumeTimer() {
  if (state !== "fixed" || deadline || hovering || hud.contains(document.activeElement)) return;
  deadline = performance.now() + remaining;
  timer = setTimeout(() => {
    state = "done";
    hud.hidden = true;
    statusText.textContent = "";
    action.textContent = "Replay";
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
  renderMessage(false);
  action.textContent = "Try it";
  showHUD("restored", "Original restored", "undo");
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
  if (state === "done") renderMessage(false);
  action.setAttribute("aria-disabled", "true");
  action.textContent = "Fixing…";
  showHUD("working", "Fixing…", "working");
  timer = setTimeout(() => {
    renderMessage(true);
    action.removeAttribute("aria-disabled");
    action.textContent = "Undo";
    showHUD("fixed", "Fixed", "fixed");
    remaining = 5000;
    deadline = 0;
    resumeTimer();
  }, 1400); // One full cycle of the working face.
}

shuffle.addEventListener("click", () => {
  example = (example + 1) % examples.length;
  reset();
});
action.addEventListener("click", () => {
  if (state === "working") return;
  if (matchMedia("(prefers-reduced-motion: no-preference)").matches) {
    shiftKey.animate(
      [{ transform: "translateY(0)" }, { transform: "translateY(4px)" }, { transform: "translateY(0)" }],
      { duration: 230, iterations: 2, easing: "ease-in-out" }
    );
  }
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

// Match two short, uninterrupted Right Shift taps while the sample is visible.
let pressedAt = 0;
let lastTap = 0;
function cancelTaps() {
  shiftKey.classList.remove("held");
  pressedAt = lastTap = 0;
}
window.addEventListener("blur", cancelTaps);
window.addEventListener("pointerdown", cancelTaps);
window.addEventListener("keydown", event => {
  if (event.code !== "ShiftRight" || event.ctrlKey || event.altKey || event.metaKey || event.repeat) {
    cancelTaps();
    return;
  }
  shiftKey.classList.add("held");
  pressedAt = performance.now();
});
window.addEventListener("keyup", event => {
  if (event.code !== "ShiftRight" || !pressedAt) return;
  shiftKey.classList.remove("held");
  const now = performance.now();
  const bounds = message.getBoundingClientRect();
  if (now - pressedAt > 400 || bounds.top < 0 || bounds.bottom > window.innerHeight) {
    cancelTaps();
    return;
  }
  pressedAt = 0;
  if (lastTap && now - lastTap < 500) {
    cancelTaps();
    runExample();
  } else {
    lastTap = now;
  }
});

action.hidden = shuffle.hidden = false;
