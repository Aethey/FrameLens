"use strict";

const timelines = {
  capture: [
    { at: 0, step: "desktop", caption: "打开示例网页" },
    { at: 320, step: "shortcut", caption: "按住 ⌥S" },
    { at: 980, step: "drag", caption: "拖动鼠标框选" },
    { at: 1720, step: "ready", caption: "选区旁弹出 FrameLens" },
  ],
  translate: [
    { at: 0, step: "source", caption: "在网页上找到要读的内容" },
    { at: 490, step: "select", caption: "框选日文原文" },
    { at: 1260, step: "compose", caption: "点击翻译" },
    { at: 2230, step: "working", caption: "Codex 正在翻译" },
    { at: 3210, step: "result", caption: "日文原文译成中文" },
  ],
  analyze: [
    { at: 0, step: "source", caption: "找到结账转化率图表" },
    { at: 440, step: "select", caption: "框出要分析的图表" },
    { at: 1240, step: "compose", caption: "输入问题并点击分析" },
    { at: 2820, step: "working", caption: "Codex 正在分析" },
    { at: 3800, step: "result", caption: "根据截图回答问题" },
  ],
  "follow-up": [
    { at: 0, step: "thread", caption: "打开原来的对话" },
    { at: 720, step: "select-new", caption: "再框一张截图" },
    { at: 1440, step: "attach", caption: "把新截图加到对话里" },
    { at: 2100, step: "question", caption: "输入追问并发送" },
    { at: 3330, step: "waiting", caption: "Codex 正在回复" },
    { at: 4210, step: "answer", caption: "在同一段对话里接着回答" },
  ],
  history: [
    { at: 0, step: "translation", caption: "回看截图和译文" },
    { at: 1150, step: "analysis", caption: "回看截图和分析结果" },
    { at: 2300, step: "followup", caption: "回看追加截图与回答" },
  ],
  agent: [
    { at: 0, step: "codex", caption: "Codex CLI" },
    { at: 1200, step: "claude", caption: "Claude CLI" },
    { at: 2400, step: "gemini", caption: "Gemini API" },
    { at: 3800, step: "customAPI", caption: "兼容 OpenAI Chat Completions 的 API" },
  ],
};

const motionPreference = window.matchMedia("(prefers-reduced-motion: reduce)");
const minimumVisibility = 0.28;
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
    visited: false,
    pending: false,
    timer: null,
    render: null,
  }];
}));

let jumpTarget = null;
let jumpTimer;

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

function finish(demo) {
  stop(demo);
  present(demo, demo.timeline[demo.timeline.length - 1]);
}

function play(demo) {
  stop(demo);
  demo.visited = true;
  demo.pending = false;
  if (motionPreference.matches) {
    finish(demo);
    return;
  }

  let position = 0;
  const startedAt = performance.now();
  function advance() {
    present(demo, demo.timeline[position]);
    position += 1;
    const nextFrame = demo.timeline[position];
    demo.timer = nextFrame
      ? window.setTimeout(advance, Math.max(0, nextFrame.at - (performance.now() - startedAt)))
      : null;
  }
  advance();
}

function clearJump() {
  window.clearTimeout(jumpTimer);
  jumpTarget = null;
}

function playInView(demo) {
  if (document.hidden || demo.visibility < minimumVisibility || (jumpTarget && jumpTarget !== demo)) return;
  if (demo.pending) {
    if (jumpTarget === demo) clearJump();
    play(demo);
  } else if (!demo.visited && !motionPreference.matches) {
    play(demo);
  }
}

const observer = "IntersectionObserver" in window ? new IntersectionObserver((entries) => {
  for (const entry of entries) {
    const demo = demos.get(entry.target.closest("[data-demo]").dataset.demo);
    demo.visibility = entry.intersectionRatio;
    demo.element.toggleAttribute("data-on-screen", entry.isIntersecting && !document.hidden);
    if (!entry.isIntersecting && demo.timer !== null) finish(demo);
    playInView(demo);
  }

  const active = [...demos.values()].reduce((current, demo) => (
    demo.visibility >= minimumVisibility && (!current || demo.visibility > current.visibility) ? demo : current
  ), null);
  if (active) {
    for (const link of navLinks) {
      if (link.hash === `#${active.name}`) link.setAttribute("aria-current", "location");
      else link.removeAttribute("aria-current");
    }
  }
}, { threshold: [0, minimumVisibility, 0.55, 0.8, 1] }) : null;

function requestPlay(demo) {
  demo.pending = true;
  if (observer) playInView(demo);
  else play(demo);
}

function takeControl(demo) {
  stop(demo);
  demo.visited = true;
  demo.pending = false;
}

const historyDemo = demos.get("history");
const historyButtons = [...historyDemo.element.querySelectorAll("[data-record]")];
const historyPanels = [...historyDemo.element.querySelectorAll("[data-record-panel]")];
historyDemo.render = (step) => {
  for (const button of historyButtons) button.setAttribute("aria-pressed", String(button.dataset.record === step));
  for (const panel of historyPanels) panel.hidden = panel.dataset.recordPanel !== step;
};

for (const button of historyButtons) {
  button.disabled = false;
  button.addEventListener("focus", () => takeControl(historyDemo));
  button.addEventListener("click", () => {
    takeControl(historyDemo);
    showStep(historyDemo, button.dataset.record);
  });
}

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
  observer?.observe(demo.scene);
  const replay = demo.element.querySelector("[data-replay]");
  replay.hidden = false;
  replay.addEventListener("click", () => {
    clearJump();
    requestPlay(demo);
    if (observer && demo.visibility < 0.55) demo.scene.scrollIntoView({ block: "center" });
  });
}

const capture = demos.get("capture");
document.querySelector('[data-play="capture"]').addEventListener("click", () => {
  clearJump();
  requestPlay(capture);
});

document.querySelector("[data-replay-all]").addEventListener("click", () => {
  clearJump();
  for (const demo of demos.values()) {
    stop(demo);
    demo.visited = false;
    demo.pending = false;
    showStep(demo, demo.initialStep);
  }

  if (observer && capture.visibility < minimumVisibility) {
    jumpTarget = capture;
    jumpTimer = window.setTimeout(() => {
      clearJump();
      for (const demo of demos.values()) playInView(demo);
    }, 1600);
  }
  requestPlay(capture);
});

document.addEventListener("visibilitychange", () => {
  for (const demo of demos.values()) {
    demo.element.toggleAttribute("data-on-screen", !document.hidden && demo.visibility > 0);
    if (document.hidden && demo.timer !== null) finish(demo);
    else playInView(demo);
  }
});

motionPreference.addEventListener("change", () => {
  for (const demo of demos.values()) {
    if (motionPreference.matches && demo.timer !== null) finish(demo);
    else playInView(demo);
  }
});

let progressUpdate;
function queueProgress() {
  if (progressUpdate) return;
  progressUpdate = window.requestAnimationFrame(() => {
    const distance = document.documentElement.scrollHeight - window.innerHeight;
    const progress = distance > 0 ? Math.max(0, Math.min(window.scrollY / distance, 1)) : 0;
    document.documentElement.style.setProperty("--scroll-progress", progress);
    progressUpdate = null;
  });
}

window.addEventListener("scroll", queueProgress, { passive: true });
window.addEventListener("resize", queueProgress);
queueProgress();
