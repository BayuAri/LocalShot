// Click ripples, keystroke pill and countdown, drawn over the recorded area.
// This window is click-through and IS captured, so these appear in the video.

const { listen } = window.__TAURI__.event;
const canvas = document.getElementById("c");
const ctx = canvas.getContext("2d");
const FONT = 'system-ui, -apple-system, "Segoe UI", Ubuntu, "Noto Sans", sans-serif';

let area = { x: 0, y: 0, w: innerWidth, h: innerHeight };
let ripples = [];        // {x, y, right, t0}
let keys = [];           // [{text, typing}]
let keysUntil = 0;
let countdown = 0;

function resize() {
  canvas.width = Math.round(innerWidth * devicePixelRatio);
  canvas.height = Math.round(innerHeight * devicePixelRatio);
}
addEventListener("resize", resize);
resize();

function roundRect(x, y, w, h, r) {
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.arcTo(x + w, y, x + w, y + h, r);
  ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r);
  ctx.arcTo(x, y, x + w, y, r);
  ctx.closePath();
}

function frame(now) {
  ctx.setTransform(devicePixelRatio, 0, 0, devicePixelRatio, 0, 0);
  ctx.clearRect(0, 0, innerWidth, innerHeight);

  // Ripples: grow from 35% to full size while fading, over 550 ms
  ripples = ripples.filter((r) => now - r.t0 < 550);
  for (const r of ripples) {
    const k = (now - r.t0) / 550;
    const ease = 1 - Math.pow(1 - k, 3);
    const radius = 23 * (0.35 + 0.65 * ease);
    const color = r.right ? "10,132,255" : "255,204,0";
    ctx.globalAlpha = 1 - k;
    ctx.beginPath();
    ctx.arc(r.x, r.y, radius, 0, Math.PI * 2);
    ctx.fillStyle = `rgba(${color},0.35)`;
    ctx.fill();
    ctx.lineWidth = 3;
    ctx.strokeStyle = `rgb(${color})`;
    ctx.stroke();
  }
  ctx.globalAlpha = 1;

  // Keystroke pill: bottom centre of the area, 70px up (clear of the taskbar), always inside it
  if (keys.length && now < keysUntil) {
    const text = keys.map((k) => k.text).join("    ");
    ctx.font = `600 26px ${FONT}`;
    const w = ctx.measureText(text).width + 36, h = 52;
    const x = area.x + area.w / 2 - w / 2;
    const y = Math.max(area.y + 8, Math.min(area.y + area.h - 70 - h, area.y + area.h - h - 8));
    const fade = Math.min(1, (keysUntil - now) / 250);
    ctx.globalAlpha = fade;
    ctx.fillStyle = "rgba(0,0,0,0.75)";
    roundRect(x, y, w, h, 14);
    ctx.fill();
    ctx.fillStyle = "#fff";
    ctx.textBaseline = "middle";
    ctx.fillText(text, x + 18, y + h / 2 + 1);
    ctx.globalAlpha = 1;
  } else if (now >= keysUntil) {
    keys = [];
  }

  // Countdown
  if (countdown > 0) {
    const s = 150, x = area.x + area.w / 2 - s / 2, y = area.y + area.h / 2 - s / 2;
    ctx.fillStyle = "rgba(0,0,0,0.65)";
    roundRect(x, y, s, s, 28);
    ctx.fill();
    ctx.fillStyle = "#fff";
    ctx.font = `700 84px ${FONT}`;
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText(String(countdown), x + s / 2, y + s / 2 + 4);
    ctx.textAlign = "start";
  }
  requestAnimationFrame(frame);
}
requestAnimationFrame(frame);

listen("fx-area", (e) => { area = e.payload; });
listen("fx-countdown", (e) => { countdown = e.payload; });
listen("fx-click", (e) => ripples.push({ ...e.payload, t0: performance.now() }));
listen("fx-key", (e) => {
  const k = e.payload;
  const last = keys[keys.length - 1];
  if (k.typing && last && last.typing) last.text += k.text.length === 1 ? k.text.toLowerCase() : k.text;
  else keys.push(k.typing ? { ...k, text: k.text.length === 1 ? k.text.toLowerCase() : k.text } : k);
  if (keys.length > 4) keys = keys.slice(-4);
  keysUntil = performance.now() + 1600;
});
