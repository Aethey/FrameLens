"use strict";

const timelines = {
  capture: [
    { at: 0, step: "desktop", caption: "Open the checkout dashboard" },
    { at: 320, step: "shortcut", caption: "Hold ⌥S" },
    { at: 760, step: "draw-first", caption: "Trace around the first area" },
    { at: 1550, step: "compose", caption: "Release to close the small gap" },
    { at: 2410, step: "draw-second", caption: "Add a second area" },
    { at: 3190, step: "compose-two", caption: "Each selection gets a number" },
    { at: 3820, step: "draw-third", caption: "Capture Friday’s conversion" },
    { at: 4600, step: "compose-multiple", caption: "Review the numbered thumbnails" },
    { at: 5360, step: "remove", caption: "Hover over #2 and remove it" },
    { at: 6100, step: "compose-trimmed", caption: "Keep #1 and #3" },
    { at: 7060, step: "send", caption: "Send the remaining selections" },
    { at: 7550, step: "working", caption: "Analyzing with Codex" },
    { at: 8470, step: "result", caption: "Compare the remaining selections" },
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
    { at: 1510, step: "attach", caption: "Attach the new selection as #4" },
    { at: 2370, step: "mention", caption: "Type @ to pick a selection" },
    { at: 3530, step: "question", caption: "Reference @4 and send" },
    { at: 4690, step: "waiting", caption: "Codex is replying" },
    { at: 5530, step: "answer", caption: "Reply in the same conversation" },
  ],
  record: [
    { at: 0, step: "source", caption: "Choose Record Area from the menu bar" },
    { at: 760, step: "select-region", caption: "Drag around checkout" },
    { at: 1640, step: "recording", caption: "Record the payment attempt" },
    { at: 2500, step: "payment-error", caption: "The payment error appears" },
    { at: 3390, step: "playback", caption: "Stop and play back the clip" },
    { at: 4610, step: "question", caption: "Ask what happens after Pay" },
    { at: 5740, step: "sampling", caption: "Prepare frames for the selected agent" },
    { at: 6820, step: "result", caption: "Answer based on sampled frames" },
  ],
  history: [
    { at: 0, step: "list", caption: "Browse the conversation board" },
    { at: 1630, step: "calendar", caption: "Find a day with saved chats" },
    { at: 3060, step: "filtered", caption: "Show conversations active that day" },
    { at: 4260, step: "conversation", caption: "Open the saved conversation" },
    { at: 6270, step: "preview", caption: "Enlarge the screenshot from its message" },
    { at: 8120, step: "reference", caption: "Use the screenshot in a follow-up" },
  ],
  agent: [
    { at: 0, step: "codex", caption: "Codex CLI" },
    { at: 1200, step: "claude", caption: "Claude CLI" },
    { at: 2400, step: "gemini", caption: "Gemini API" },
    { at: 3800, step: "customAPI", caption: "OpenAI-compatible API" },
  ],
  export: [
    { at: 0, step: "settings", caption: "Find Storage location in General" },
    { at: 1180, step: "export-button", caption: "Choose Export History" },
    { at: 1920, step: "destination", caption: "Select a destination folder" },
    { at: 3600, step: "exported", caption: "Markdown and screenshots in one folder" },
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
  demo.element.removeAttribute("data-on-screen");
}

const lassoStroke = [
  [4, "rgba(0, 0, 0, 0.82)"],
  [2.75, "#8c8c8c"],
  [1.25, "rgba(255, 255, 255, 0.88)"],
];

function makeLasso(mark, traceIndex, hideIndex, index) {
  const canvas = mark.querySelector("canvas");
  const context = canvas.getContext("2d");
  if (!context) return (position) => { mark.hidden = position < traceIndex || position >= hideIndex; };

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
    // Keep the visible stroke open until the demo releases the selection.
    const sweep = (2 * Math.PI - (drawing ? 0.19 : 0)) * progress;
    let x;
    let y;
    context.beginPath();
    for (let point = 0; point <= segments; point += 1) {
      const angle = -0.92 - index * 0.36 + sweep * point / segments;
      const radius = 1 + 0.047 * Math.sin(3 * angle + index) + 0.027 * Math.cos(5 * angle);
      const horizontal = Math.cos(angle);
      const vertical = Math.sin(angle + 0.08 * index);
      x = width * (0.5 + 0.437 * radius * Math.sign(horizontal) * Math.abs(horizontal) ** exponent);
      y = height * (0.5 + 0.438 * radius * Math.sign(vertical) * Math.abs(vertical) ** exponent);
      if (point === 0) context.moveTo(x, y);
      else context.lineTo(x, y);
    }
    if (!drawing) context.closePath();
    for (const [lineWidth, color] of lassoStroke) {
      context.lineWidth = lineWidth;
      context.strokeStyle = color;
      context.stroke();
    }

    if (!drawing) return;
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
    mark.hidden = position < traceIndex || position >= hideIndex;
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
const historyCalendar = historyList.querySelector("[data-history-calendar]");
const calendarToggle = historyList.querySelector("[data-history-calendar-toggle]");
const calendarLabel = calendarToggle.querySelector("[data-history-calendar-label]");
const calendarMonthLabel = historyCalendar.querySelector("[data-history-month]");
const calendarDays = historyCalendar.querySelector("[data-history-calendar-days]");
const clearHistoryDay = historyList.querySelector("[data-history-clear-date]");
const historyEmpty = historyList.querySelector("[data-history-empty]");
const historyDays = [...historyList.querySelectorAll("[data-history-day]")];
const daysWithHistory = new Set(historyDays.map((day) => day.dataset.historyDay));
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
const defaultHistoryPin = historyConversation.querySelector('[data-history-content="checkout"] [data-history-pin="4"]');
const defaultHistoryDay = historyDays[0].dataset.historyDay;
const monthFormat = new Intl.DateTimeFormat("en-US", { month: "long", year: "numeric", timeZone: "UTC" });
const dateFormat = new Intl.DateTimeFormat("en-US", { dateStyle: "medium", timeZone: "UTC" });
let calendarMonth = new Date(defaultHistoryDay);
let selectedHistoryRow = defaultHistoryRow;
let selectedHistoryPin = defaultHistoryPin;
let selectedHistoryDay = null;

function renderCalendar() {
  const year = calendarMonth.getUTCFullYear();
  const month = calendarMonth.getUTCMonth();
  const start = new Date(Date.UTC(year, month, 1));
  const days = new Date(Date.UTC(year, month + 1, 0)).getUTCDate();
  const offset = (start.getUTCDay() + 6) % 7;
  const fragment = document.createDocumentFragment();

  calendarMonthLabel.textContent = monthFormat.format(start);
  for (let cell = 0; cell < offset; cell += 1) {
    fragment.append(document.createElement("span"));
  }
  for (let day = 1; day <= days; day += 1) {
    const date = new Date(Date.UTC(year, month, day));
    const key = date.toISOString().slice(0, 10);
    const hasHistory = daysWithHistory.has(key);
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = day;
    button.dataset.historyDate = key;
    button.toggleAttribute("data-has-history", hasHistory);
    button.toggleAttribute("data-demo-day", key === defaultHistoryDay);
    button.setAttribute("aria-pressed", key === selectedHistoryDay);
    button.setAttribute("aria-label", dateFormat.format(date) + (hasHistory ? " · Has history" : ""));
    fragment.append(button);
  }
  calendarDays.replaceChildren(fragment);
}

historyDemo.render = (step) => {
  if (step === "list" && !historyDemo.interacting) {
    selectedHistoryRow = defaultHistoryRow;
    selectedHistoryPin = defaultHistoryPin;
    selectedHistoryDay = null;
    calendarMonth = new Date(defaultHistoryDay);
  }
  if (step === "filtered" && !historyDemo.interacting) selectedHistoryDay = defaultHistoryDay;

  const wasBoard = !historyList.hidden;
  const isBoard = step === "list" || step === "calendar" || step === "filtered";
  const isCalendar = step === "calendar";
  const isPreview = step === "preview";
  const hasReference = step === "reference";
  historyList.hidden = !isBoard;
  historyConversation.hidden = isBoard;
  historyConversation.inert = isPreview;
  historyPreview.hidden = !isPreview;
  historyCalendar.hidden = !isCalendar;
  historyReference.hidden = !hasReference;
  historyDraft.hidden = !hasReference;
  historyPlaceholder.hidden = hasReference;
  clearHistoryDay.hidden = !selectedHistoryDay;
  calendarLabel.textContent = selectedHistoryDay ? dateFormat.format(new Date(selectedHistoryDay)) : "Calendar";
  calendarToggle.setAttribute("aria-expanded", isCalendar);
  for (const day of historyDays) day.hidden = Boolean(selectedHistoryDay && day.dataset.historyDay !== selectedHistoryDay);
  historyEmpty.hidden = !selectedHistoryDay || daysWithHistory.has(selectedHistoryDay);
  if (isCalendar) renderCalendar();
  if (isBoard) return;

  const chat = selectedHistoryRow.dataset.historyOpen;
  const transcript = historyPanels.find((panel) => panel.dataset.historyContent === chat);
  historyWindow.querySelector("[data-history-title]").textContent = selectedHistoryRow.querySelector("strong").textContent;
  historyWindow.querySelector("[data-history-started]").textContent = selectedHistoryRow.dataset.started;
  historyDraft.textContent = selectedHistoryRow.dataset.draft;
  for (const panel of historyPanels) panel.hidden = panel !== transcript;

  const highlightedMessage = hasReference ? selectedHistoryPin.closest("[data-history-turn]") : null;
  for (const pin of historyPins) pin.toggleAttribute("data-referenced", hasReference && pin === selectedHistoryPin);
  for (const message of historyMessages) message.toggleAttribute("data-highlighted", message === highlightedMessage);

  if (wasBoard) transcript.scrollTop = selectedHistoryDay ? transcript.scrollHeight : 0;
  if (hasReference) {
    const turn = highlightedMessage.dataset.historyTurn;
    const number = selectedHistoryPin.dataset.historyPin;
    historyWindow.querySelector("[data-history-reference-label]").textContent = `Turn ${turn} · #${number}`;
  }
  if (isPreview) {
    historyPreview.querySelector("h4").textContent = `Screenshot #${selectedHistoryPin.dataset.historyPin}`;
    previewImage.setAttribute("aria-label", selectedHistoryPin.getAttribute("aria-label").replace(/^Preview /, ""));
    previewImage.replaceChildren(selectedHistoryPin.querySelector(".history-image").cloneNode(true));
  }
};

function openHistoryStep(step, focus) {
  takeControl(historyDemo);
  showStep(historyDemo, step);
  focus.focus({ preventScroll: true });
}

function showHistoryBoard(focus) {
  openHistoryStep(selectedHistoryDay ? "filtered" : "list", focus);
}

for (const button of historyWindow.querySelectorAll("button")) button.disabled = false;
historyWindow.addEventListener("focusin", () => takeControl(historyDemo));
calendarToggle.addEventListener("click", () => {
  if (!historyCalendar.hidden) {
    showHistoryBoard(calendarToggle);
    return;
  }
  calendarMonth = new Date(selectedHistoryDay || defaultHistoryDay);
  takeControl(historyDemo);
  showStep(historyDemo, "calendar");
  const day = calendarDays.querySelector('[aria-pressed="true"], [data-has-history]') ?? calendarDays.querySelector("button");
  day.focus({ preventScroll: true });
});

for (const button of historyCalendar.querySelectorAll("[data-history-month-shift]")) {
  button.addEventListener("click", () => {
    takeControl(historyDemo);
    calendarMonth = new Date(Date.UTC(calendarMonth.getUTCFullYear(), calendarMonth.getUTCMonth() + Number(button.dataset.historyMonthShift), 1));
    renderCalendar();
  });
}

calendarDays.addEventListener("click", (event) => {
  const day = event.target.closest("[data-history-date]");
  if (!day) return;
  selectedHistoryDay = day.dataset.historyDate;
  showHistoryBoard(calendarToggle);
});

clearHistoryDay.addEventListener("click", () => {
  selectedHistoryDay = null;
  showHistoryBoard(calendarToggle);
});

historyCalendar.addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    event.preventDefault();
    showHistoryBoard(calendarToggle);
  }
});

for (const row of historyRows) {
  row.addEventListener("click", () => {
    selectedHistoryRow = row;
    openHistoryStep("conversation", historyBack);
  });
}
for (const pin of historyPins) {
  pin.addEventListener("click", () => {
    selectedHistoryPin = pin;
    openHistoryStep("preview", historyAsk);
  });
}
historyBack.addEventListener("click", () => showHistoryBoard(selectedHistoryRow));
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
    const lassoRenderers = marks.map((mark, index) => {
      const traceIndex = demo.timeline.findIndex((frame) => frame.step === mark.dataset.traceAt);
      const hideIndex = demo.timeline.findIndex((frame) => frame.step === mark.dataset.hideAt);
      return makeLasso(mark, traceIndex, hideIndex < 0 ? Infinity : hideIndex, index);
    });
    demo.render = (step) => {
      const position = demo.timeline.findIndex((frame) => frame.step === step);
      for (const render of lassoRenderers) render(position);
    };
  }
  demo.render?.(demo.initialStep);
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

function installAmbientGlyphs() {
  const field = document.querySelector("[data-ambient-glyphs]");
  if (!field) return;

  const glyphs = "01A3C57EL9NX·.+#@×=[]";
  const fragments = document.createDocumentFragment();
  for (let index = 0; index < 36; index += 1) {
    const vertical = index % 2 === 1;
    const duration = 38 + Math.random() * 47;
    const glyph = document.createElement("span");
    glyph.className = "ambient-glyph";
    glyph.textContent = glyphs[Math.floor(Math.random() * glyphs.length)];
    glyph.dataset.axis = vertical ? "vertical" : "horizontal";
    glyph.toggleAttribute("data-reverse", index % 4 >= 2);
    glyph.style.setProperty("--glyph-duration", `${duration.toFixed(2)}s`);
    glyph.style.setProperty("--glyph-delay", `${(-Math.random() * duration).toFixed(2)}s`);
    glyph.style.setProperty("--glyph-lane", `${(Math.random() * 100).toFixed(2)}%`);
    glyph.style.setProperty("--glyph-cross", `${(Math.random() * 7 - 3.5).toFixed(2)}${vertical ? "vw" : "vh"}`);
    glyph.style.setProperty("--glyph-angle", `${(Math.random() * 360).toFixed(1)}deg`);
    glyph.style.setProperty("--glyph-size", `${(11 + Math.random() * 20).toFixed(1)}px`);
    glyph.style.setProperty("--glyph-opacity", (0.038 + Math.random() * 0.060).toFixed(3));
    glyph.style.setProperty("--glyph-blur", `${(0.60 + Math.random() * 1.12).toFixed(2)}px`);
    fragments.append(glyph);
  }
  field.replaceChildren(fragments);

  const updateVisibility = () => field.toggleAttribute("data-paused", document.hidden);
  document.addEventListener("visibilitychange", updateVisibility);
  updateVisibility();
}

installAmbientGlyphs();
