// LocalShot video editor: trim, timed annotations (with fade), spotlight and blur.
// Annotation coordinates are video pixels; times are seconds in the source video.

import {
  PALETTE, WHITE, HANDLE_R, ACCENT, FONT, svg,
  rectBetween, maxX, maxY, midX, midY, inset, contains, dist, clone, font,
  textSize, bounds, hitAnnotation, isLine, pad, cornerHandles, scaled, scaleAroundCenter,
  roundRect, drawAnnotation,
} from "./shapes.js";

const T = window.__TAURI__;
const invoke = T.core.invoke;
const params = new URLSearchParams(location.hash.slice(1));
const source = params.get("path") || "";
const mediaUrl = params.get("url") || "";
const fresh = params.get("fresh") === "1";

const video = document.getElementById("video");
const canvas = document.getElementById("canvas");
const ctx = canvas.getContext("2d");
const strip = document.getElementById("strip");
const sctx = strip.getContext("2d");
const lanes = document.getElementById("lanes");
const lctx = lanes.getContext("2d");
const lanesWrap = document.getElementById("lanesWrap");
const fadeBox = document.getElementById("fade");
const statusEl = document.getElementById("status");
const exportBtn = document.getElementById("export");
const playBtn = document.getElementById("play");
const timeEl = document.getElementById("time");

const TOOLS = [
  ["move", "move", "Move (V)"], ["arrow", "arrow", "Arrow (A)"], ["line", "line", "Line (L)"],
  ["rect", "rect", "Box (R)"], ["pen", "pen", "Pen (P)"], ["marker", "marker", "Marker (M)"],
  ["text", "text", "Text (T)"], ["spotlight", "spotlight", "Spotlight (S)"], ["blur", "blur", "Blur (B)"],
];
const SHORTCUTS = { v: "move", a: "arrow", l: "line", r: "rect", p: "pen", m: "marker", t: "text", s: "spotlight", b: "blur" };
const ORDER = { blur: 0, spotlight: 1, shape: 2 };
const INSET = 12;
const ROW = 22;

const st = {
  duration: 1, vw: 1920, vh: 1080,
  trimStart: 0, trimEnd: 1,
  items: [],            // {id, kind: "shape"|"spotlight"|"blur", shape, start, end, fade}
  selected: null,       // id
  tool: "arrow",
  colorIndex: 0,
  lineWidth: 6,
  fontSize: 48,
  history: [],
  drag: null,
  drawing: null,
  editor: null, editorOrigin: null, editing: null,
  thumbs: [],
  wheelAcc: 0, lastScroll: null,
  nextId: 1,
};

// MARK: - Helpers

const now = () => video.currentTime || 0;
const item = (id) => st.items.find((i) => i.id === id);
const fmt = (t) => {
  t = Math.max(0, t);
  return `${Math.floor(t / 60)}:${(t % 60).toFixed(1).padStart(4, "0")}`;
};

function opacity(it, t) {
  if (t < it.start || t > it.end) return 0;
  if (!it.fade) return 1;
  const d = Math.min(0.35, (it.end - it.start) / 3);
  return d > 0 ? Math.max(0, Math.min(1, (t - it.start) / d, (it.end - t) / d)) : 1;
}

function pushHistory() {
  st.history.push(st.items.map((i) => ({ ...i, shape: clone(i.shape) })));
  if (st.history.length > 200) st.history.shift();
}

function undo() {
  if (st.editor) { cancelText(); return; }
  const prev = st.history.pop();
  if (!prev) return;
  st.items = prev;
  if (st.selected && !item(st.selected)) st.selected = null;
  refresh();
}

function newRange() {
  let start = Math.min(Math.max(now(), st.trimStart), st.trimEnd);
  if (st.trimEnd - start < 0.5) start = Math.max(st.trimStart, st.trimEnd - 3);
  return [start, Math.min(st.trimEnd, start + 3)];
}

// MARK: - Video geometry

function videoRect() {
  const W = canvas.clientWidth, H = canvas.clientHeight;
  const k = Math.min(W / st.vw, H / st.vh);
  const w = st.vw * k, h = st.vh * k;
  return { x: (W - w) / 2, y: (H - h) / 2, w, h, k };
}
const toVideo = (p) => {
  const r = videoRect();
  return { x: (p.x - r.x) / r.k, y: (p.y - r.y) / r.k };
};
const toView = (p) => {
  const r = videoRect();
  return { x: r.x + p.x * r.k, y: r.y + p.y * r.k };
};
const clampVideo = (p) => ({ x: Math.min(Math.max(p.x, 0), st.vw), y: Math.min(Math.max(p.y, 0), st.vh) });
const viewRectOf = (b) => {
  const r = videoRect();
  return { x: r.x + b.x * r.k, y: r.y + b.y * r.k, w: b.w * r.k, h: b.h * r.k };
};

// MARK: - Drawing on the video

function resizeCanvas(c) {
  const dpr = devicePixelRatio;
  const w = Math.round(c.clientWidth * dpr), h = Math.round(c.clientHeight * dpr);
  if (c.width !== w || c.height !== h) { c.width = w; c.height = h; }
}

function renderCanvas() {
  resizeCanvas(canvas);
  const dpr = devicePixelRatio;
  const r = videoRect();
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, canvas.clientWidth, canvas.clientHeight);
  const t = now();
  const all = st.drawing ? [...st.items, st.drawing] : st.items;
  const sorted = [...all].sort((a, b) => ORDER[a.kind] - ORDER[b.kind]);

  ctx.save();
  ctx.beginPath();
  ctx.rect(r.x, r.y, r.w, r.h);
  ctx.clip();
  for (const it of sorted) {
    if (it.id === st.editing) continue;
    let a = opacity(it, t);
    if (it.id === st.selected || it === st.drawing) a = Math.max(a, 0.5);
    if (a <= 0.01) continue;
    ctx.save();
    ctx.globalAlpha = a;
    const vr = viewRectOf(bounds(it.shape));
    if (it.kind === "spotlight") {
      ctx.beginPath();
      ctx.rect(r.x, r.y, r.w, r.h);
      ctx.rect(vr.x, vr.y, vr.w, vr.h);
      ctx.fillStyle = "rgba(0,0,0,0.6)";
      ctx.fill("evenodd");
    } else if (it.kind === "blur") {
      // Real blur of the current frame when the engine supports canvas filters;
      // the export always applies a real blur.
      let blurred = false;
      if ("filter" in ctx && vr.w > 2 && vr.h > 2) {
        try {
          ctx.save();
          ctx.beginPath();
          ctx.rect(vr.x, vr.y, vr.w, vr.h);
          ctx.clip();
          ctx.filter = `blur(${Math.max(6, Math.min(vr.w, vr.h) / 10)}px)`;
          ctx.drawImage(video, r.x, r.y, r.w, r.h);
          ctx.restore();
          blurred = ctx.filter !== undefined;
        } catch (_) { ctx.restore(); }
      }
      if (!blurred) {
        ctx.fillStyle = "rgba(140,140,140,0.85)";
        ctx.fillRect(vr.x, vr.y, vr.w, vr.h);
      }
      ctx.strokeStyle = "rgba(255,255,255,0.5)";
      ctx.setLineDash([4, 3]);
      ctx.strokeRect(vr.x + 0.5, vr.y + 0.5, vr.w - 1, vr.h - 1);
    } else {
      ctx.setTransform(dpr * r.k, 0, 0, dpr * r.k, dpr * r.x, dpr * r.y);
      drawAnnotation(ctx, it.shape);
    }
    ctx.restore();
  }

  const sel = st.selected && item(st.selected);
  if (sel && sel.id !== st.editing) {
    if (isLine(sel.shape) && sel.kind === "shape") {
      for (const p of sel.shape.points) {
        const v = toView(p);
        ctx.beginPath();
        ctx.arc(v.x, v.y, 5, 0, Math.PI * 2);
        ctx.fillStyle = "#fff";
        ctx.fill();
        ctx.lineWidth = 2;
        ctx.strokeStyle = ACCENT;
        ctx.stroke();
      }
    } else {
      const box = selectionBox(sel);
      ctx.setLineDash([4, 3]);
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = ACCENT;
      ctx.strokeRect(box.x, box.y, box.w, box.h);
      ctx.setLineDash([]);
      for (const c of corners(box)) {
        ctx.fillStyle = "#fff";
        ctx.fillRect(c.x - 4.5, c.y - 4.5, 9, 9);
        ctx.strokeStyle = ACCENT;
        ctx.lineWidth = 1.5;
        ctx.strokeRect(c.x - 4.5, c.y - 4.5, 9, 9);
      }
    }
  }
  ctx.restore();
}

function selectionBox(it) {
  const k = videoRect().k;
  const p = Math.max(4, (it.shape.width * k) / 2 + 3);
  return inset(viewRectOf(bounds(it.shape)), -p);
}
const corners = (r) => [{ x: r.x, y: r.y }, { x: maxX(r), y: r.y }, { x: r.x, y: maxY(r) }, { x: maxX(r), y: maxY(r) }];

// MARK: - Trim strip

const xOf = (t, w) => INSET + (t / st.duration) * (w - INSET * 2);
const tOf = (x, w) => Math.min(st.duration, Math.max(0, ((x - INSET) / (w - INSET * 2)) * st.duration));

function renderStrip() {
  resizeCanvas(strip);
  const dpr = devicePixelRatio, W = strip.clientWidth, H = strip.clientHeight;
  sctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  sctx.fillStyle = "#1f1f21";
  sctx.fillRect(0, 0, W, H);
  const track = { x: INSET, y: 6, w: W - INSET * 2, h: H - 12 };
  if (st.thumbs.length) {
    sctx.save();
    sctx.beginPath();
    sctx.rect(track.x, track.y, track.w, track.h);
    sctx.clip();
    const cw = track.w / st.thumbs.length;
    st.thumbs.forEach((img, i) => {
      const aw = track.h * (img.width / img.height);
      sctx.drawImage(img, track.x + i * cw + cw / 2 - aw / 2, track.y, aw, track.h);
    });
    sctx.restore();
  }
  const s = xOf(st.trimStart, W), e = xOf(st.trimEnd, W);
  sctx.fillStyle = "rgba(0,0,0,0.65)";
  sctx.fillRect(track.x, track.y, Math.max(0, s - track.x), track.h);
  sctx.fillRect(e, track.y, Math.max(0, maxX(track) - e), track.h);
  sctx.strokeStyle = "#ffd60a";
  sctx.lineWidth = 3;
  roundRect(sctx, s + 1.5, track.y + 1.5, Math.max(1, e - s - 3), track.h - 3, 4);
  sctx.stroke();
  sctx.fillStyle = "#ffd60a";
  for (const hx of [s, e]) {
    roundRect(sctx, hx - 5, track.y - 3, 10, track.h + 6, 3);
    sctx.fill();
  }
  sctx.fillStyle = "#ff3b30";
  sctx.fillRect(xOf(now(), W) - 1, 0, 2, H);
}

function loadThumbnails() {
  const N = 14;
  const v = document.createElement("video");
  v.muted = true;
  v.preload = "auto";
  v.src = video.src;
  let i = 0;
  const next = () => {
    if (i >= N) { v.removeAttribute("src"); v.load(); return; }
    v.currentTime = (st.duration * (i + 0.5)) / N;
  };
  v.addEventListener("seeked", () => {
    const c = document.createElement("canvas");
    c.height = 90;
    c.width = Math.round(90 * (v.videoWidth / v.videoHeight || 16 / 9));
    try { c.getContext("2d").drawImage(v, 0, 0, c.width, c.height); } catch (_) { /* ignore */ }
    st.thumbs.push(c);
    renderStrip();
    i++;
    next();
  });
  v.addEventListener("loadeddata", next, { once: true });
}

let stripDrag = null;
strip.addEventListener("pointerdown", (e) => {
  strip.setPointerCapture(e.pointerId);
  const W = strip.clientWidth, x = e.offsetX;
  if (Math.abs(x - xOf(st.trimStart, W)) <= 10) stripDrag = "start";
  else if (Math.abs(x - xOf(st.trimEnd, W)) <= 10) stripDrag = "end";
  else { stripDrag = "scrub"; pause(); seek(tOf(x, W)); }
});
strip.addEventListener("pointermove", (e) => {
  const W = strip.clientWidth, x = e.offsetX;
  if (!stripDrag) {
    const near = Math.abs(x - xOf(st.trimStart, W)) <= 10 || Math.abs(x - xOf(st.trimEnd, W)) <= 10;
    strip.style.cursor = near ? "ew-resize" : "pointer";
    return;
  }
  const t = tOf(x, W);
  if (stripDrag === "start") { st.trimStart = Math.min(Math.max(0, t), st.trimEnd - 0.3); pause(); seek(st.trimStart); }
  else if (stripDrag === "end") { st.trimEnd = Math.max(Math.min(st.duration, t), st.trimStart + 0.3); pause(); seek(st.trimEnd); }
  else seek(t);
});
strip.addEventListener("pointerup", () => { stripDrag = null; });

// MARK: - Timing lanes

function renderLanes() {
  const rows = st.items.length;
  lanes.style.height = `${Math.max(lanesWrap.clientHeight, rows * ROW + 10)}px`;
  resizeCanvas(lanes);
  const dpr = devicePixelRatio, W = lanes.clientWidth, H = lanes.clientHeight;
  lctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  lctx.fillStyle = "#1f1f21";
  lctx.fillRect(0, 0, W, H);
  if (!rows) {
    lctx.font = `500 13px ${FONT}`;
    lctx.fillStyle = "#b4b4b4";
    lctx.fillText("Annotations you draw appear here. Drag a bar to change when it shows, or drag its ends to make it longer or shorter.", INSET, 22);
  }
  lctx.font = `500 11px ${FONT}`;
  lctx.fillStyle = "rgba(0,0,0,0.35)";
  lctx.fillRect(0, 0, xOf(st.trimStart, W), H);
  lctx.fillRect(xOf(st.trimEnd, W), 0, W - xOf(st.trimEnd, W), H);

  st.items.forEach((it, row) => {
    const r = barRect(row, it, W);
    const fill = it.kind === "spotlight" ? "#8e8e93" : it.kind === "blur" ? "#af52de" : it.shape.color;
    lctx.save();
    roundRect(lctx, r.x, r.y, r.w, r.h, 5);
    lctx.fillStyle = fill;
    lctx.globalAlpha = 0.88;
    lctx.fill();
    lctx.globalAlpha = 1;
    if (it.fade) {
      const f = Math.min(16, r.w / 3);
      for (const [x0, x1] of [[r.x, r.x + f], [maxX(r), maxX(r) - f]]) {
        const g = lctx.createLinearGradient(x0, 0, x1, 0);
        g.addColorStop(0, "rgba(31,31,33,0.85)");
        g.addColorStop(1, "rgba(31,31,33,0)");
        lctx.fillStyle = g;
        lctx.fillRect(Math.min(x0, x1), r.y, f, r.h);
      }
    }
    if (it.id === st.selected) {
      lctx.lineWidth = 2;
      lctx.strokeStyle = "#fff";
      roundRect(lctx, r.x, r.y, r.w, r.h, 5);
      lctx.stroke();
    }
    lctx.beginPath();
    lctx.rect(r.x + 6, r.y, Math.max(0, r.w - 12), r.h);
    lctx.clip();
    const light = it.kind === "shape" && ["#ffcc00", "#ffffff", "#34c759"].includes(it.shape.color);
    lctx.fillStyle = light ? "#000" : "#fff";
    lctx.textBaseline = "middle";
    lctx.fillText(`${label(it)}  ${(it.end - it.start).toFixed(1)}s`, r.x + 8, r.y + r.h / 2 + 0.5);
    lctx.restore();
  });
  lctx.fillStyle = "#ff3b30";
  lctx.fillRect(xOf(now(), W) - 1, 0, 2, H);
}

function label(it) {
  if (it.kind !== "shape") return it.kind === "blur" ? "Blur" : "Spotlight";
  const names = { pen: "Pen", line: "Line", arrow: "Arrow", rect: "Box", marker: "Marker" };
  return it.shape.tool === "text" ? `“${it.shape.text}”` : names[it.shape.tool];
}

function barRect(row, it, W) {
  const x = xOf(it.start, W);
  return { x, y: 6 + row * ROW, w: Math.max(6, xOf(it.end, W) - x), h: ROW - 5 };
}

let laneDrag = null;
lanes.addEventListener("pointerdown", (e) => {
  const W = lanes.clientWidth;
  const row = Math.floor((e.offsetY - 6) / ROW);
  const it = st.items[row];
  if (!it) { st.selected = null; refresh(); return; }
  const r = barRect(row, it, W);
  if (e.offsetX < r.x - 6 || e.offsetX > maxX(r) + 6) { st.selected = null; refresh(); return; }
  lanes.setPointerCapture(e.pointerId);
  pause();
  st.selected = it.id;
  syncFade();
  pushHistory();
  const mode = Math.abs(e.offsetX - r.x) <= 6 ? "start" : Math.abs(e.offsetX - maxX(r)) <= 6 ? "end" : "move";
  laneDrag = { id: it.id, mode, x0: e.offsetX, start: it.start, end: it.end };
  if (mode === "move" && (now() < it.start || now() > it.end)) seek(it.start);
  refresh();
});
lanes.addEventListener("pointermove", (e) => {
  const W = lanes.clientWidth;
  if (!laneDrag) {
    const row = Math.floor((e.offsetY - 6) / ROW), it = st.items[row];
    if (it) {
      const r = barRect(row, it, W);
      const edge = Math.abs(e.offsetX - r.x) <= 6 || Math.abs(e.offsetX - maxX(r)) <= 6;
      lanes.style.cursor = edge ? "ew-resize" : contains(inset(r, -6), { x: e.offsetX, y: e.offsetY }) ? "grab" : "default";
    } else lanes.style.cursor = "default";
    return;
  }
  const it = item(laneDrag.id);
  if (!it) return;
  const dt = ((e.offsetX - laneDrag.x0) / (W - INSET * 2)) * st.duration;
  if (laneDrag.mode === "move") {
    const len = laneDrag.end - laneDrag.start;
    it.start = Math.min(Math.max(0, laneDrag.start + dt), st.duration - len);
    it.end = it.start + len;
    seek(it.start);
  } else if (laneDrag.mode === "start") {
    it.start = Math.min(Math.max(0, laneDrag.start + dt), it.end - 0.2);
    seek(it.start);
  } else {
    it.end = Math.max(Math.min(st.duration, laneDrag.end + dt), it.start + 0.2);
    seek(it.end);
  }
  refresh();
});
lanes.addEventListener("pointerup", () => {
  if (laneDrag) {
    const it = item(laneDrag.id);
    if (it && it.start === laneDrag.start && it.end === laneDrag.end) st.history.pop();
  }
  laneDrag = null;
});

// MARK: - Drawing / editing on the video

function hit(v) {
  const t = now();
  for (let i = st.items.length - 1; i >= 0; i--) {
    const it = st.items[i];
    if (opacity(it, t) <= 0 && it.id !== st.selected) continue;
    if (it.kind === "shape" ? hitAnnotation(it.shape, v) : contains(inset(bounds(it.shape), -6), v)) return it.id;
  }
  return null;
}

const pointOf = (e) => ({ x: e.offsetX, y: e.offsetY });

canvas.addEventListener("pointerdown", (e) => {
  if (e.button !== 0) return;
  canvas.setPointerCapture(e.pointerId);
  if (st.editor) { commitText(); return; }
  const p = pointOf(e);
  const v = clampVideo(toVideo(p));
  pause();

  // Handles of the selected annotation
  const sel = st.selected && item(st.selected);
  if (sel) {
    if (sel.kind === "shape" && isLine(sel.shape)) {
      const k = sel.shape.points.findIndex((q) => dist(toView(q), p) <= HANDLE_R);
      if (k >= 0) { pushHistory(); st.drag = { type: "endpoint", id: sel.id, k, orig: { ...sel.shape.points[k] } }; return; }
    } else {
      const c = corners(selectionBox(sel)).findIndex((q) => dist(q, p) <= HANDLE_R);
      if (c >= 0) { pushHistory(); st.drag = { type: "corner", id: sel.id, c, orig: clone(sel.shape), start: v }; return; }
    }
  }

  const tool = st.tool;
  const grab = hit(v);
  if (tool === "move" || (grab && tool !== "pen" && tool !== "marker")) {
    if (grab) {
      st.selected = grab;
      syncFade();
      pushHistory();
      st.drag = { type: "move", id: grab, orig: item(grab).shape.points.map((q) => ({ ...q })), start: v };
      canvas.style.cursor = "grabbing";
    } else {
      st.selected = null;
    }
    refresh();
    return;
  }
  st.selected = null;
  if (tool === "text") { beginText(v); return; }

  const [start, end] = newRange();
  const id = st.nextId++;
  if (tool === "spotlight" || tool === "blur") {
    st.drawing = { id, kind: tool, shape: { tool: "rect", color: "#000000", width: 0, points: [v, { ...v }], text: "", fontSize: 0 }, start, end, fade: fadeBox.checked };
  } else {
    const freehand = tool === "pen" || tool === "marker";
    st.drawing = {
      id, kind: "shape", start, end, fade: fadeBox.checked,
      shape: {
        tool, color: PALETTE[st.colorIndex], width: tool === "marker" ? st.lineWidth * 4 : st.lineWidth,
        points: freehand ? [v] : [v, { ...v }], text: "", fontSize: st.fontSize,
      },
    };
  }
  st.drag = { type: "draw" };
  refresh();
});

canvas.addEventListener("pointermove", (e) => {
  const p = pointOf(e);
  const v = clampVideo(toVideo(p));
  const d = st.drag;
  if (!d) { hoverCursor(p, v); return; }
  if (d.type === "draw" && st.drawing) {
    const sh = st.drawing.shape;
    if (sh.tool === "pen" || sh.tool === "marker") sh.points.push(v);
    else if (e.shiftKey && sh.tool === "rect") {
      const a = sh.points[0], dx = v.x - a.x, dy = v.y - a.y, m = Math.max(Math.abs(dx), Math.abs(dy));
      sh.points[1] = clampVideo({ x: a.x + Math.sign(dx || 1) * m, y: a.y + Math.sign(dy || 1) * m });
    } else if (e.shiftKey && isLine(sh)) {
      const a = sh.points[0], step = Math.PI / 4;
      const ang = Math.round(Math.atan2(v.y - a.y, v.x - a.x) / step) * step, len = dist(a, v);
      sh.points[1] = clampVideo({ x: a.x + len * Math.cos(ang), y: a.y + len * Math.sin(ang) });
    } else sh.points[1] = v;
  } else if (d.type === "move") {
    const it = item(d.id);
    it.shape.points = d.orig.map((q) => ({ x: q.x + v.x - d.start.x, y: q.y + v.y - d.start.y }));
  } else if (d.type === "endpoint") {
    item(d.id).shape.points[d.k] = v;
  } else if (d.type === "corner") {
    const it = item(d.id);
    const b = bounds(d.orig);
    const cs = corners(b);
    const moving = cs[d.c], anchor = cs[3 - d.c];
    const target = clampVideo({ x: moving.x + v.x - d.start.x, y: moving.y + v.y - d.start.y });
    const ratio = (n, o, a) => {
      const span = o - a;
      if (Math.abs(span) <= 1) return 1;
      return Math.max((n - a) / span, 8 / Math.abs(span));
    };
    let sx = ratio(target.x, moving.x, anchor.x), sy = ratio(target.y, moving.y, anchor.y);
    if (b.w <= 1) sx = sy;
    if (b.h <= 1) sy = sx;
    if (d.orig.tool === "text" || e.shiftKey) { const k = Math.abs(sx - 1) > Math.abs(sy - 1) ? sx : sy; sx = k; sy = k; }
    it.shape = scaled(d.orig, anchor, sx, sy);
  }
  refresh();
});

canvas.addEventListener("pointerup", () => {
  const d = st.drag;
  st.drag = null;
  if (!d) return;
  if (d.type === "draw" && st.drawing) {
    const it = st.drawing;
    st.drawing = null;
    const b = bounds(it.shape);
    const freehand = it.shape.tool === "pen" || it.shape.tool === "marker";
    const tiny = it.kind === "shape" ? !freehand && Math.max(b.w, b.h) < 4 : b.w < 8 || b.h < 8;
    if (!tiny) {
      pushHistory();
      st.items.push(it);
      st.selected = it.id;
    }
  } else if (d.type === "move") {
    const it = item(d.id);
    if (it && it.shape.points.every((q, j) => q.x === d.orig[j].x && q.y === d.orig[j].y)) st.history.pop();
  } else if (d.type === "endpoint") {
    const q = item(d.id)?.shape.points[d.k];
    if (q && q.x === d.orig.x && q.y === d.orig.y) st.history.pop();
  } else if (d.type === "corner") {
    const it = item(d.id);
    if (it && it.shape.fontSize === d.orig.fontSize && it.shape.points.every((q, j) => q.x === d.orig.points[j].x && q.y === d.orig.points[j].y)) st.history.pop();
  }
  canvas.style.cursor = "";
  refresh();
});

function hoverCursor(p, v) {
  const sel = st.selected && item(st.selected);
  if (sel) {
    const hs = sel.kind === "shape" && isLine(sel.shape) ? sel.shape.points.map(toView) : corners(selectionBox(sel));
    if (hs.some((h) => dist(h, p) <= HANDLE_R)) { canvas.style.cursor = "crosshair"; return; }
  }
  const grabbable = st.tool === "move" || (st.tool !== "pen" && st.tool !== "marker");
  if (grabbable && hit(v)) canvas.style.cursor = "grab";
  else canvas.style.cursor = st.tool === "move" ? "default" : st.tool === "text" ? "text" : "crosshair";
}

canvas.addEventListener("dblclick", (e) => {
  const v = toVideo(pointOf(e));
  const id = hit(v);
  const it = id && item(id);
  if (it && it.kind === "shape" && it.shape.tool === "text") editText(it);
});

canvas.addEventListener("wheel", (e) => {
  e.preventDefault();
  st.wheelAcc += -e.deltaY;
  if (Math.abs(st.wheelAcc) < (e.deltaMode === 0 ? 40 : 1)) return;
  const step = st.wheelAcc > 0 ? 1 : -1;
  st.wheelAcc = 0;
  const id = hit(toVideo(pointOf(e))) || st.selected;
  const it = id && item(id);
  if (!it) {
    st.lineWidth = Math.min(Math.max(1, st.lineWidth + step), 80);
    st.fontSize = Math.min(Math.max(10, st.fontSize + step * 4), 400);
    return;
  }
  const t = Date.now();
  if (st.lastScroll?.id !== id || t - st.lastScroll.t > 800) pushHistory();
  st.lastScroll = { id, t };
  st.selected = id;
  if (e.altKey || it.kind !== "shape") it.shape = scaleAroundCenter(it.shape, step > 0 ? 1.06 : 1 / 1.06);
  else if (it.shape.tool === "text") it.shape.fontSize = Math.min(Math.max(8, it.shape.fontSize + step * Math.max(2, st.vh / 200)), 600);
  else it.shape.width = Math.min(Math.max(1, it.shape.width + step * (it.shape.tool === "marker" ? 4 : Math.max(1, Math.round(st.vh / 720)))), 200);
  refresh();
}, { passive: false });

// MARK: - Text

function editText(it) {
  pushHistory();
  st.editing = it.id;
  st.selected = it.id;
  beginText(it.shape.points[0], it.shape.text, it.shape.color, it.shape.fontSize);
}

function beginText(v, text = "", color = PALETTE[st.colorIndex], size = st.fontSize) {
  const r = videoRect();
  const box = canvas.getBoundingClientRect();
  const input = document.createElement("input");
  input.className = "text-editor";
  input.value = text;
  input.style.left = `${box.left + r.x + v.x * r.k - 2}px`;
  input.style.top = `${box.top + r.y + v.y * r.k}px`;
  input.style.font = font(size * r.k);
  input.style.color = color;
  input.dataset.size = String(size);
  input.dataset.color = color;
  input.style.background = color.toLowerCase() === PALETTE[WHITE] ? "rgba(20,20,20,0.75)" : "rgba(255,255,255,0.75)";
  const fit = () => { input.style.width = `${Math.max(160, textSize({ text: input.value || " ", fontSize: size * r.k }).w + 24)}px`; };
  fit();
  input.addEventListener("input", fit);
  input.addEventListener("keydown", (e) => {
    e.stopPropagation();
    if (e.key === "Enter") { e.preventDefault(); commitText(); }
    else if (e.key === "Escape") { e.preventDefault(); cancelText(); }
  });
  document.body.appendChild(input);
  st.editor = input;
  st.editorOrigin = v;
  requestAnimationFrame(() => { input.focus(); input.setSelectionRange(input.value.length, input.value.length); });
  refresh();
}

function removeEditor() {
  const input = st.editor;
  if (!input) return null;
  st.editor = null;
  input.remove();
  return input;
}

function cancelText() {
  if (!removeEditor()) return;
  if (st.editing) { st.history.pop(); st.editing = null; }
  refresh();
}

function commitText() {
  const input = removeEditor();
  if (!input) return;
  const text = input.value;
  const color = input.dataset.color || PALETTE[st.colorIndex];
  const editingId = st.editing;
  st.editing = null;
  const empty = !text.trim();
  if (editingId) {
    const it = item(editingId);
    if (it && empty) { st.items = st.items.filter((i) => i.id !== editingId); st.selected = null; }
    else if (it) { it.shape.text = text; it.shape.color = color; st.selected = it.id; }
    refresh();
    return;
  }
  if (empty) { refresh(); return; }
  const [start, end] = newRange();
  const it = {
    id: st.nextId++, kind: "shape", start, end, fade: fadeBox.checked,
    shape: { tool: "text", color, width: 0, points: [st.editorOrigin], text, fontSize: Number(input.dataset.size) || st.fontSize },
  };
  pushHistory();
  st.items.push(it);
  st.selected = it.id;
  refresh();
}

// MARK: - Toolbar

function buildToolbar() {
  const tools = document.getElementById("tools");
  for (const [tool, icon, title] of TOOLS) {
    const b = document.createElement("button");
    b.innerHTML = svg(icon);
    b.title = title;
    b.dataset.tool = tool;
    b.addEventListener("click", () => setTool(tool));
    tools.appendChild(b);
  }
  const colors = document.getElementById("colors");
  PALETTE.forEach((c, i) => {
    const s = document.createElement("div");
    s.className = "swatch";
    s.style.background = c;
    s.title = "Colour";
    s.addEventListener("click", () => setColor(i));
    colors.appendChild(s);
  });
  fadeBox.addEventListener("change", () => {
    const it = st.selected && item(st.selected);
    if (it) { pushHistory(); it.fade = fadeBox.checked; refresh(); }
  });
  playBtn.addEventListener("click", togglePlay);
  exportBtn.addEventListener("click", exportVideo);
  const discardBtn = document.getElementById("discard");
  discardBtn.hidden = !fresh;
  discardBtn.addEventListener("click", async () => {
    video.pause();
    try {
      await invoke("discard_video", { path: source });
    } catch (err) {
      console.error(err);
    }
  });
  refreshToolbar();
}

function refreshToolbar() {
  document.querySelectorAll("#tools button").forEach((b) => b.classList.toggle("active", b.dataset.tool === st.tool));
  document.querySelectorAll(".swatch").forEach((s, i) => s.classList.toggle("active", i === st.colorIndex));
}

function setTool(tool) {
  commitText();
  st.tool = tool;
  if (tool !== "move") st.selected = null;
  refreshToolbar();
  refresh();
}

function setColor(i) {
  st.colorIndex = i;
  if (st.editor) { st.editor.style.color = PALETTE[i]; st.editor.dataset.color = PALETTE[i]; }
  const it = st.selected && item(st.selected);
  if (it && it.kind === "shape" && !st.editor) { pushHistory(); it.shape.color = PALETTE[i]; }
  refreshToolbar();
  refresh();
}

function syncFade() {
  const it = st.selected && item(st.selected);
  if (it) fadeBox.checked = it.fade;
}

// MARK: - Playback

function togglePlay() {
  if (!video.paused) { pause(); return; }
  if (now() >= st.trimEnd - 0.05 || now() < st.trimStart) video.currentTime = st.trimStart;
  video.play();
  playBtn.innerHTML = svg("pause");
  loop();
}

function pause() {
  video.pause();
  playBtn.innerHTML = svg("play");
}

function seek(t) {
  video.currentTime = Math.min(Math.max(0, t), st.duration);
  refresh();
}

function loop() {
  if (video.paused) { refresh(); return; }
  if (now() >= st.trimEnd) { pause(); video.currentTime = st.trimEnd; refresh(); return; }
  refresh();
  requestAnimationFrame(loop);
}

function refresh() {
  renderCanvas();
  renderStrip();
  renderLanes();
  timeEl.textContent = `${fmt(now())} / ${fmt(st.duration)}   ·   trimmed ${fmt(st.trimEnd - st.trimStart)}`;
}

// MARK: - Keyboard

window.addEventListener("keydown", (e) => {
  if (st.editor) return;
  const mod = e.ctrlKey || e.metaKey;
  if (mod && e.key.toLowerCase() === "z") { e.preventDefault(); undo(); return; }
  if (mod && e.key.toLowerCase() === "e") { e.preventDefault(); exportVideo(); return; }
  if (mod) return;
  switch (e.key) {
    case " ": e.preventDefault(); togglePlay(); return;
    case "ArrowLeft": e.preventDefault(); pause(); seek(now() - (e.shiftKey ? 1 : 1 / 30)); return;
    case "ArrowRight": e.preventDefault(); pause(); seek(now() + (e.shiftKey ? 1 : 1 / 30)); return;
    case "Escape": st.selected = null; refresh(); return;
    case "Delete":
    case "Backspace":
      if (st.selected) { pushHistory(); st.items = st.items.filter((i) => i.id !== st.selected); st.selected = null; refresh(); }
      return;
  }
  const t = SHORTCUTS[e.key.toLowerCase()];
  if (t) setTool(t);
});

// MARK: - Export

function pngBase64(c) {
  return new Promise((resolve) => c.toBlob(async (blob) => {
    const bytes = new Uint8Array(await blob.arrayBuffer());
    let bin = "";
    for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
    resolve(btoa(bin));
  }, "image/png"));
}

/** Each annotation becomes a transparent PNG (or a rectangle to blur) plus its time range. */
async function renderExportItems() {
  const out = [];
  const sorted = [...st.items].sort((a, b) => ORDER[a.kind] - ORDER[b.kind]);
  for (const it of sorted) {
    const b = bounds(it.shape);
    const base = { start: it.start, end: it.end, fade: it.fade };
    if (it.kind === "blur") {
      const r = { x: Math.max(0, Math.round(b.x)), y: Math.max(0, Math.round(b.y)) };
      out.push({ ...base, kind: "blur", x: r.x, y: r.y, w: Math.round(Math.min(b.w, st.vw - r.x)), h: Math.round(Math.min(b.h, st.vh - r.y)), png: null });
      continue;
    }
    let x, y, w, h;
    const c = document.createElement("canvas");
    if (it.kind === "spotlight") {
      x = 0; y = 0; w = st.vw; h = st.vh;
      c.width = w; c.height = h;
      const g = c.getContext("2d");
      g.fillStyle = "rgba(0,0,0,0.6)";
      g.fillRect(0, 0, w, h);
      g.clearRect(b.x, b.y, b.w, b.h);
    } else {
      const p = Math.max(24, it.shape.width * 5);
      x = Math.max(0, Math.floor(b.x - p)); y = Math.max(0, Math.floor(b.y - p));
      w = Math.min(st.vw, Math.ceil(maxX(b) + p)) - x; h = Math.min(st.vh, Math.ceil(maxY(b) + p)) - y;
      if (w < 2 || h < 2) continue;
      c.width = w; c.height = h;
      const g = c.getContext("2d");
      g.translate(-x, -y);
      drawAnnotation(g, it.shape);
    }
    out.push({ ...base, kind: "image", x, y, w, h, png: await pngBase64(c) });
  }
  return out;
}

async function exportVideo() {
  if (exportBtn.disabled) return;
  commitText();
  pause();
  exportBtn.disabled = true;
  exportBtn.textContent = "Exporting…";
  statusEl.textContent = "";
  try {
    const items = await renderExportItems();
    const path = await invoke("export_video", { source, start: st.trimStart, end: st.trimEnd, items });
    const name = path.split(/[\\/]/).pop();
    statusEl.innerHTML = "";
    statusEl.append(`Saved ${name} · `);
    const a = document.createElement("a");
    a.textContent = "Show in folder";
    a.onclick = () => invoke("reveal_file", { path });
    statusEl.append(a);
    invoke("reveal_file", { path });
  } catch (err) {
    console.error(err);
    statusEl.textContent = "Export failed";
    alert(`Couldn't export the video:\n\n${err}`);
  }
  exportBtn.disabled = false;
  exportBtn.textContent = "Export MP4";
}

// MARK: - Start

function start() {
  buildToolbar();
  playBtn.innerHTML = svg("play");
  video.src = mediaUrl || T.core.convertFileSrc(source);
  video.addEventListener("loadedmetadata", () => {
    st.duration = Math.max(0.1, video.duration || 1);
    st.trimEnd = st.duration;
    st.vw = video.videoWidth || 1920;
    st.vh = video.videoHeight || 1080;
    st.lineWidth = Math.max(3, Math.round(st.vh / 150));
    st.fontSize = Math.max(18, Math.round(st.vh / 20));
    video.currentTime = 0;
    loadThumbnails();
    refresh();
  });
  video.addEventListener("seeked", refresh);
  video.addEventListener("error", () => {
    statusEl.textContent = "This video can't be played here.";
    alert("LocalShot couldn't play this video.\n\nOn Linux, install the GStreamer video plugins (for example: sudo apt install gstreamer1.0-libav gstreamer1.0-plugins-good). Exporting may still work.");
  });
  addEventListener("resize", refresh);
}

start();

// Exposed for automated tests.
window.__editor = { st, refresh, renderExportItems };
