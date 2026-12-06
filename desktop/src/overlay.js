// LocalShot overlay: area selection + annotation editor shown over a screenshot.
// One overlay window per monitor. Coordinates are CSS pixels of this window;
// `state.scale` converts them to screenshot pixels when exporting.

const T = window.__TAURI__;
const invoke = T.core.invoke;
const label = T.window.getCurrentWindow().label;
const index = Number(label.split("-")[1] || 0);

const PALETTE = ["#ff3b30", "#ff9500", "#ffcc00", "#34c759", "#007aff", "#af52de", "#000000", "#ffffff"];
const WHITE = 7;
const SNAP = 6;
const HANDLE_R = 9;
const GUIDE = "#ff2e8c";
const ACCENT = "#0a84ff";
const FONT = 'system-ui, -apple-system, "Segoe UI", Ubuntu, "Noto Sans", sans-serif';

const canvas = document.getElementById("stage");
const ctx = canvas.getContext("2d");
const toolbarEl = document.getElementById("toolbar");

const state = {
  img: null,
  scale: 1,              // screenshot pixels per CSS pixel
  sel: null,             // capture area {x, y, w, h}
  drag: null,
  annotations: [],
  current: null,
  tool: null,            // null = Move
  colorIndex: 0,
  lineWidth: 4,
  fontSize: 24,
  selected: null,        // index into annotations
  history: [],
  guidesX: [],
  guidesY: [],
  editor: null,          // <input> while typing text
  editorOrigin: null,
  editing: null,         // {index, annotation} when re-editing existing text
  wheelAcc: 0,
  lastScroll: null,
  drawAnchor: null,
  record: false,         // record mode: choose an area to record instead of annotating
  sound: true,
  mic: true,
};

// MARK: - Geometry helpers

const rectBetween = (a, b) => ({ x: Math.min(a.x, b.x), y: Math.min(a.y, b.y), w: Math.abs(a.x - b.x), h: Math.abs(a.y - b.y) });
const maxX = (r) => r.x + r.w;
const maxY = (r) => r.y + r.h;
const midX = (r) => r.x + r.w / 2;
const midY = (r) => r.y + r.h / 2;
const inset = (r, d) => ({ x: r.x + d, y: r.y + d, w: r.w - 2 * d, h: r.h - 2 * d });
const contains = (r, p) => p.x >= r.x && p.x <= maxX(r) && p.y >= r.y && p.y <= maxY(r);
const clamp = (p, r) => ({ x: Math.min(Math.max(p.x, r.x), maxX(r)), y: Math.min(Math.max(p.y, r.y), maxY(r)) });
const dist = (a, b) => Math.hypot(a.x - b.x, a.y - b.y);
const screenRect = () => ({ x: 0, y: 0, w: window.innerWidth, h: window.innerHeight });
const clone = (a) => ({ ...a, points: a.points.map((p) => ({ ...p })) });
const font = (size) => `600 ${size}px ${FONT}`;
const px = (v) => Math.round(v * state.scale);

function distToSegment(p, a, b) {
  const dx = b.x - a.x, dy = b.y - a.y;
  const len2 = dx * dx + dy * dy;
  if (len2 === 0) return dist(p, a);
  const t = Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2));
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
}

function arrowHead(a, b, width) {
  const ang = Math.atan2(b.y - a.y, b.x - a.x);
  const len = Math.max(12, width * 4);
  const spread = (25 * Math.PI) / 180;
  return [
    b,
    { x: b.x - len * Math.cos(ang - spread), y: b.y - len * Math.sin(ang - spread) },
    { x: b.x - len * Math.cos(ang + spread), y: b.y - len * Math.sin(ang + spread) },
  ];
}

function textSize(a) {
  ctx.save();
  ctx.font = font(a.fontSize);
  const w = ctx.measureText(a.text).width;
  ctx.restore();
  return { w, h: a.fontSize * 1.2 };
}

function bounds(a) {
  if (a.tool === "text") {
    const s = textSize(a);
    return { x: a.points[0].x, y: a.points[0].y, w: s.w, h: s.h };
  }
  const xs = a.points.map((p) => p.x), ys = a.points.map((p) => p.y);
  const x = Math.min(...xs), y = Math.min(...ys);
  return { x, y, w: Math.max(...xs) - x, h: Math.max(...ys) - y };
}

function hitAnnotation(a, p, edgeOnly = false) {
  const tol = Math.max(6, a.width / 2 + 4);
  switch (a.tool) {
    case "rect": {
      const r = bounds(a);
      const outer = contains(inset(r, -tol), p);
      if (!edgeOnly || r.w < tol * 2 || r.h < tol * 2) return outer;
      return outer && !contains(inset(r, tol), p);
    }
    case "text":
      return contains(inset(bounds(a), -tol), p);
    case "line":
    case "arrow":
      return distToSegment(p, a.points[0], a.points[1]) <= tol;
    default:
      if (a.points.length === 1) return dist(p, a.points[0]) <= tol;
      for (let i = 1; i < a.points.length; i++) {
        if (distToSegment(p, a.points[i - 1], a.points[i]) <= tol) return true;
      }
      return false;
  }
}

function hitIndex(p, edgeOnly = false) {
  for (let i = state.annotations.length - 1; i >= 0; i--) {
    if (hitAnnotation(state.annotations[i], p, edgeOnly)) return i;
  }
  return null;
}

/** 8 handles of a rect: TL, T, TR, R, BR, B, BL, L. */
function rectHandles(r) {
  return [
    { x: r.x, y: r.y }, { x: midX(r), y: r.y }, { x: maxX(r), y: r.y }, { x: maxX(r), y: midY(r) },
    { x: maxX(r), y: maxY(r) }, { x: midX(r), y: maxY(r) }, { x: r.x, y: maxY(r) }, { x: r.x, y: midY(r) },
  ];
}

function resizedRect(r, h, dx, dy, limits) {
  let x0 = r.x, x1 = maxX(r), y0 = r.y, y1 = maxY(r);
  if ([0, 6, 7].includes(h)) x0 += dx;
  if ([2, 3, 4].includes(h)) x1 += dx;
  if ([0, 1, 2].includes(h)) y0 += dy;
  if ([4, 5, 6].includes(h)) y1 += dy;
  return rectBetween(clamp({ x: x0, y: y0 }, limits), clamp({ x: x1, y: y1 }, limits));
}

const isLine = (a) => a.tool === "line" || a.tool === "arrow";
const pad = (a) => Math.max(4, a.width / 2 + 3);

function cornerHandles(a) {
  if (isLine(a)) return [];
  const r = inset(bounds(a), -pad(a));
  return [{ x: r.x, y: r.y }, { x: maxX(r), y: r.y }, { x: r.x, y: maxY(r) }, { x: maxX(r), y: maxY(r) }];
}

/** Scale relative to `anchor`; text keeps proportions and changes font size. */
function scaled(a, anchor, sx, sy) {
  const out = clone(a);
  if (a.tool === "text") {
    out.fontSize = Math.min(Math.max(8, a.fontSize * sx), 300);
    const k = out.fontSize / a.fontSize;
    const b = bounds(a);
    out.points = [{
      x: b.x < anchor.x - 0.5 ? anchor.x - (anchor.x - b.x) * k : anchor.x,
      y: b.y < anchor.y - 0.5 ? anchor.y - (anchor.y - b.y) * k : anchor.y,
    }];
  } else {
    out.points = a.points.map((p) => ({ x: anchor.x + (p.x - anchor.x) * sx, y: anchor.y + (p.y - anchor.y) * sy }));
  }
  return out;
}

function scaleAroundCenter(a, f) {
  const b = bounds(a);
  if (a.tool === "text") {
    const out = clone(a);
    out.fontSize = Math.min(Math.max(8, a.fontSize * f), 300);
    const k = out.fontSize / a.fontSize;
    out.points = [{ x: midX(b) - (b.w * k) / 2, y: midY(b) - (b.h * k) / 2 }];
    return out;
  }
  return scaled(a, { x: midX(b), y: midY(b) }, f, f);
}

function constrained(a, b, square) {
  const dx = b.x - a.x, dy = b.y - a.y;
  if (square) {
    const d = Math.max(Math.abs(dx), Math.abs(dy));
    return { x: a.x + (dx < 0 ? -d : d), y: a.y + (dy < 0 ? -d : d) };
  }
  const step = Math.PI / 4;
  const ang = Math.round(Math.atan2(dy, dx) / step) * step;
  const len = Math.hypot(dx, dy);
  return { x: a.x + len * Math.cos(ang), y: a.y + len * Math.sin(ang) };
}

// MARK: - Smart guides

function snapTargets(skip) {
  const s = state.sel;
  const xs = [s.x, midX(s), maxX(s)], ys = [s.y, midY(s), maxY(s)];
  state.annotations.forEach((a, i) => {
    if (i === skip) return;
    const b = bounds(a);
    xs.push(b.x, midX(b), maxX(b));
    ys.push(b.y, midY(b), maxY(b));
  });
  return { xs, ys };
}

/** Snap a moving edge; with an anchor (fixed opposite edge) also try centring. */
function snapAxis(edge, anchor, targets) {
  let best = null;
  for (const t of targets) {
    const d = Math.abs(t - edge);
    if (d <= SNAP && (!best || d < best.d)) best = { d, value: t, guide: t };
    if (anchor != null) {
      const dm = Math.abs(t - (anchor + edge) / 2);
      if (dm <= SNAP && (!best || dm < best.d)) best = { d: dm, value: 2 * t - anchor, guide: t };
    }
  }
  return best;
}

function snapOffset(values, targets) {
  let best = null;
  for (const v of values) for (const t of targets) {
    const d = Math.abs(t - v);
    if (d <= SNAP && (!best || d < best.d)) best = { d, delta: t - v, guide: t };
  }
  return best;
}

function snapPoint(p, anchor = null, skip = null) {
  const t = snapTargets(skip);
  const q = { ...p };
  const sx = snapAxis(p.x, anchor ? anchor.x : null, t.xs);
  const sy = snapAxis(p.y, anchor ? anchor.y : null, t.ys);
  if (sx) { q.x = sx.value; state.guidesX.push(sx.guide); }
  if (sy) { q.y = sy.value; state.guidesY.push(sy.guide); }
  return q;
}

const snapping = (e) => !(e.ctrlKey || e.metaKey);

// MARK: - Drawing

function roundRect(c, x, y, w, h, r) {
  c.beginPath();
  c.moveTo(x + r, y);
  c.arcTo(x + w, y, x + w, y + h, r);
  c.arcTo(x + w, y + h, x, y + h, r);
  c.arcTo(x, y + h, x, y, r);
  c.arcTo(x, y, x + w, y, r);
  c.closePath();
}

function withAlpha(hex, alpha) {
  const n = parseInt(hex.slice(1), 16);
  return `rgba(${(n >> 16) & 255}, ${(n >> 8) & 255}, ${n & 255}, ${alpha})`;
}

function drawAnnotation(c, a) {
  c.save();
  c.lineCap = "round";
  c.lineJoin = "round";
  c.strokeStyle = a.color;
  c.fillStyle = a.color;
  c.lineWidth = a.width;
  switch (a.tool) {
    case "pen":
    case "marker": {
      const color = a.tool === "marker" ? withAlpha(a.color, 0.4) : a.color;
      if (a.points.length === 1) {
        c.fillStyle = color;
        c.beginPath();
        c.arc(a.points[0].x, a.points[0].y, a.width / 2, 0, Math.PI * 2);
        c.fill();
        break;
      }
      c.strokeStyle = color;
      c.beginPath();
      c.moveTo(a.points[0].x, a.points[0].y);
      for (const p of a.points.slice(1)) c.lineTo(p.x, p.y);
      c.stroke();
      break;
    }
    case "line":
      c.beginPath();
      c.moveTo(a.points[0].x, a.points[0].y);
      c.lineTo(a.points[1].x, a.points[1].y);
      c.stroke();
      break;
    case "arrow": {
      const [s, e] = a.points;
      if (dist(s, e) <= 1) break;
      const head = arrowHead(s, e, a.width);
      const base = { x: (head[1].x + head[2].x) / 2, y: (head[1].y + head[2].y) / 2 };
      c.beginPath();
      c.moveTo(s.x, s.y);
      c.lineTo(base.x, base.y);
      c.stroke();
      c.beginPath();
      c.moveTo(head[0].x, head[0].y);
      c.lineTo(head[1].x, head[1].y);
      c.lineTo(head[2].x, head[2].y);
      c.closePath();
      c.fill();
      break;
    }
    case "rect": {
      const r = rectBetween(a.points[0], a.points[1]);
      c.lineJoin = "miter";
      c.strokeRect(r.x, r.y, r.w, r.h);
      break;
    }
    case "text":
      c.font = font(a.fontSize);
      c.textBaseline = "top";
      c.fillText(a.text, a.points[0].x, a.points[0].y + a.fontSize * 0.1);
      break;
  }
  c.restore();
}

function pill(c, text, x, y) {
  c.save();
  c.font = `500 12px ${FONT}`;
  const w = c.measureText(text).width + 14, h = 20;
  c.fillStyle = "rgba(0,0,0,0.72)";
  roundRect(c, x, y, w, h, 5);
  c.fill();
  c.fillStyle = "#fff";
  c.textBaseline = "middle";
  c.fillText(text, x + 7, y + h / 2 + 0.5);
  c.restore();
  return w;
}

function pillWidth(text) {
  ctx.save();
  ctx.font = `500 12px ${FONT}`;
  const w = ctx.measureText(text).width + 14;
  ctx.restore();
  return w;
}

function squareHandle(c, p, size = 8) {
  c.fillStyle = "#fff";
  c.fillRect(p.x - size / 2, p.y - size / 2, size, size);
  c.strokeStyle = "rgba(0,0,0,0.6)";
  c.lineWidth = 1;
  c.strokeRect(p.x - size / 2 + 0.5, p.y - size / 2 + 0.5, size - 1, size - 1);
}

function activeShapeBounds() {
  const d = state.drag;
  if (!d) return null;
  if (d.type === "draw" && state.current && !["pen", "marker"].includes(state.current.tool)) return bounds(state.current);
  if (["moveAnn", "endpoint", "resize"].includes(d.type) && state.annotations[d.i]) return bounds(state.annotations[d.i]);
  return null;
}

function render() {
  const W = window.innerWidth, H = window.innerHeight;
  const c = ctx;
  c.setTransform(devicePixelRatio, 0, 0, devicePixelRatio, 0, 0);
  c.clearRect(0, 0, W, H);
  if (state.img) c.drawImage(state.img, 0, 0, W, H);

  const s = state.sel;
  c.save();
  c.beginPath();
  c.rect(0, 0, W, H);
  if (s && s.w > 0 && s.h > 0) c.rect(s.x, s.y, s.w, s.h);
  c.fillStyle = "rgba(0,0,0,0.45)";
  c.fill("evenodd");
  c.restore();

  if (!s) {
    const hint = state.record
      ? "Drag to choose an area to record   ·   Click for the full screen   ·   Esc to cancel"
      : "Drag to select an area   ·   Esc to cancel";
    pill(c, hint, (W - pillWidth(hint)) / 2, H * 0.08);
    return;
  }

  // Annotations, clipped to the capture area
  c.save();
  c.beginPath();
  c.rect(s.x, s.y, s.w, s.h);
  c.clip();
  state.annotations.forEach((a) => drawAnnotation(c, a));
  if (state.current) drawAnnotation(c, state.current);

  const sel = state.selected != null ? state.annotations[state.selected] : null;
  if (sel && !state.editing) {
    if (isLine(sel)) {
      for (const p of sel.points) {
        c.beginPath();
        c.arc(p.x, p.y, 5, 0, Math.PI * 2);
        c.fillStyle = "#fff";
        c.fill();
        c.lineWidth = 2;
        c.strokeStyle = ACCENT;
        c.stroke();
      }
    } else {
      const r = inset(bounds(sel), -pad(sel));
      c.setLineDash([4, 3]);
      c.lineWidth = 1.5;
      c.strokeStyle = ACCENT;
      c.strokeRect(r.x, r.y, r.w, r.h);
      c.setLineDash([]);
      for (const p of cornerHandles(sel)) {
        c.fillStyle = "#fff";
        c.fillRect(p.x - 4.5, p.y - 4.5, 9, 9);
        c.strokeStyle = ACCENT;
        c.lineWidth = 1.5;
        c.strokeRect(p.x - 4.5, p.y - 4.5, 9, 9);
      }
    }
  }

  const active = activeShapeBounds();
  if (active) drawGuides(c, s, active);
  c.restore();

  // Capture-area border + handles
  c.save();
  c.lineWidth = 1;
  c.strokeStyle = "rgba(0,0,0,0.6)";
  c.strokeRect(s.x - 0.5, s.y - 0.5, s.w + 1, s.h + 1);
  c.setLineDash([5, 4]);
  c.strokeStyle = state.record ? "#ff3b30" : "#fff";
  if (state.record) c.lineWidth = 2;
  c.strokeRect(s.x - 0.5, s.y - 0.5, s.w + 1, s.h + 1);
  c.restore();
  if (!toolbarEl.hidden || state.drag?.type === "resizeSel") rectHandles(s).forEach((p) => squareHandle(c, p));

  let label = `${px(s.w)} × ${px(s.h)}`;
  if (state.tool) label += state.tool === "text" ? `   ${state.fontSize} pt` : `   ${state.lineWidth} px`;
  pill(c, label, s.x, s.y >= 26 ? s.y - 26 : s.y + 4);

  drawMeasurement(c);
}

function drawGuides(c, s, b) {
  c.save();
  c.lineWidth = 1;
  c.strokeStyle = GUIDE;
  c.beginPath();
  for (const x of new Set(state.guidesX)) { c.moveTo(x + 0.5, s.y); c.lineTo(x + 0.5, maxY(s)); }
  for (const y of new Set(state.guidesY)) { c.moveTo(s.x, y + 0.5); c.lineTo(maxX(s), y + 0.5); }
  c.stroke();

  // Distances from the shape to each edge of the capture area
  const segs = [
    [{ x: s.x, y: midY(b) }, { x: b.x, y: midY(b) }, b.x - s.x],
    [{ x: maxX(b), y: midY(b) }, { x: maxX(s), y: midY(b) }, maxX(s) - maxX(b)],
    [{ x: midX(b), y: s.y }, { x: midX(b), y: b.y }, b.y - s.y],
    [{ x: midX(b), y: maxY(b) }, { x: midX(b), y: maxY(s) }, maxY(s) - maxY(b)],
  ];
  c.font = `600 10px ${FONT}`;
  for (const [a, e, gap] of segs) {
    if (gap <= 14) continue;
    c.setLineDash([3, 3]);
    c.strokeStyle = GUIDE;
    c.beginPath();
    c.moveTo(a.x, a.y);
    c.lineTo(e.x, e.y);
    c.stroke();
    c.setLineDash([]);
    const t = String(px(gap));
    const w = c.measureText(t).width + 8;
    const m = { x: (a.x + e.x) / 2, y: (a.y + e.y) / 2 };
    c.fillStyle = GUIDE;
    roundRect(c, m.x - w / 2, m.y - 8, w, 16, 3);
    c.fill();
    c.fillStyle = "#fff";
    c.textBaseline = "middle";
    c.fillText(t, m.x - w / 2 + 4, m.y + 0.5);
  }
  c.restore();
}

function drawMeasurement(c) {
  const d = state.drag;
  if (!d) return;
  let text = null, anchor = null;
  const lineReadout = (a) => {
    const [p0, p1] = a.points;
    let deg = (Math.atan2(p0.y - p1.y, p1.x - p0.x) * 180) / Math.PI;
    if (deg < 0) deg += 360;
    return [`${px(dist(p0, p1))} px   ${Math.round(deg)}°`, p1];
  };
  if (d.type === "draw" && state.current) {
    const a = state.current;
    if (a.tool === "rect") {
      const r = rectBetween(a.points[0], a.points[1]);
      text = `${px(r.w)} × ${px(r.h)}`;
      anchor = { x: maxX(r), y: maxY(r) };
    } else if (isLine(a)) {
      [text, anchor] = lineReadout(a);
    }
  } else if (d.type === "endpoint" && state.annotations[d.i]) {
    [text, anchor] = lineReadout(state.annotations[d.i]);
  } else if (d.type === "resize" && state.annotations[d.i]) {
    const a = state.annotations[d.i], b = bounds(a);
    text = a.tool === "text" ? `${Math.round(a.fontSize)} pt` : `${px(b.w)} × ${px(b.h)}`;
    anchor = { x: maxX(b), y: maxY(b) };
  } else if (d.type === "moveAnn" && state.annotations[d.i]) {
    const b = bounds(state.annotations[d.i]);
    text = `X ${px(b.x - state.sel.x)}   Y ${px(b.y - state.sel.y)}`;
    anchor = { x: maxX(b), y: maxY(b) };
  }
  if (!text) return;
  const w = pillWidth(text);
  pill(c, text, Math.min(anchor.x + 12, window.innerWidth - w - 4), Math.min(anchor.y + 12, window.innerHeight - 24));
}

let frame = 0;
function scheduleRender() {
  if (!frame) frame = requestAnimationFrame(() => { frame = 0; render(); });
}

// MARK: - Toolbar

const ICONS = {
  move: '<path d="M6 3l13 7.5-5.5 1.6L10.8 18z" fill="currentColor"/>',
  pen: '<path d="M3 16c3-6 6-8 8.5-5.5S15 14 21 7" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  line: '<path d="M5 19L19 5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  arrow: '<path d="M5 19L18 6M10 6h8v8" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  rect: '<rect x="4" y="6" width="16" height="12" rx="1" fill="none" stroke="currentColor" stroke-width="2"/>',
  marker: '<path d="M14 4l6 6-8 8H6v-6zM4 21h9" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>',
  text: '<path d="M5 7V5h14v2M12 5v14M9 19h6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  undo: '<path d="M9 14L4 9l5-5M4 9h10.5a5.5 5.5 0 010 11H11" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  copy: '<rect x="8" y="8" width="12" height="12" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M16 8V6a2 2 0 00-2-2H6a2 2 0 00-2 2v8a2 2 0 002 2h2" fill="none" stroke="currentColor" stroke-width="2"/>',
  save: '<path d="M12 4v11M7 10l5 5 5-5M5 20h14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  close: '<path d="M6 6l12 12M18 6L6 18" stroke="#ff6961" stroke-width="2.2" stroke-linecap="round"/>',
  record: '<circle cx="12" cy="12" r="8" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="12" cy="12" r="4" fill="currentColor"/>',
  screen: '<rect x="3" y="4" width="18" height="12" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M9 20h6M12 16v4" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  sound: '<path d="M4 9h4l5-4v14l-5-4H4z" fill="currentColor"/><path d="M16 8.5a5 5 0 010 7M18.5 6a8.5 8.5 0 010 12" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  soundOff: '<path d="M4 9h4l5-4v14l-5-4H4z" fill="currentColor"/><path d="M16 9l6 6M22 9l-6 6" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  mic: '<rect x="9" y="3" width="6" height="11" rx="3" fill="currentColor"/><path d="M5 11a7 7 0 0014 0M12 18v3" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  micOff: '<rect x="9" y="3" width="6" height="11" rx="3" fill="currentColor" opacity=".45"/><path d="M5 11a7 7 0 0014 0M12 18v3M4 4l16 16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
};
const TOOLS = [
  [null, "move", "Move (V)"], ["pen", "pen", "Pen (P)"], ["line", "line", "Line (L)"],
  ["arrow", "arrow", "Arrow (A)"], ["rect", "rect", "Box (R)"], ["marker", "marker", "Marker (M)"], ["text", "text", "Text (T)"],
];
const toolButtons = [];
const swatches = [];

function svg(name) {
  return `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[name]}</svg>`;
}

function button(icon, title, onClick) {
  const b = document.createElement("button");
  b.innerHTML = svg(icon);
  b.title = title;
  b.addEventListener("pointerdown", (e) => e.stopPropagation());
  b.addEventListener("click", (e) => { e.stopPropagation(); onClick(); });
  toolbarEl.appendChild(b);
  return b;
}

function separator() {
  const d = document.createElement("div");
  d.className = "sep";
  toolbarEl.appendChild(d);
}

let soundButton, micButton;

function buildRecordToolbar() {
  const rec = button("record", "Start recording (Enter)", () => startRecording(false));
  rec.className = "record";
  rec.insertAdjacentHTML("beforeend", "<span>Record</span>");
  button("screen", "Record the full screen", () => startRecording(true));
  separator();
  soundButton = button("sound", "Record computer sound", () => { state.sound = !state.sound; syncAudio(); });
  micButton = button("mic", "Record microphone", () => { state.mic = !state.mic; syncAudio(); });
  separator();
  button("close", "Cancel (Esc)", closeAll);
  toolbarEl.addEventListener("pointerdown", (e) => e.stopPropagation());
  syncAudio(false);
}

function syncAudio(save = true) {
  soundButton.innerHTML = svg(state.sound ? "sound" : "soundOff");
  soundButton.title = state.sound ? "Computer sound: on" : "Computer sound: off";
  soundButton.classList.toggle("off", !state.sound);
  micButton.innerHTML = svg(state.mic ? "mic" : "micOff");
  micButton.title = state.mic ? "Microphone: on" : "Microphone: off";
  micButton.classList.toggle("off", !state.mic);
  if (save) invoke("set_record_audio", { sound: state.sound, mic: state.mic });
}

/** Hand the chosen area (in physical pixels of this monitor) to the recorder. */
async function startRecording(full) {
  const s = state.sel;
  const k = state.scale;
  const area = full || !s
    ? { x: 0, y: 0, w: 0, h: 0, full: true }
    : { x: Math.round(s.x * k), y: Math.round(s.y * k), w: Math.round(s.w * k), h: Math.round(s.h * k), full: false };
  try {
    await invoke("start_recording", { index, ...area });
  } catch (err) {
    console.error(err);
  }
}

function buildToolbar() {
  if (state.record) { buildRecordToolbar(); return; }
  for (const [tool, icon, title] of TOOLS) {
    const b = button(icon, title, () => setTool(tool === state.tool && tool !== null ? null : tool));
    b.dataset.tool = tool ?? "";
    toolButtons.push(b);
  }
  separator();
  PALETTE.forEach((color, i) => {
    const s = document.createElement("div");
    s.className = "swatch";
    s.style.background = color;
    s.title = "Colour";
    s.addEventListener("pointerdown", (e) => { e.stopPropagation(); setColor(i); });
    toolbarEl.appendChild(s);
    swatches.push(s);
  });
  separator();
  button("undo", "Undo (Ctrl+Z)", undo);
  button("copy", "Copy (Ctrl+C or Enter)", () => finish("copy"));
  button("save", "Save (Ctrl+S)", () => finish("save"));
  button("close", "Close (Esc)", closeAll);
  toolbarEl.addEventListener("pointerdown", (e) => e.stopPropagation());
  refreshToolbar();
}

function refreshToolbar() {
  if (state.record) { updateCursor(); return; }
  toolButtons.forEach((b) => b.classList.toggle("active", (b.dataset.tool || null) === state.tool));
  swatches.forEach((s, i) => s.classList.toggle("active", i === state.colorIndex));
  updateCursor();
}

function positionToolbar() {
  const s = state.sel;
  if (!s) return;
  toolbarEl.hidden = false;
  const w = toolbarEl.offsetWidth, h = toolbarEl.offsetHeight;
  const W = window.innerWidth, H = window.innerHeight;
  const x = Math.min(Math.max(4, maxX(s) - w), W - w - 4);
  let y;
  if (maxY(s) + h + 10 <= H) y = maxY(s) + 8;
  else if (s.y - h - 10 >= 0) y = s.y - h - 8;
  else y = maxY(s) - h - 8;
  toolbarEl.style.left = `${x}px`;
  toolbarEl.style.top = `${y}px`;
}

function hideToolbar() {
  toolbarEl.hidden = true;
}

function setTool(tool) {
  commitText();
  state.tool = tool;
  if (tool) state.selected = null;
  refreshToolbar();
  scheduleRender();
}

function setColor(i) {
  state.colorIndex = i;
  if (state.editor) state.editor.style.color = PALETTE[i];
  if (state.selected != null && state.annotations[state.selected]) {
    pushHistory();
    state.annotations[state.selected].color = PALETTE[i];
  }
  refreshToolbar();
  scheduleRender();
}

function updateCursor(p) {
  let cursor = state.tool === "text" ? "text" : state.tool ? "crosshair" : "default";
  const s = state.sel;
  if (p && s && !state.drag) {
    const sel = state.selected != null ? state.annotations[state.selected] : null;
    if (sel && (isLine(sel) ? sel.points : cornerHandles(sel)).some((h) => dist(h, p) <= HANDLE_R)) {
      cursor = "crosshair";
    } else if (!toolbarEl.hidden && rectHandles(s).some((h) => dist(h, p) <= HANDLE_R)) {
      const i = rectHandles(s).findIndex((h) => dist(h, p) <= HANDLE_R);
      cursor = [1, 5].includes(i) ? "ns-resize" : [3, 7].includes(i) ? "ew-resize" : [0, 4].includes(i) ? "nwse-resize" : "nesw-resize";
    } else if (contains(s, p) && (state.tool === null || !["pen", "marker"].includes(state.tool)) &&
               hitIndex(p, state.tool !== null) != null) {
      cursor = "grab";
    } else if (!s || !contains(s, p)) {
      cursor = "crosshair";
    }
  } else if (!s) {
    cursor = "crosshair";
  }
  canvas.style.cursor = cursor;
}

// MARK: - History

function pushHistory() {
  state.history.push(state.annotations.map(clone));
  if (state.history.length > 200) state.history.shift();
}

function undo() {
  if (state.editor) { cancelText(); return; }
  const prev = state.history.pop();
  if (!prev) return;
  state.annotations = prev;
  state.selected = null;
  scheduleRender();
}

// MARK: - Pointer

const pointOf = (e) => ({ x: e.clientX, y: e.clientY });

canvas.addEventListener("contextmenu", (e) => e.preventDefault());

canvas.addEventListener("pointerdown", (e) => {
  if (e.button === 2) { closeAll(); return; }
  if (e.button !== 0) return;
  canvas.setPointerCapture(e.pointerId);
  const p = pointOf(e);
  state.guidesX = [];
  state.guidesY = [];
  if (state.editor) { commitText(); return; }
  const s = state.sel;

  // Handles of the selected annotation
  const selAnn = state.selected != null ? state.annotations[state.selected] : null;
  if (s && selAnn) {
    if (isLine(selAnn)) {
      const k = selAnn.points.findIndex((h) => dist(h, p) <= HANDLE_R);
      if (k >= 0) {
        pushHistory();
        state.drag = { type: "endpoint", i: state.selected, k, orig: { ...selAnn.points[k] } };
        return;
      }
    } else {
      const c = cornerHandles(selAnn).findIndex((h) => dist(h, p) <= HANDLE_R);
      if (c >= 0) {
        pushHistory();
        state.drag = { type: "resize", i: state.selected, orig: clone(selAnn), corner: c, start: p };
        return;
      }
    }
  }
  // Handles of the capture area
  if (s && !toolbarEl.hidden) {
    const h = rectHandles(s).findIndex((q) => dist(q, p) <= HANDLE_R);
    if (h >= 0) {
      state.drag = { type: "resizeSel", h, orig: { ...s }, start: p };
      hideToolbar();
      scheduleRender();
      return;
    }
  }
  // Grab an existing annotation with any tool except pen/marker
  if (s && contains(s, p) && state.tool && !["pen", "marker"].includes(state.tool)) {
    const i = hitIndex(p, true);
    if (i != null) {
      state.selected = i;
      pushHistory();
      state.drag = { type: "moveAnn", i, orig: state.annotations[i].points.map((q) => ({ ...q })), start: p };
      canvas.style.cursor = "grabbing";
      scheduleRender();
      return;
    }
  }

  if (s && state.tool) {
    state.selected = null;
    let q = clamp(p, s);
    const freehand = ["pen", "marker"].includes(state.tool);
    if (!freehand && snapping(e)) q = clamp(snapPoint(q), s);
    if (state.tool === "text") {
      state.guidesX = [];
      state.guidesY = [];
      beginText(q);
      return;
    }
    state.drawAnchor = q;
    state.current = {
      tool: state.tool,
      color: PALETTE[state.colorIndex],
      width: state.tool === "marker" ? state.lineWidth * 4 : state.lineWidth,
      points: freehand ? [q] : [q, { ...q }],
      text: "",
      fontSize: state.fontSize,
    };
    state.drag = { type: "draw" };
  } else if (s && contains(s, p)) {
    const i = hitIndex(p);
    if (i != null) {
      state.selected = i;
      pushHistory();
      state.drag = { type: "moveAnn", i, orig: state.annotations[i].points.map((q) => ({ ...q })), start: p };
      canvas.style.cursor = "grabbing";
    } else {
      state.selected = null;
      state.drag = { type: "moveSel", orig: { ...s }, start: p };
    }
  } else {
    state.selected = null;
    T.event.emit("ls-selection-started", label);
    state.drag = { type: "select", start: p };
    state.sel = { x: p.x, y: p.y, w: 0, h: 0 };
    hideToolbar();
  }
  scheduleRender();
});

canvas.addEventListener("pointermove", (e) => {
  const p = pointOf(e);
  const d = state.drag;
  if (!d) { updateCursor(p); return; }
  state.guidesX = [];
  state.guidesY = [];
  const s = state.sel;

  switch (d.type) {
    case "select":
      state.sel = rectBetween(d.start, clamp(p, screenRect()));
      break;
    case "moveSel": {
      const W = window.innerWidth, H = window.innerHeight;
      state.sel = {
        ...d.orig,
        x: Math.min(Math.max(0, d.orig.x + p.x - d.start.x), W - d.orig.w),
        y: Math.min(Math.max(0, d.orig.y + p.y - d.start.y), H - d.orig.h),
      };
      positionToolbar();
      break;
    }
    case "resizeSel":
      state.sel = resizedRect(d.orig, d.h, p.x - d.start.x, p.y - d.start.y, screenRect());
      break;
    case "draw": {
      const c = state.current;
      let q = clamp(p, s);
      if (["pen", "marker"].includes(c.tool)) {
        c.points.push(q);
      } else {
        const a = state.drawAnchor;
        const fromCenter = c.tool === "rect" && e.altKey;
        if (e.shiftKey) {
          q = clamp(constrained(a, q, c.tool === "rect"), s);
        } else if (snapping(e)) {
          q = clamp(snapPoint(q, c.tool === "rect" && !fromCenter ? a : null), s);
        }
        c.points[0] = fromCenter ? clamp({ x: 2 * a.x - q.x, y: 2 * a.y - q.y }, s) : a;
        c.points[1] = q;
      }
      break;
    }
    case "moveAnn": {
      const a = state.annotations[d.i];
      if (!a) break;
      let dx = p.x - d.start.x, dy = p.y - d.start.y;
      a.points = d.orig.map((q) => ({ ...q }));
      const ob = bounds(a);
      if (snapping(e)) {
        const t = snapTargets(d.i);
        const sx = snapOffset([ob.x + dx, midX(ob) + dx, maxX(ob) + dx], t.xs);
        const sy = snapOffset([ob.y + dy, midY(ob) + dy, maxY(ob) + dy], t.ys);
        if (sx) { dx += sx.delta; state.guidesX.push(sx.guide); }
        if (sy) { dy += sy.delta; state.guidesY.push(sy.guide); }
      }
      if (ob.w <= s.w) dx = Math.min(Math.max(dx, s.x - ob.x), maxX(s) - maxX(ob));
      if (ob.h <= s.h) dy = Math.min(Math.max(dy, s.y - ob.y), maxY(s) - maxY(ob));
      a.points = d.orig.map((q) => ({ x: q.x + dx, y: q.y + dy }));
      break;
    }
    case "endpoint": {
      const a = state.annotations[d.i];
      let q = clamp(p, s);
      const other = a.points[1 - d.k];
      if (e.shiftKey) q = clamp(constrained(other, q, false), s);
      else if (snapping(e)) q = clamp(snapPoint(q, null, d.i), s);
      a.points[d.k] = q;
      break;
    }
    case "resize": {
      const b = bounds(d.orig);
      const corners = [{ x: b.x, y: b.y }, { x: maxX(b), y: b.y }, { x: b.x, y: maxY(b) }, { x: maxX(b), y: maxY(b) }];
      const moving = corners[d.corner], anchor = corners[3 - d.corner];
      let target = { x: moving.x + p.x - d.start.x, y: moving.y + p.y - d.start.y };
      if (snapping(e)) target = snapPoint(target, null, d.i);
      target = clamp(target, s);
      const ratio = (n, o, a) => {
        const span = o - a;
        if (Math.abs(span) <= 1) return 1;
        return Math.max((n - a) / span, 6 / Math.abs(span));
      };
      let sx = ratio(target.x, moving.x, anchor.x), sy = ratio(target.y, moving.y, anchor.y);
      if (b.w <= 1) sx = sy;
      if (b.h <= 1) sy = sx;
      if (d.orig.tool === "text" || e.shiftKey) {
        const k = Math.abs(sx - 1) > Math.abs(sy - 1) ? sx : sy;
        sx = k;
        sy = k;
      }
      state.annotations[d.i] = scaled(d.orig, anchor, sx, sy);
      break;
    }
  }
  scheduleRender();
});

canvas.addEventListener("pointerup", () => {
  const d = state.drag;
  state.drag = null;
  if (!d) return;
  switch (d.type) {
    case "select": {
      const s = state.sel;
      if (s && s.w >= 4 && s.h >= 4) positionToolbar();
      else if (state.record) { state.sel = null; startRecording(true); }
      else { state.sel = null; hideToolbar(); }
      break;
    }
    case "resizeSel":
      if (state.sel.w < 4 || state.sel.h < 4) state.sel = d.orig;
      positionToolbar();
      break;
    case "draw":
      if (state.current) {
        pushHistory();
        state.annotations.push(state.current);
      }
      state.current = null;
      break;
    case "moveAnn": {
      const a = state.annotations[d.i];
      if (a && a.points.every((q, j) => q.x === d.orig[j].x && q.y === d.orig[j].y)) state.history.pop();
      break;
    }
    case "endpoint": {
      const q = state.annotations[d.i]?.points[d.k];
      if (q && q.x === d.orig.x && q.y === d.orig.y) state.history.pop();
      break;
    }
    case "resize": {
      const a = state.annotations[d.i];
      if (a && a.fontSize === d.orig.fontSize && a.points.every((q, j) => q.x === d.orig.points[j].x && q.y === d.orig.points[j].y)) {
        state.history.pop();
      }
      break;
    }
  }
  state.guidesX = [];
  state.guidesY = [];
  updateCursor();
  scheduleRender();
});

canvas.addEventListener("dblclick", (e) => {
  if (state.record) return;
  const p = pointOf(e);
  if (!state.sel || !contains(state.sel, p)) return;
  const i = hitIndex(p);
  if (i != null && state.annotations[i].tool === "text") editText(i);
});

// Scroll: resize the annotation under the pointer (or the selected one),
// otherwise change the size for the next annotation. Alt + scroll scales the whole shape.
canvas.addEventListener("wheel", (e) => {
  e.preventDefault();
  if (state.record) return;
  state.wheelAcc += -e.deltaY;
  const threshold = e.deltaMode === 0 ? 40 : 1;
  if (Math.abs(state.wheelAcc) < threshold) return;
  const step = state.wheelAcc > 0 ? 1 : -1;
  state.wheelAcc = 0;

  const p = pointOf(e);
  let target = null;
  if (!state.editor && state.sel && contains(state.sel, p)) target = hitIndex(p);
  if (target == null && state.selected != null && state.annotations[state.selected]) target = state.selected;
  if (target != null) {
    const now = Date.now();
    if (state.lastScroll?.i !== target || now - state.lastScroll.t > 800) pushHistory();
    state.lastScroll = { i: target, t: now };
    state.selected = target;
    const a = state.annotations[target];
    if (e.altKey) state.annotations[target] = scaleAroundCenter(a, step > 0 ? 1.06 : 1 / 1.06);
    else if (a.tool === "text") a.fontSize = Math.min(Math.max(8, a.fontSize + step * 2), 300);
    else a.width = Math.min(Math.max(1, a.width + step * (a.tool === "marker" ? 4 : 1)), 120);
  } else if (state.tool === "text") {
    state.fontSize = Math.min(Math.max(10, state.fontSize + step * 2), 120);
  } else {
    state.lineWidth = Math.min(Math.max(1, state.lineWidth + step), 30);
  }
  scheduleRender();
}, { passive: false });

// MARK: - Keyboard

const SHORTCUTS = { v: null, p: "pen", l: "line", a: "arrow", r: "rect", m: "marker", t: "text" };

window.addEventListener("keydown", (e) => {
  if (state.editor) return; // the text box handles its own keys
  if (state.record) {
    if (e.key === "Escape") closeAll();
    else if (e.key === "Enter" || e.key === " ") { e.preventDefault(); startRecording(!state.sel); }
    return;
  }
  const mod = e.ctrlKey || e.metaKey;
  const key = e.key.toLowerCase();
  if (mod && key === "c") { e.preventDefault(); finish("copy"); return; }
  if (mod && key === "s") { e.preventDefault(); finish("save", e.shiftKey); return; }
  if (mod && key === "z") { e.preventDefault(); undo(); return; }
  if (mod) return;

  const sel = state.selected != null ? state.annotations[state.selected] : null;
  switch (e.key) {
    case "Escape":
      if (sel) { state.selected = null; scheduleRender(); } else closeAll();
      return;
    case "Enter":
      finish("copy");
      return;
    case "Delete":
    case "Backspace":
      if (sel) {
        pushHistory();
        state.annotations.splice(state.selected, 1);
        state.selected = null;
        scheduleRender();
      }
      return;
    case "ArrowLeft": case "ArrowRight": case "ArrowUp": case "ArrowDown": {
      if (!sel) return;
      e.preventDefault();
      const step = (e.shiftKey ? 10 : 1) / state.scale;
      const dx = e.key === "ArrowLeft" ? -step : e.key === "ArrowRight" ? step : 0;
      const dy = e.key === "ArrowUp" ? -step : e.key === "ArrowDown" ? step : 0;
      if (!e.repeat) pushHistory();
      sel.points = sel.points.map((q) => ({ x: q.x + dx, y: q.y + dy }));
      scheduleRender();
      return;
    }
    case "[": case "]": case "-": case "=": case "+": {
      if (!sel) return;
      const bigger = e.key === "]" || e.key === "=" || e.key === "+";
      const f = e.shiftKey ? 0.25 : 0.1;
      pushHistory();
      state.annotations[state.selected] = scaleAroundCenter(sel, bigger ? 1 + f : 1 / (1 + f));
      scheduleRender();
      return;
    }
  }
  if (state.sel && key in SHORTCUTS) setTool(SHORTCUTS[key]);
});

// MARK: - Text

function editText(i) {
  const a = state.annotations[i];
  pushHistory();
  state.editing = { index: i, annotation: clone(a) };
  state.annotations.splice(i, 1);
  state.selected = null;
  beginText(a.points[0], a.text, a.color, a.fontSize);
}

function beginText(p, text = "", color = PALETTE[state.colorIndex], size = state.fontSize) {
  const input = document.createElement("input");
  input.className = "text-editor";
  input.value = text;
  input.style.left = `${p.x - 2}px`;
  input.style.top = `${p.y}px`;
  input.style.font = font(size);
  input.style.color = color;
  input.dataset.size = String(size);
  const light = color.toLowerCase() === PALETTE[WHITE];
  input.style.background = light ? "rgba(20,20,20,0.75)" : "rgba(255,255,255,0.75)";
  const fit = () => { input.style.width = `${Math.max(160, textSize({ text: input.value || " ", fontSize: size }).w + 24)}px`; };
  fit();
  input.addEventListener("input", fit);
  input.addEventListener("keydown", (e) => {
    e.stopPropagation();
    if (e.key === "Enter") { e.preventDefault(); commitText(); }
    else if (e.key === "Escape") { e.preventDefault(); cancelText(); }
  });
  input.addEventListener("pointerdown", (e) => e.stopPropagation());
  document.body.appendChild(input);
  state.editor = input;
  state.editorOrigin = p;
  requestAnimationFrame(() => {
    input.focus();
    input.setSelectionRange(input.value.length, input.value.length);
  });
  scheduleRender();
}

function removeEditor() {
  const input = state.editor;
  if (!input) return null;
  state.editor = null;
  input.remove();
  return input;
}

function cancelText() {
  if (!removeEditor()) return;
  if (state.editing) {
    state.annotations.splice(Math.min(state.editing.index, state.annotations.length), 0, state.editing.annotation);
    state.history.pop();
    state.editing = null;
  }
  scheduleRender();
}

function commitText() {
  const input = removeEditor();
  if (!input) return;
  const text = input.value;
  const editing = state.editing;
  state.editing = null;
  if (!text.trim()) { scheduleRender(); return; }
  const a = {
    tool: "text",
    color: input.style.color ? rgbToHex(input.style.color) : PALETTE[state.colorIndex],
    width: 0,
    points: [state.editorOrigin],
    text,
    fontSize: Number(input.dataset.size) || state.fontSize,
  };
  if (editing) {
    const i = Math.min(editing.index, state.annotations.length);
    state.annotations.splice(i, 0, a);
    state.selected = i;
  } else {
    pushHistory();
    state.annotations.push(a);
  }
  scheduleRender();
}

function rgbToHex(css) {
  const m = css.match(/\d+/g);
  if (!m || m.length < 3) return css;
  return "#" + m.slice(0, 3).map((n) => Number(n).toString(16).padStart(2, "0")).join("");
}

// MARK: - Finish

/** Crops the full-resolution screenshot and burns the annotations in. */
async function renderPNG() {
  commitText();
  const s = state.sel;
  if (!s || s.w < 1 || s.h < 1 || !state.img) return null;
  const k = state.scale;
  const x = Math.max(0, Math.round(s.x * k)), y = Math.max(0, Math.round(s.y * k));
  const w = Math.min(state.img.naturalWidth - x, Math.round(s.w * k));
  const h = Math.min(state.img.naturalHeight - y, Math.round(s.h * k));
  const out = document.createElement("canvas");
  out.width = w;
  out.height = h;
  const c = out.getContext("2d");
  c.drawImage(state.img, x, y, w, h, 0, 0, w, h);
  c.setTransform(k, 0, 0, k, -x, -y);
  state.annotations.forEach((a) => drawAnnotation(c, a));
  const blob = await new Promise((resolve) => out.toBlob(resolve, "image/png"));
  return new Uint8Array(await blob.arrayBuffer());
}

async function finish(action, quick = false) {
  const bytes = await renderPNG();
  if (!bytes) return;
  try {
    if (action === "copy") await invoke("copy_image", bytes);
    else await invoke("save_image", bytes, { headers: quick ? { "x-quick-save": "1" } : {} });
  } catch (err) {
    console.error(err);
    alert(String(err));
  }
}

function closeAll() {
  invoke("close_overlays");
}

function clearSelection() {
  removeEditor();
  state.editing = null;
  state.sel = null;
  state.selected = null;
  hideToolbar();
  scheduleRender();
}

// MARK: - Start

function resize() {
  canvas.width = Math.round(window.innerWidth * devicePixelRatio);
  canvas.height = Math.round(window.innerHeight * devicePixelRatio);
  if (state.img) state.scale = state.img.naturalWidth / window.innerWidth;
  if (state.sel) positionToolbar();
  render();
}

async function start() {
  try {
    const m = await invoke("get_mode");
    state.record = m.mode === "record";
    state.sound = m.sound;
    state.mic = m.mic;
  } catch (_) { /* older backend: screenshot mode */ }
  buildToolbar();
  T.event.listen("ls-selection-started", (e) => { if (e.payload !== label) clearSelection(); });
  window.addEventListener("resize", resize);
  const bytes = await invoke("get_capture", { index });
  const img = new Image();
  img.src = URL.createObjectURL(new Blob([bytes], { type: "image/png" }));
  await img.decode();
  state.img = img;
  resize();
  window.focus();
}

start().catch((err) => {
  console.error(err);
  closeAll();
});

// Exposed for automated tests.
window.__localshot = { state, render, renderPNG };
