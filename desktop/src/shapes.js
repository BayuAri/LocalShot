// Shared annotation model and drawing, used by the screenshot overlay and the video editor.
// Annotation: {tool: "pen"|"line"|"arrow"|"rect"|"marker"|"text", color, width, points:[{x,y}], text, fontSize}

export const PALETTE = ["#ff3b30", "#ff9500", "#ffcc00", "#34c759", "#007aff", "#af52de", "#000000", "#ffffff"];
export const WHITE = 7;
export const HANDLE_R = 9;
export const ACCENT = "#0a84ff";
export const FONT = 'system-ui, -apple-system, "Segoe UI", Ubuntu, "Noto Sans", sans-serif';

// MARK: - Geometry

export const rectBetween = (a, b) => ({ x: Math.min(a.x, b.x), y: Math.min(a.y, b.y), w: Math.abs(a.x - b.x), h: Math.abs(a.y - b.y) });
export const maxX = (r) => r.x + r.w;
export const maxY = (r) => r.y + r.h;
export const midX = (r) => r.x + r.w / 2;
export const midY = (r) => r.y + r.h / 2;
export const inset = (r, d) => ({ x: r.x + d, y: r.y + d, w: r.w - 2 * d, h: r.h - 2 * d });
export const contains = (r, p) => p.x >= r.x && p.x <= maxX(r) && p.y >= r.y && p.y <= maxY(r);
export const clamp = (p, r) => ({ x: Math.min(Math.max(p.x, r.x), maxX(r)), y: Math.min(Math.max(p.y, r.y), maxY(r)) });
export const dist = (a, b) => Math.hypot(a.x - b.x, a.y - b.y);
export const clone = (a) => ({ ...a, points: a.points.map((p) => ({ ...p })) });
export const font = (size) => `600 ${size}px ${FONT}`;

export function distToSegment(p, a, b) {
  const dx = b.x - a.x, dy = b.y - a.y;
  const len2 = dx * dx + dy * dy;
  if (len2 === 0) return dist(p, a);
  const t = Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2));
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
}

export function arrowHead(a, b, width) {
  const ang = Math.atan2(b.y - a.y, b.x - a.x);
  const len = Math.max(12, width * 4);
  const spread = (25 * Math.PI) / 180;
  return [
    b,
    { x: b.x - len * Math.cos(ang - spread), y: b.y - len * Math.sin(ang - spread) },
    { x: b.x - len * Math.cos(ang + spread), y: b.y - len * Math.sin(ang + spread) },
  ];
}

const measure = document.createElement("canvas").getContext("2d");

export function textSize(a) {
  measure.font = font(a.fontSize);
  return { w: measure.measureText(a.text).width, h: a.fontSize * 1.2 };
}

export function bounds(a) {
  if (a.tool === "text") {
    const s = textSize(a);
    return { x: a.points[0].x, y: a.points[0].y, w: s.w, h: s.h };
  }
  const xs = a.points.map((p) => p.x), ys = a.points.map((p) => p.y);
  const x = Math.min(...xs), y = Math.min(...ys);
  return { x, y, w: Math.max(...xs) - x, h: Math.max(...ys) - y };
}

export function hitAnnotation(a, p, edgeOnly = false) {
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

/** 8 handles of a rect: TL, T, TR, R, BR, B, BL, L. */
export function rectHandles(r) {
  return [
    { x: r.x, y: r.y }, { x: midX(r), y: r.y }, { x: maxX(r), y: r.y }, { x: maxX(r), y: midY(r) },
    { x: maxX(r), y: maxY(r) }, { x: midX(r), y: maxY(r) }, { x: r.x, y: maxY(r) }, { x: r.x, y: midY(r) },
  ];
}

export function resizedRect(r, h, dx, dy, limits) {
  let x0 = r.x, x1 = maxX(r), y0 = r.y, y1 = maxY(r);
  if ([0, 6, 7].includes(h)) x0 += dx;
  if ([2, 3, 4].includes(h)) x1 += dx;
  if ([0, 1, 2].includes(h)) y0 += dy;
  if ([4, 5, 6].includes(h)) y1 += dy;
  return rectBetween(clamp({ x: x0, y: y0 }, limits), clamp({ x: x1, y: y1 }, limits));
}

export const isLine = (a) => a.tool === "line" || a.tool === "arrow";
export const pad = (a) => Math.max(4, a.width / 2 + 3);

export function cornerHandles(a) {
  if (isLine(a)) return [];
  const r = inset(bounds(a), -pad(a));
  return [{ x: r.x, y: r.y }, { x: maxX(r), y: r.y }, { x: r.x, y: maxY(r) }, { x: maxX(r), y: maxY(r) }];
}

/** Scale relative to `anchor`; text keeps proportions and changes font size. */
export function scaled(a, anchor, sx, sy) {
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

export function scaleAroundCenter(a, f) {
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

export function constrained(a, b, square) {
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


// MARK: - Drawing

export function roundRect(c, x, y, w, h, r) {
  c.beginPath();
  c.moveTo(x + r, y);
  c.arcTo(x + w, y, x + w, y + h, r);
  c.arcTo(x + w, y + h, x, y + h, r);
  c.arcTo(x, y + h, x, y, r);
  c.arcTo(x, y, x + w, y, r);
  c.closePath();
}

export function withAlpha(hex, alpha) {
  const n = parseInt(hex.slice(1), 16);
  return `rgba(${(n >> 16) & 255}, ${(n >> 8) & 255}, ${n & 255}, ${alpha})`;
}

export function drawAnnotation(c, a) {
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


// MARK: - Icons

export const ICONS = {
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
  spotlight: '<circle cx="12" cy="12" r="5" fill="currentColor"/><path d="M12 2v3M12 19v3M2 12h3M19 12h3M4.9 4.9l2.1 2.1M17 17l2.1 2.1M4.9 19.1L7 17M17 7l2.1-2.1" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  blur: '<path d="M3 3l18 18" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><path d="M10.6 5.1A10 10 0 0122 12a11 11 0 01-3 4M6.6 6.6A11 11 0 002 12s3.5 7 10 7a9.7 9.7 0 005.4-1.6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  play: '<path d="M8 5v14l11-7z" fill="currentColor"/>',
  pause: '<rect x="6" y="5" width="4" height="14" rx="1" fill="currentColor"/><rect x="14" y="5" width="4" height="14" rx="1" fill="currentColor"/>',
  crop: '<path d="M6 2v14a2 2 0 0 0 2 2h14M2 6h14a2 2 0 0 1 2 2v14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  long: '<rect x="5" y="2" width="14" height="20" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M12 7v9M8.5 12.5L12 16l3.5-3.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  close: '<path d="M6 6l12 12M18 6L6 18" stroke="#ff6961" stroke-width="2.2" stroke-linecap="round"/>',
  record: '<circle cx="12" cy="12" r="8" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="12" cy="12" r="4" fill="currentColor"/>',
  screen: '<rect x="3" y="4" width="18" height="12" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M9 20h6M12 16v4" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  sound: '<path d="M4 9h4l5-4v14l-5-4H4z" fill="currentColor"/><path d="M16 8.5a5 5 0 010 7M18.5 6a8.5 8.5 0 010 12" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  soundOff: '<path d="M4 9h4l5-4v14l-5-4H4z" fill="currentColor"/><path d="M16 9l6 6M22 9l-6 6" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  mic: '<rect x="9" y="3" width="6" height="11" rx="3" fill="currentColor"/><path d="M5 11a7 7 0 0014 0M12 18v3" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  micOff: '<rect x="9" y="3" width="6" height="11" rx="3" fill="currentColor" opacity=".45"/><path d="M5 11a7 7 0 0014 0M12 18v3M4 4l16 16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
};
export function svg(name) {
  return `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[name]}</svg>`;
}

