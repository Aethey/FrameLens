"use strict";

const timelines = {
  capture: [
    { at: 0, step: "desktop", caption: "Open the checkout dashboard" },
    { at: 320, step: "shortcut", caption: "Hold ⌥S" },
    { at: 760, step: "draw-first", caption: "Draw a loop to select" },
    { at: 1550, step: "compose", caption: "Panel opens beside the selection" },
    { at: 2530, step: "add", caption: "Choose Add Selection" },
    { at: 3010, step: "draw-second", caption: "Circle a second area" },
    { at: 3800, step: "compose-multiple", caption: "Both selections are numbered" },
    { at: 4870, step: "send", caption: "Send both areas for analysis" },
    { at: 5370, step: "working", caption: "Analyzing with Codex" },
    { at: 6380, step: "result", caption: "One analysis for both selections" },
  ],
  translate: [
    { at: 0, step: "source", caption: "Find a passage on the page" },
    { at: 490, step: "select", caption: "Circle the Japanese text" },
    { at: 1260, step: "compose", caption: "Ask for an English translation" },
    { at: 2230, step: "working", caption: "Translating with Codex" },
    { at: 3210, step: "result", caption: "Japanese into English" },
  ],
  analyze: [
    { at: 0, step: "source", caption: "Open the checkout dashboard" },
    { at: 440, step: "select", caption: "Circle the chart" },
    { at: 1240, step: "compose", caption: "Add a question" },
    { at: 2820, step: "working", caption: "Analyzing with Codex" },
    { at: 3800, step: "result", caption: "Answer based on the chart" },
  ],
  "follow-up": [
    { at: 0, step: "thread", caption: "Return to the conversation" },
    { at: 720, step: "select-new", caption: "Circle the checkout funnel" },
    { at: 1440, step: "attach", caption: "Attach the screenshot" },
    { at: 2100, step: "question", caption: "Send a follow-up question" },
    { at: 3330, step: "waiting", caption: "Codex is replying" },
    { at: 4210, step: "answer", caption: "Reply in the same conversation" },
  ],
  history: [
    { at: 0, step: "list", caption: "Browse saved chats by date" },
    { at: 1360, step: "conversation", caption: "Review the saved conversation" },
    { at: 3230, step: "preview", caption: "Enlarge a numbered screenshot" },
    { at: 5040, step: "reference", caption: "Use the screenshot in a follow-up" },
  ],
  agent: [
    { at: 0, step: "codex", caption: "Codex CLI" },
    { at: 1200, step: "claude", caption: "Claude CLI" },
    { at: 2400, step: "gemini", caption: "Gemini API" },
    { at: 3800, step: "customAPI", caption: "OpenAI-compatible API" },
  ],
};

const motionPreference = window.matchMedia("(prefers-reduced-motion: reduce)");
const minimumVisibility = 0.28;
const loopDelay = 3400;
const navLinks = [...document.querySelectorAll(".site-nav a")];
const demos = new Map([...document.querySelectorAll("[data-demo]")].map((element) => {
  const name = element.dataset.demo;
  return [name, {
    name,
    element,
    scene: element.querySelector(".scene"),
    caption: element.querySelector("[data-step-caption]"),
    timeline: timelines[name],
    initialStep: element.dataset.step,
    visibility: 0,
    interacting: false,
    timer: null,
    render: null,
  }];
}));

function present(demo, frame) {
  demo.element.dataset.step = frame.step;
  demo.caption.textContent = frame.caption;
  demo.render?.(frame.step);
}

function showStep(demo, step) {
  present(demo, demo.timeline.find((frame) => frame.step === step));
}

function stop(demo) {
  window.clearTimeout(demo.timer);
  demo.timer = null;
}

function play(demo) {
  let position = 0;
  const startedAt = performance.now();
  function advance() {
    present(demo, demo.timeline[position]);
    position += 1;
    const nextFrame = demo.timeline[position];
    demo.timer = nextFrame
      ? window.setTimeout(advance, Math.max(0, nextFrame.at - (performance.now() - startedAt)))
      : window.setTimeout(() => play(demo), loopDelay);
  }
  advance();
}

function updatePlayback(demo) {
  const inView = demo.visibility >= minimumVisibility && !document.hidden;
  const autoplay = inView && !motionPreference.matches && !demo.interacting
    && !demo.scene.contains(document.activeElement);
  demo.element.toggleAttribute("data-on-screen", autoplay);
  if (autoplay) {
    if (demo.timer === null) play(demo);
  } else if (demo.timer !== null) {
    stop(demo);
    showStep(demo, demo.initialStep);
  }
}

function setVisibility(demo, ratio) {
  demo.visibility = ratio;
  if (ratio === 0) demo.interacting = false;
  updatePlayback(demo);
}

function updateNavigation() {
  const active = [...demos.values()].reduce((current, demo) => (
    demo.visibility >= minimumVisibility && (!current || demo.visibility > current.visibility) ? demo : current
  ), null);
  if (active) {
    for (const link of navLinks) {
      if (link.hash === `#${active.name}`) link.setAttribute("aria-current", "location");
      else link.removeAttribute("aria-current");
    }
  }
}

const observer = "IntersectionObserver" in window ? new IntersectionObserver((entries) => {
  for (const entry of entries) {
    const demo = demos.get(entry.target.closest("[data-demo]").dataset.demo);
    setVisibility(demo, entry.intersectionRatio);
  }
  updateNavigation();
}, { threshold: [0, minimumVisibility, 0.55, 0.8, 1] }) : null;

function takeControl(demo) {
  stop(demo);
  demo.interacting = true;
}

const lassoStroke = [
  [4, "rgba(0, 0, 0, 0.82)"],
  [2.75, "#8c8c8c"],
  [1.25, "rgba(255, 255, 255, 0.88)"],
];

function makeLasso(mark, traceIndex, index) {
  const canvas = mark.querySelector("canvas");
  const context = canvas.getContext("2d");
  if (!context) return (position) => { mark.hidden = position < traceIndex; };

  mark.setAttribute("data-lasso-canvas", "");
  let width = 0;
  let height = 0;
  let progress = 1;
  let drawing = false;
  let pendingFrame = 0;

  function paint() {
    if (!width || !height) return;
    context.clearRect(0, 0, width, height);
    context.lineCap = "round";
    context.lineJoin = "round";

    // Widen the corners on long selections so the loop can surround the whole region.
    const exponent = width > 1.8 * height ? 0.57 : 0.88;
    const segments = Math.max(1, Math.ceil(72 * progress));
    let x;
    let y;
    context.beginPath();
    for (let point = 0; point <= segments; point += 1) {
      const angle = -0.92 - index * 0.36 + 2 * Math.PI * progress * point / segments;
      const radius = 1 + 0.047 * Math.sin(3 * angle + index) + 0.027 * Math.cos(5 * angle);
      const horizontal = Math.cos(angle);
      const vertical = Math.sin(angle + 0.08 * index);
      x = width * (0.5 + 0.437 * radius * Math.sign(horizontal) * Math.abs(horizontal) ** exponent);
      y = height * (0.5 + 0.438 * radius * Math.sign(vertical) * Math.abs(vertical) ** exponent);
      if (point === 0) context.moveTo(x, y);
      else context.lineTo(x, y);
    }
    if (progress === 1) context.closePath();
    for (const [lineWidth, color] of lassoStroke) {
      context.lineWidth = lineWidth;
      context.strokeStyle = color;
      context.stroke();
    }

    if (!drawing || progress === 1) return;
    context.beginPath();
    context.moveTo(x - 7, y);
    context.lineTo(x + 7, y);
    context.moveTo(x, y - 7);
    context.lineTo(x, y + 7);
    context.lineWidth = 3;
    context.strokeStyle = "#111";
    context.stroke();
    context.lineWidth = 1;
    context.strokeStyle = "#fff";
    context.stroke();
  }

  function resize() {
    if (mark.hidden) return;
    width = mark.clientWidth;
    height = mark.clientHeight;
    const density = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.round(width * density);
    canvas.height = Math.round(height * density);
    context.setTransform(density, 0, 0, density, 0, 0);
    paint();
  }

  if ("ResizeObserver" in window) new ResizeObserver(resize).observe(mark);
  else window.addEventListener("resize", resize);

  return (position) => {
    window.cancelAnimationFrame(pendingFrame);
    mark.hidden = position < traceIndex;
    drawing = position === traceIndex && !motionPreference.matches;
    mark.toggleAttribute("data-drawing", drawing);
    progress = drawing ? 0 : 1;
    resize();
    if (!drawing) return;

    const startedAt = performance.now();
    function trace(now) {
      const elapsed = Math.max(0, Math.min((now - startedAt) / 690, 1));
      progress = (1 - Math.cos(Math.PI * elapsed)) / 2;
      if (elapsed === 1) progress = 1;
      paint();
      if (elapsed < 1) pendingFrame = window.requestAnimationFrame(trace);
    }
    pendingFrame = window.requestAnimationFrame(trace);
  };
}

const historyDemo = demos.get("history");
const historyWindow = historyDemo.scene.querySelector(".history-window");
const historyList = historyWindow.querySelector("[data-history-list]");
const historyConversation = historyWindow.querySelector("[data-history-conversation]");
const historyPreview = historyWindow.querySelector("[data-history-preview]");
const historyRows = [...historyList.querySelectorAll("[data-history-open]")];
const historyPanels = [...historyConversation.querySelectorAll("[data-history-content]")];
const historyPins = [...historyConversation.querySelectorAll("[data-history-pin]")];
const historyMessages = [...historyConversation.querySelectorAll("[data-history-turn]")];
const historyBack = historyConversation.querySelector('[data-history-step="list"]');
const historyAsk = historyPreview.querySelector('[data-history-step="reference"]');
const historyClose = historyPreview.querySelector('[data-history-step="conversation"]');
const historyReference = historyConversation.querySelector("[data-history-reference]");
const historyClear = historyReference.querySelector("button");
const historyDraft = historyConversation.querySelector("[data-history-draft]");
const historyPlaceholder = historyConversation.querySelector("[data-history-placeholder]");
const previewImage = historyPreview.querySelector("[data-history-preview-image]");
const defaultHistoryRow = historyRows[0];
const defaultHistoryPin = historyConversation.querySelector('[data-history-content="checkout"] [data-history-pin="2"]');
let selectedHistoryRow = defaultHistoryRow;
let selectedHistoryPin = defaultHistoryPin;

historyDemo.render = (step) => {
  if (step === "list" && !historyDemo.interacting) {
    selectedHistoryRow = defaultHistoryRow;
    selectedHistoryPin = defaultHistoryPin;
  }
  const isPreview = step === "preview";
  const hasReference = step === "reference";
  historyList.hidden = step !== "list";
  historyConversation.hidden = step === "list";
  historyConversation.inert = isPreview;
  historyPreview.hidden = !isPreview;
  historyReference.hidden = !hasReference;
  historyDraft.hidden = !hasReference;
  historyPlaceholder.hidden = hasReference;

  const chat = selectedHistoryRow.dataset.historyOpen;
  const captureGroup = selectedHistoryPin.closest("[data-history-content]");
  const pinLabel = `#${selectedHistoryPin.dataset.historyPin}`;
  const turn = selectedHistoryPin.dataset.turn;
  historyWindow.querySelector("[data-history-title]").textContent = selectedHistoryRow.querySelector("strong").textContent;
  historyWindow.querySelector("[data-history-started]").textContent = selectedHistoryRow.dataset.started;
  historyWindow.querySelector("[data-history-count]").textContent = captureGroup.querySelectorAll("[data-history-pin]").length;
  historyWindow.querySelector("[data-history-reference-label]").textContent = selectedHistoryPin.closest(".history-board-turn")
    ? `Turn ${turn} · ${pinLabel}`
    : pinLabel;
  historyDraft.textContent = selectedHistoryRow.dataset.draft;

  for (const panel of historyPanels) panel.hidden = panel.dataset.historyContent !== chat;
  for (const pin of historyPins) pin.toggleAttribute("data-referenced", hasReference && pin === selectedHistoryPin);
  for (const message of historyMessages) message.toggleAttribute("data-highlighted", hasReference && message.dataset.historyTurn === turn);

  if (isPreview) {
    historyPreview.querySelector("h4").textContent = pinLabel;
    previewImage.setAttribute("aria-label", selectedHistoryPin.getAttribute("aria-label").replace(/^Preview /, ""));
    previewImage.replaceChildren(selectedHistoryPin.querySelector(".history-image").cloneNode(true));
  }
};

function openHistoryStep(step, focus) {
  takeControl(historyDemo);
  showStep(historyDemo, step);
  focus.focus({ preventScroll: true });
}

for (const button of historyWindow.querySelectorAll("button")) button.disabled = false;
historyWindow.addEventListener("focusin", () => takeControl(historyDemo));

for (const row of historyRows) {
  row.addEventListener("click", () => {
    selectedHistoryRow = row;
    selectedHistoryPin = historyPins.find((pin) => pin.closest("[data-history-content]").dataset.historyContent === row.dataset.historyOpen);
    openHistoryStep("conversation", historyBack);
  });
}
for (const pin of historyPins) {
  pin.addEventListener("click", () => {
    selectedHistoryPin = pin;
    openHistoryStep("preview", historyAsk);
  });
}
historyBack.addEventListener("click", () => openHistoryStep("list", selectedHistoryRow));
historyAsk.addEventListener("click", () => openHistoryStep("reference", historyClear));
historyClose.addEventListener("click", () => openHistoryStep("conversation", selectedHistoryPin));
historyClear.addEventListener("click", () => openHistoryStep("conversation", selectedHistoryPin));
historyPreview.addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    event.preventDefault();
    openHistoryStep("conversation", selectedHistoryPin);
  }
});

const agentDemo = demos.get("agent");
const provider = agentDemo.element.querySelector("[data-provider]");
const cliDetail = agentDemo.element.querySelector('[data-provider-detail="cli"]');
const apiDetail = agentDemo.element.querySelector('[data-provider-detail="api"]');
const address = apiDetail.querySelector(".api-address");
const model = apiDetail.querySelector("[data-model]");
agentDemo.render = (step) => {
  const usesCustomAPI = step === "customAPI";
  const usesAPI = usesCustomAPI || step === "gemini";
  provider.value = step;
  cliDetail.hidden = usesAPI;
  apiDetail.hidden = !usesAPI;
  address.hidden = !usesCustomAPI;
  model.textContent = usesCustomAPI ? "vision-model" : "gemini-3.5-flash-lite";
};

provider.disabled = false;
provider.addEventListener("focus", () => takeControl(agentDemo));
provider.addEventListener("pointerdown", () => takeControl(agentDemo));
provider.addEventListener("change", () => {
  takeControl(agentDemo);
  showStep(agentDemo, provider.value);
});

for (const demo of demos.values()) {
  const marks = [...demo.scene.querySelectorAll("[data-trace-at]")];
  if (marks.length) {
    const lassoRenderers = marks.map((mark, index) => makeLasso(
      mark, demo.timeline.findIndex((frame) => frame.step === mark.dataset.traceAt), index
    ));
    demo.render = (step) => {
      const position = demo.timeline.findIndex((frame) => frame.step === step);
      for (const render of lassoRenderers) render(position);
    };
    demo.render(demo.initialStep);
  }
  observer?.observe(demo.scene);
}

function updateAllPlayback() {
  for (const demo of demos.values()) updatePlayback(demo);
}

document.addEventListener("visibilitychange", updateAllPlayback);
motionPreference.addEventListener("change", updateAllPlayback);

let progressUpdate;
function queueProgress() {
  if (progressUpdate) return;
  progressUpdate = window.requestAnimationFrame(() => {
    const distance = document.documentElement.scrollHeight - window.innerHeight;
    const progress = distance > 0 ? Math.max(0, Math.min(window.scrollY / distance, 1)) : 0;
    document.documentElement.style.setProperty("--scroll-progress", progress);
    if (!observer) {
      for (const demo of demos.values()) {
        const { top, bottom, height } = demo.scene.getBoundingClientRect();
        const visibleHeight = Math.max(0, Math.min(bottom, window.innerHeight) - Math.max(top, 0));
        setVisibility(demo, height > 0 ? visibleHeight / height : 0);
      }
      updateNavigation();
    }
    progressUpdate = null;
  });
}

window.addEventListener("scroll", queueProgress, { passive: true });
window.addEventListener("resize", queueProgress);
queueProgress();
