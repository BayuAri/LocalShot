// LocalShot image editor: long screenshots and any image opened with Edit Image….
// Scroll through it, annotate it, then copy or save. Annotation coordinates are image
// pixels. Normal images fit the window; tall ones fit its width and scroll.
//
// Tall images are kept as bands of at most TILE rows (one big canvas or texture
// would hit browser limits), and exported the same way: each band is rendered with
// its annotations and sent to the app, which puts the bands back together.

import {
  PALETTE, WHITE, HANDLE_R, ACCENT, svg,
  maxX, maxY, inset, contains, dist, clone, font,
  textSize, bounds, hitAnnotation, isLine, scaled, scaleAroundCenter, drawAnnotation,
} from "./shapes.js";

const T = window.__TAURI__;
const invoke = T.core.invoke;
const params = new URLSearchParams(location.hash.slice(1));
const id = Number(params.get("id") || 0);
const screenScale = Math.max(0.5, Number(params.get("scale") || 1));

const TILE = 2048;
const PAD = 20;
const TOOLS = [
  ["move", "move", "Move (V)"], ["arrow", "arrow", "Arrow (A)"], ["line", "line", "Line (L)"],
  ["rect", "rect", "Box (R)"], ["pen", "pen", "Pen (P)"], ["marker", "marker", "Marker (M)"],
  ["text", "text", "Text (T)"], ["spotlight", "spotlight", "Spotlight (S)"], ["blur", "blur", "Blur (B)"],
  ["crop", "crop", "Crop (C): drag the part to keep, then Enter"],
];
const SHORTCUTS = { v: "move", a: "arrow", l: "line", r: "rect", p: "pen", m: "marker", t: "text", s: "spotlight", b: "blur", c: "crop" };
const ORDER = { blur: 0, spotlight: 1, shape: 2 };

const scroller = document.getElementById("scroller");
const spacer = document.getElementById("spacer");
const canvas = document.getElementById("view");
const ctx = canvas.getContext("2d");
const statusEl = document.getElementById("status");

const st = {
  w: 1, h: 1,
  tiles: [],             // [{y, h, bitmap}]
  items: [],             // {id, kind: "shape"|"spotlight"|"blur", shape}
  selected: null,
  tool: "arrow",
  colorIndex: 0,
  lineWidth: Math.round(4 * screenScale),
  fontSize: Math.round(24 * screenScale),
  history: [],
  ox: 0, oy: 0,          // crop: where the kept part starts in the original image
  cropDraft: null,       // crop being chosen, image coordinates
  drag: null,
  drawing: null,
  editor: null, editorOrigin: null, editing: null,
  lastWheel: null,
  nextId: 1,
  busy: false,
};

const item = (i) => st.items.find((x) => x.id === i);

function pushHistory() {
  st.history.push({
    items: st.items.map((i) => ({ ...i, shape: clone(i.shape) })),
    ox: st.ox, oy: st.oy, w: st.w, h: st.h,
  });
  if (st.history.length > 200) st.history.shift();
}

function undo() {
  if (st.editor) { cancelText(); return; }
  if (st.cropDraft) { cancelCrop(); return; }
  const prev = st.history.pop();
  if (!prev) return;
  const cropped = prev.w !== st.w || prev.h !== st.h || prev.ox !== st.ox || prev.oy !== st.oy;
  st.items = prev.items;
  Object.assign(st, { ox: prev.ox, oy: prev.oy, w: prev.w, h: prev.h });
  if (st.selected && !item(st.selected)) st.selected = null;
  if (cropped) { status(""); scroller.scrollTop = 0; }
  render();
}

// MARK: - Crop

/** Keep only `r` (image coordinates); annotations move with the image. Undoable. */
function applyCrop() {
  const r = st.cropDraft;
  st.cropDraft = null;
  refreshCropButton();
  if (!r || r.w < 4 || r.h < 4) { render(); return; }
  const x = Math.round(r.x), y = Math.round(r.y);
  const w = Math.round(Math.min(r.w, st.w - x)), h = Math.round(Math.min(r.h, st.h - y));
  pushHistory();
  st.ox += x;
  st.oy += y;
  st.w = w;
  st.h = h;
  for (const it of st.items) {
    it.shape.points = it.shape.points.map((q) => ({ x: q.x - x, y: q.y - y }));
    delete it._pix;
  }
  st.selected = null;
  scroller.scrollTop = 0;
  status("Cropped");
  render();
}

function cancelCrop() {
  st.cropDraft = null;
  refreshCropButton();
  render();
}

function refreshCropButton() {
  document.getElementById("apply-crop").hidden = !st.cropDraft;
}

function drawCropDraft() {
  const r = st.cropDraft;
  if (!r) return;
  const W = canvas.clientWidth, H = canvas.clientHeight;
  const v = viewRectOf(r);
  ctx.save();
  ctx.beginPath();
  ctx.rect(0, 0, W, H);
  ctx.rect(v.x, v.y, v.w, v.h);
  ctx.fillStyle = "rgba(0,0,0,0.55)";
  ctx.fill("evenodd");
  ctx.strokeStyle = "#fff";
  ctx.lineWidth = 1.5;
  ctx.setLineDash([6, 4]);
  ctx.strokeRect(v.x + 0.5, v.y + 0.5, v.w - 1, v.h - 1);
  ctx.setLineDash([]);
  const label = `${Math.round(r.w)} × ${Math.round(r.h)}  ·  Enter to crop · Esc to cancel`;
  ctx.font = "600 12px system-ui, sans-serif";
  const tw = ctx.measureText(label).width + 16;
  const ly = v.y > 30 ? v.y - 28 : v.y + 6;
  ctx.fillStyle = "rgba(0,0,0,0.75)";
  ctx.fillRect(v.x, ly, tw, 22);
  ctx.fillStyle = "#fff";
  ctx.fillText(label, v.x + 8, ly + 15);
  ctx.restore();
}

// MARK: - Geometry

/** A tall image (a long screenshot) scrolls; anything else fits the window. */
const isTall = () => st.h > st.w * 2.2;

/** CSS pixels per image pixel: fit, never above 1 image pixel per device pixel. */
function zoom() {
  const availW = Math.max(100, scroller.clientWidth - PAD * 2);
  const availH = Math.max(100, scroller.clientHeight - PAD * 2);
  const fit = isTall() ? availW / st.w : Math.min(availW / st.w, availH / st.h);
  return Math.min(1 / devicePixelRatio, fit);
}

function view() {
  const z = zoom();
  const contentW = st.w * z;
  const ox = Math.max(PAD, (scroller.clientWidth - contentW) / 2) - scroller.scrollLeft;
  const oy = Math.max(PAD, (scroller.clientHeight - st.h * z) / 2) - scroller.scrollTop;
  return { z, ox, oy };
}

const toImage = (p) => { const v = view(); return { x: (p.x - v.ox) / v.z, y: (p.y - v.oy) / v.z }; };
const toView = (p) => { const v = view(); return { x: v.ox + p.x * v.z, y: v.oy + p.y * v.z }; };
const clampImg = (p) => ({ x: Math.min(Math.max(p.x, 0), st.w), y: Math.min(Math.max(p.y, 0), st.h) });
const viewRectOf = (b) => { const v = view(); return { x: v.ox + b.x * v.z, y: v.oy + b.y * v.z, w: b.w * v.z, h: b.h * v.z }; };

function layout() {
  const z = zoom();
  spacer.style.width = `${Math.ceil(st.w * z + PAD * 2)}px`;
  spacer.style.height = `${Math.ceil(st.h * z + PAD * 2)}px`;
  const dpr = devicePixelRatio;
  const w = scroller.clientWidth, h = scroller.clientHeight;
  canvas.style.width = `${w}px`;
  canvas.style.height = `${h}px`;
  if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
    canvas.width = Math.round(w * dpr);
    canvas.height = Math.round(h * dpr);
  }
}

// MARK: - Drawing

/** Draw image rows [ry, ry + rh) of columns [rx, rx + rw) into the destination rect. */
function drawRegion(c, rx, ry, rw, rh, dx, dy, dw, dh) {
  const ky = dh / rh;
  // Coordinates are in the cropped image; the bands hold the original.
  const X = rx + st.ox, Y = ry + st.oy;
  for (const t of st.tiles) {
    const top = Math.max(Y, t.y), bottom = Math.min(Y + rh, t.y + t.h);
    if (bottom <= top) continue;
    c.drawImage(t.bitmap, X, top - t.y, rw, bottom - top, dx, dy + (top - Y) * ky, dw, (bottom - top) * ky);
  }
}

/** Mosaic over a region: unreadable, and works without canvas filters. */
function pixelated(it) {
  const r = bounds(it.shape);
  const key = `${r.x},${r.y},${r.w},${r.h}`;
  if (it._pix?.key === key) return it._pix.canvas;
  const block = Math.max(8, Math.min(24, Math.round(Math.min(r.w, r.h) / 8)));
  const small = document.createElement("canvas");
  small.width = Math.max(1, Math.ceil(r.w / block));
  small.height = Math.max(1, Math.ceil(r.h / block));
  const sc = small.getContext("2d");
  sc.imageSmoothingEnabled = true;
  sc.imageSmoothingQuality = "high";
  drawRegion(sc, r.x, r.y, Math.max(1, r.w), Math.max(1, r.h), 0, 0, small.width, small.height);
  Object.defineProperty(it, "_pix", { value: { key, canvas: small }, writable: true, configurable: true, enumerable: false });
  return small;
}

/** Items in image coordinates (the context is already transformed). */
function drawItems(c, list, editingId) {
  const sorted = [...list].sort((a, b) => ORDER[a.kind] - ORDER[b.kind]);
  for (const it of sorted) {
    if (it.id === editingId) continue;
    const r = bounds(it.shape);
    if (it.kind === "blur") {
      if (r.w < 1 || r.h < 1) continue;
      c.save();
      c.imageSmoothingEnabled = false;
      c.drawImage(pixelated(it), r.x, r.y, r.w, r.h);
      c.restore();
    } else if (it.kind === "spotlight") {
      c.save();
      c.beginPath();
      c.rect(0, 0, st.w, st.h);
      c.rect(r.x, r.y, r.w, r.h);
      c.fillStyle = "rgba(0,0,0,0.6)";
      c.fill("evenodd");
      c.restore();
    } else {
      drawAnnotation(c, it.shape);
    }
  }
}

function render() {
  layout();
  const dpr = devicePixelRatio;
  const W = canvas.clientWidth, H = canvas.clientHeight;
  const v = view();
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, W, H);

  // Visible rows only.
  const y0 = Math.max(0, Math.floor(-v.oy / v.z));
  const y1 = Math.min(st.h, Math.ceil((H - v.oy) / v.z));
  ctx.save();
  ctx.setTransform(dpr * v.z, 0, 0, dpr * v.z, dpr * v.ox, dpr * v.oy);
  ctx.beginPath();
  ctx.rect(0, 0, st.w, st.h);
  ctx.clip();
  ctx.imageSmoothingQuality = "high";
  if (y1 > y0) drawRegion(ctx, 0, y0, st.w, y1 - y0, 0, y0, st.w, y1 - y0);
  const all = st.drawing ? [...st.items, st.drawing] : st.items;
  drawItems(ctx, all, st.editing);
  // Show blur/spotlight boxes while editing.
  for (const it of all) {
    if (it.kind === "shape") continue;
    const r = bounds(it.shape);
    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    const vr = viewRectOf(r);
    ctx.strokeStyle = "rgba(255,255,255,0.55)";
    ctx.setLineDash([4, 3]);
    ctx.strokeRect(vr.x + 0.5, vr.y + 0.5, vr.w - 1, vr.h - 1);
    ctx.restore();
  }
  ctx.restore();
  drawCropDraft();

  const sel = st.selected && item(st.selected);
  if (sel && sel.id !== st.editing) {
    ctx.save();
    if (sel.kind === "shape" && isLine(sel.shape)) {
      for (const p of sel.shape.points) {
        const q = toView(p);
        ctx.beginPath();
        ctx.arc(q.x, q.y, 5, 0, Math.PI * 2);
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
    ctx.restore();
  }
}

let frame = 0;
function scheduleRender() {
  if (frame) return;
  frame = requestAnimationFrame(() => { frame = 0; render(); });
}

function selectionBox(it) {
  const p = Math.max(4, (it.shape.width * view().z) / 2 + 3);
  return inset(viewRectOf(bounds(it.shape)), -p);
}
const corners = (r) => [{ x: r.x, y: r.y }, { x: maxX(r), y: r.y }, { x: r.x, y: maxY(r) }, { x: maxX(r), y: maxY(r) }];

// MARK: - Pointer

function hit(v) {
  for (let i = st.items.length - 1; i >= 0; i--) {
    const it = st.items[i];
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
  const v = clampImg(toImage(p));

  if (st.tool === "crop") {
    st.drag = { type: "crop", start: v };
    st.cropDraft = { x: v.x, y: v.y, w: 0, h: 0 };
    render();
    return;
  }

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
      pushHistory();
      st.drag = { type: "move", id: grab, orig: item(grab).shape.points.map((q) => ({ ...q })), start: v };
      canvas.style.cursor = "grabbing";
    } else {
      st.selected = null;
    }
    render();
    return;
  }
  st.selected = null;
  if (tool === "text") { beginText(v); return; }

  const nid = st.nextId++;
  if (tool === "spotlight" || tool === "blur") {
    st.drawing = { id: nid, kind: tool, shape: { tool: "rect", color: "#000000", width: 0, points: [v, { ...v }], text: "", fontSize: 0 } };
  } else {
    const freehand = tool === "pen" || tool === "marker";
    st.drawing = {
      id: nid, kind: "shape",
      shape: {
        tool, color: PALETTE[st.colorIndex], width: tool === "marker" ? st.lineWidth * 4 : st.lineWidth,
        points: freehand ? [v] : [v, { ...v }], text: "", fontSize: st.fontSize,
      },
    };
  }
  st.drag = { type: "draw" };
  render();
});

canvas.addEventListener("pointermove", (e) => {
  const p = pointOf(e);
  const d = st.drag;
  if (d) {
    // Scroll while dragging near the top or bottom edge.
    const H = canvas.clientHeight;
    if (p.y < 24) scroller.scrollTop -= 24 - p.y;
    else if (p.y > H - 24) scroller.scrollTop += p.y - (H - 24);
  }
  const v = clampImg(toImage(p));
  if (!d) { hoverCursor(p, v); return; }
  if (d.type === "crop") {
    const a = d.start;
    st.cropDraft = { x: Math.min(a.x, v.x), y: Math.min(a.y, v.y), w: Math.abs(v.x - a.x), h: Math.abs(v.y - a.y) };
  } else if (d.type === "draw" && st.drawing) {
    const sh = st.drawing.shape;
    if (sh.tool === "pen" || sh.tool === "marker") sh.points.push(v);
    else if (e.shiftKey && sh.tool === "rect") {
      const a = sh.points[0], dx = v.x - a.x, dy = v.y - a.y, m = Math.max(Math.abs(dx), Math.abs(dy));
      sh.points[1] = clampImg({ x: a.x + Math.sign(dx || 1) * m, y: a.y + Math.sign(dy || 1) * m });
    } else if (e.shiftKey && isLine(sh)) {
      const a = sh.points[0], step = Math.PI / 4;
      const ang = Math.round(Math.atan2(v.y - a.y, v.x - a.x) / step) * step, len = dist(a, v);
      sh.points[1] = clampImg({ x: a.x + len * Math.cos(ang), y: a.y + len * Math.sin(ang) });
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
    const target = clampImg({ x: moving.x + v.x - d.start.x, y: moving.y + v.y - d.start.y });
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
  scheduleRender();
});

canvas.addEventListener("pointerup", () => {
  const d = st.drag;
  st.drag = null;
  if (!d) return;
  if (d.type === "crop") {
    if (st.cropDraft && (st.cropDraft.w < 4 || st.cropDraft.h < 4)) st.cropDraft = null;
    refreshCropButton();
    render();
    return;
  }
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
  render();
});

function hoverCursor(p, v) {
  if (st.tool === "crop") { canvas.style.cursor = "crosshair"; return; }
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
  const iid = hit(toImage(pointOf(e)));
  const it = iid && item(iid);
  if (it && it.kind === "shape" && it.shape.tool === "text") editText(it);
});

// Scrolling moves through the page; Alt + scroll changes the size of an annotation.
canvas.addEventListener("wheel", (e) => {
  e.preventDefault();
  if (!e.altKey) {
    const k = e.deltaMode === 1 ? 40 : e.deltaMode === 2 ? scroller.clientHeight : 1;
    scroller.scrollTop += e.deltaY * k;
    scroller.scrollLeft += e.deltaX * k;
    return;
  }
  const raw = e.deltaY || e.deltaX;
  if (!raw) return;
  const step = raw < 0 ? 1 : -1;
  const iid = hit(toImage(pointOf(e))) || st.selected;
  const it = iid && item(iid);
  if (!it) {
    st.lineWidth = Math.min(Math.max(1, st.lineWidth + step), 80);
    st.fontSize = Math.min(Math.max(10, st.fontSize + step * 2), 400);
    status(`Size for new annotations: ${st.lineWidth}px line · ${st.fontSize}px text`);
    return;
  }
  const t = Date.now();
  if (st.lastWheel?.id !== iid || t - st.lastWheel.t > 800) pushHistory();
  st.lastWheel = { id: iid, t };
  st.selected = iid;
  if (e.shiftKey || it.kind !== "shape") it.shape = scaleAroundCenter(it.shape, step > 0 ? 1.06 : 1 / 1.06);
  else if (it.shape.tool === "text") it.shape.fontSize = Math.min(Math.max(8, it.shape.fontSize + step * 2), 600);
  else it.shape.width = Math.min(Math.max(1, it.shape.width + step * (it.shape.tool === "marker" ? 4 : 1)), 200);
  render();
}, { passive: false });

scroller.addEventListener("scroll", () => {
  if (st.editor) commitText();
  scheduleRender();
});
addEventListener("resize", scheduleRender);

// MARK: - Text

function editText(it) {
  pushHistory();
  st.editing = it.id;
  st.selected = it.id;
  beginText(it.shape.points[0], it.shape.text, it.shape.color, it.shape.fontSize);
}

function beginText(v, text = "", color = PALETTE[st.colorIndex], size = st.fontSize) {
  const z = view().z;
  const box = canvas.getBoundingClientRect();
  const q = toView(v);
  const input = document.createElement("input");
  input.className = "text-editor";
  input.value = text;
  input.style.left = `${box.left + q.x - 2}px`;
  input.style.top = `${box.top + q.y}px`;
  input.style.font = font(size * z);
  input.style.color = color;
  input.dataset.size = String(size);
  input.dataset.color = color;
  input.style.background = color.toLowerCase() === PALETTE[WHITE] ? "rgba(20,20,20,0.75)" : "rgba(255,255,255,0.75)";
  const fit = () => { input.style.width = `${Math.max(160, textSize({ text: input.value || " ", fontSize: size * z }).w + 24)}px`; };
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
  render();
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
  render();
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
    render();
    return;
  }
  if (empty) { render(); return; }
  const it = {
    id: st.nextId++, kind: "shape",
    shape: { tool: "text", color, width: 0, points: [st.editorOrigin], text, fontSize: Number(input.dataset.size) || st.fontSize },
  };
  pushHistory();
  st.items.push(it);
  st.selected = it.id;
  render();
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
  const undoBtn = document.getElementById("undo");
  undoBtn.innerHTML = svg("undo");
  undoBtn.addEventListener("click", undo);
  document.getElementById("open").addEventListener("click", () => invoke("open_image_dialog"));
  document.getElementById("apply-crop").addEventListener("click", applyCrop);
  document.getElementById("copy").addEventListener("click", () => output("copy"));
  document.getElementById("save").addEventListener("click", () => output("save"));
  refreshToolbar();
}

function refreshToolbar() {
  document.querySelectorAll("#tools button").forEach((b) => b.classList.toggle("active", b.dataset.tool === st.tool));
  document.querySelectorAll(".swatch").forEach((s, i) => s.classList.toggle("active", i === st.colorIndex));
}

function setTool(tool) {
  commitText();
  if (tool !== "crop" && st.cropDraft) cancelCrop();
  st.tool = tool;
  if (tool !== "move") st.selected = null;
  refreshToolbar();
  render();
}

function setColor(i) {
  st.colorIndex = i;
  if (st.editor) { st.editor.style.color = PALETTE[i]; st.editor.dataset.color = PALETTE[i]; }
  const it = st.selected && item(st.selected);
  if (it && it.kind === "shape" && !st.editor) { pushHistory(); it.shape.color = PALETTE[i]; }
  refreshToolbar();
  render();
}

function status(text) {
  statusEl.textContent = `${st.w.toLocaleString()} × ${st.h.toLocaleString()} px${text ? "  ·  " + text : ""}`;
}

// MARK: - Keyboard

window.addEventListener("keydown", (e) => {
  if (st.editor) return;
  const mod = e.ctrlKey || e.metaKey;
  const key = e.key.toLowerCase();
  if (mod && key === "z") { e.preventDefault(); undo(); return; }
  if (mod && key === "c") { e.preventDefault(); output("copy"); return; }
  if (mod && key === "s") { e.preventDefault(); output(e.shiftKey ? "quick" : "save"); return; }
  if (mod && key === "o") { e.preventDefault(); invoke("open_image_dialog"); return; }
  if (mod) return;
  const sel = st.selected && item(st.selected);
  if (st.cropDraft && e.key === "Enter") { e.preventDefault(); applyCrop(); return; }
  if (st.cropDraft && e.key === "Escape") { cancelCrop(); return; }
  switch (e.key) {
    case "Escape": st.selected = null; render(); return;
    case "Delete":
    case "Backspace":
      if (sel) { pushHistory(); st.items = st.items.filter((i) => i.id !== st.selected); st.selected = null; render(); }
      return;
    case "PageDown": case " ": e.preventDefault(); scroller.scrollTop += scroller.clientHeight * 0.9; return;
    case "PageUp": e.preventDefault(); scroller.scrollTop -= scroller.clientHeight * 0.9; return;
    case "Home": e.preventDefault(); scroller.scrollTop = 0; return;
    case "End": e.preventDefault(); scroller.scrollTop = scroller.scrollHeight; return;
    case "ArrowDown": if (!sel) { scroller.scrollTop += 60; return; } break;
    case "ArrowUp": if (!sel) { scroller.scrollTop -= 60; return; } break;
    case "[": case "]": case "-": case "=": case "+":
      if (sel) {
        pushHistory();
        const bigger = e.key === "]" || e.key === "=" || e.key === "+";
        sel.shape = scaleAroundCenter(sel.shape, bigger ? 1.1 : 1 / 1.1);
        render();
      }
      return;
  }
  if (sel && e.key.startsWith("Arrow")) {
    e.preventDefault();
    const step = e.shiftKey ? 10 : 1;
    const dx = e.key === "ArrowLeft" ? -step : e.key === "ArrowRight" ? step : 0;
    const dy = e.key === "ArrowUp" ? -step : e.key === "ArrowDown" ? step : 0;
    if (!e.repeat) pushHistory();
    sel.shape.points = sel.shape.points.map((q) => ({ x: q.x + dx, y: q.y + dy }));
    render();
    return;
  }
  const t = SHORTCUTS[key];
  if (t) setTool(t);
});

// MARK: - Copy / save

const EXPORT_BAND = 4096;

async function output(action) {
  if (st.busy) return;
  commitText();
  st.busy = true;
  const buttons = [document.getElementById("copy"), document.getElementById("save")];
  buttons.forEach((b) => { b.disabled = true; });
  status(action === "copy" ? "Copying…" : "Preparing…");
  try {
    for (let y = 0; y < st.h; y += EXPORT_BAND) {
      const bh = Math.min(EXPORT_BAND, st.h - y);
      const c = document.createElement("canvas");
      c.width = st.w;
      c.height = bh;
      const cc = c.getContext("2d");
      drawRegion(cc, 0, y, st.w, bh, 0, 0, st.w, bh);
      cc.translate(0, -y);
      drawItems(cc, st.items, null);
      const blob = await new Promise((resolve) => c.toBlob(resolve, "image/png"));
      const bytes = new Uint8Array(await blob.arrayBuffer());
      await invoke("long_tile", bytes, { headers: { "x-id": String(id), "x-y": String(y) } });
    }
    const path = await invoke("long_output", { id, action, width: st.w, height: st.h });
    if (action === "copy") status("Copied to the clipboard");
    else status(path ? `Saved to ${path}` : "");
  } catch (err) {
    console.error(err);
    status(`Couldn't ${action === "copy" ? "copy" : "save"}: ${err}`);
  } finally {
    st.busy = false;
    buttons.forEach((b) => { b.disabled = false; });
  }
}

// MARK: - Start

async function start() {
  buildToolbar();
  const bytes = await invoke("get_long_image", { id });
  const blob = new Blob([bytes], { type: "image/png" });
  // Read the size from the PNG header (IHDR), then cut the image into bands.
  const head = new DataView(bytes instanceof ArrayBuffer ? bytes : new Uint8Array(bytes).buffer);
  st.w = head.getUint32(16);
  st.h = head.getUint32(20);
  for (let y = 0; y < st.h; y += TILE) {
    const h = Math.min(TILE, st.h - y);
    st.tiles.push({ y, h, bitmap: await createImageBitmap(blob, 0, y, st.w, h) });
  }
  status("");
  render();
}

start().catch((err) => {
  console.error(err);
  status(`Couldn't open the image: ${err}`);
});

// Exposed for automated tests.
window.__long = { st, render, output, toView, toImage };
