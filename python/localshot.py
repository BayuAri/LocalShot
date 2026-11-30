#!/usr/bin/env python3
"""
LocalShot - a Lightshot-style screenshot tool that runs 100% locally.

  * Press the hotkey (Print Screen; Cmd+Shift+2 on macOS) or run with --now
  * Drag to select an area
  * Annotate: pen, line, arrow, box, marker, text (any colour, wheel = size)
  * Ctrl+C copies to clipboard, Ctrl+S saves to disk, Esc cancels

Nothing is uploaded anywhere: the app makes no network calls at all.
"""
import argparse
import datetime
import io
import math
import os
import platform
import queue
import subprocess
import sys
import tempfile
import tkinter as tk
from tkinter import colorchooser, filedialog, messagebox

import mss
from PIL import Image, ImageColor, ImageDraw, ImageEnhance, ImageFont, ImageTk

SYSTEM = platform.system()
SAVE_DIR = os.path.join(os.path.expanduser("~"), "Pictures", "LocalShot")
DEFAULT_HOTKEY = "<cmd>+<shift>+2" if SYSTEM == "Darwin" else "<print_screen>"
PALETTE = ["#ff3b30", "#ff9500", "#ffcc00", "#34c759",
           "#007aff", "#af52de", "#000000", "#ffffff"]
TOOLS = [("pen", "Pen"), ("line", "Line"), ("arrow", "Arrow"),
         ("rect", "Box"), ("marker", "Marker"), ("text", "Text")]
ACCENT = "#1e90ff"

# Make Windows report real pixels so the overlay lines up with the capture.
if SYSTEM == "Windows":
    try:
        import ctypes
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        try:
            ctypes.windll.user32.SetProcessDPIAware()
        except Exception:
            pass


# --------------------------------------------------------------------------- #
# Helpers
# --------------------------------------------------------------------------- #
def grab_screen():
    """Capture every monitor as one image. Returns (PIL image, monitor dict)."""
    with mss.mss() as sct:
        mon = sct.monitors[0]  # the whole virtual desktop
        shot = sct.grab(mon)
        img = Image.frombytes("RGB", shot.size, shot.bgra, "raw", "BGRX")
    return img, dict(mon)


def copy_image_to_clipboard(img):
    img = img.convert("RGB")
    if SYSTEM == "Windows":
        import win32clipboard  # from pywin32
        buf = io.BytesIO()
        img.save(buf, "BMP")
        data = buf.getvalue()[14:]  # strip BMP file header -> DIB
        win32clipboard.OpenClipboard()
        try:
            win32clipboard.EmptyClipboard()
            win32clipboard.SetClipboardData(win32clipboard.CF_DIB, data)
        finally:
            win32clipboard.CloseClipboard()
    elif SYSTEM == "Darwin":
        path = os.path.join(tempfile.gettempdir(), "localshot_clip.png")
        img.save(path)
        script = f'set the clipboard to (read (POSIX file "{path}") as «class PNGf»)'
        subprocess.run(["osascript", "-e", script], check=True)
    else:
        buf = io.BytesIO()
        img.save(buf, "PNG")
        if os.environ.get("WAYLAND_DISPLAY"):
            cmd = ["wl-copy", "--type", "image/png"]
        else:
            cmd = ["xclip", "-selection", "clipboard", "-t", "image/png", "-i"]
        subprocess.run(cmd, input=buf.getvalue(), check=True)


_font_cache = {}


def load_font(px):
    px = max(6, int(px))
    if px in _font_cache:
        return _font_cache[px]
    candidates = ["arial.ttf", "Arial.ttf", "DejaVuSans.ttf",
                  "/System/Library/Fonts/Supplemental/Arial.ttf",
                  "/Library/Fonts/Arial.ttf",
                  "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"]
    font = None
    for name in candidates:
        try:
            font = ImageFont.truetype(name, px)
            break
        except OSError:
            continue
    if font is None:
        try:
            font = ImageFont.load_default(size=px)
        except TypeError:
            font = ImageFont.load_default()
    _font_cache[px] = font
    return font


def arrow_head(x0, y0, x1, y1, width):
    """Triangle points for an arrow tip at (x1, y1)."""
    ang = math.atan2(y1 - y0, x1 - x0)
    length = max(12, width * 4)
    spread = math.radians(25)
    return [(x1, y1),
            (x1 - length * math.cos(ang - spread), y1 - length * math.sin(ang - spread)),
            (x1 - length * math.cos(ang + spread), y1 - length * math.sin(ang + spread))]


def rgba(color, alpha=255):
    return ImageColor.getrgb(color)[:3] + (alpha,)


def timestamp_name():
    return datetime.datetime.now().strftime("Screenshot_%Y-%m-%d_%H-%M-%S.png")


def render_shapes(img, sel, shapes, scale):
    """Crop `img` to the selection and burn the annotations in (full resolution)."""
    x0, y0, x1, y1 = sel
    box = tuple(round(v * scale) for v in (x0, y0, x1, y1))
    out = img.crop(box).convert("RGBA")

    def P(x, y):
        return ((x - x0) * scale, (y - y0) * scale)

    for sh in shapes:
        layer = Image.new("RGBA", out.size, (0, 0, 0, 0))
        d = ImageDraw.Draw(layer)
        w = max(1, round(sh["width"] * scale))
        kind = sh["type"]
        pts = [P(*p) for p in sh["points"]]
        col = rgba(sh["color"], 110 if kind == "marker" else 255)

        if kind in ("pen", "marker"):
            if len(pts) > 1:
                d.line(pts, fill=col, width=w, joint="curve")
            r = w / 2
            for (px, py) in (pts[0], pts[-1]):  # round caps
                d.ellipse((px - r, py - r, px + r, py + r), fill=col)
        elif kind == "line":
            d.line(pts, fill=col, width=w)
        elif kind == "arrow":
            (ax, ay), (bx, by) = pts
            head = arrow_head(ax, ay, bx, by, w)
            # stop the shaft at the base of the head so the tip stays sharp
            mx = (head[1][0] + head[2][0]) / 2
            my = (head[1][1] + head[2][1]) / 2
            d.line([(ax, ay), (mx, my)], fill=col, width=w)
            d.polygon(head, fill=col)
        elif kind == "rect":
            (ax, ay), (bx, by) = pts
            d.rectangle((min(ax, bx), min(ay, by), max(ax, bx), max(ay, by)),
                        outline=col, width=w)
        elif kind == "text":
            d.text(pts[0], sh["text"], fill=col,
                   font=load_font(sh["size"] * scale))
        out = Image.alpha_composite(out, layer)
    return out.convert("RGB")


# --------------------------------------------------------------------------- #
# Full-screen selection / annotation overlay
# --------------------------------------------------------------------------- #
class Overlay:
    def __init__(self, app, img, mon):
        self.app = app
        self.img = img
        self.left, self.top = mon["left"], mon["top"]
        self.w, self.h = mon["width"], mon["height"]          # logical size
        self.scale = img.width / self.w                        # >1 on Retina

        view = img if self.scale == 1 else img.resize((self.w, self.h), Image.LANCZOS)
        self.view = view
        self.bg_photo = ImageTk.PhotoImage(ImageEnhance.Brightness(view).enhance(0.5))

        self.sel = None           # (x0, y0, x1, y1) in logical coords
        self.mode = "select"      # select | edit
        self.tool = None
        self.color = PALETTE[0]
        self.width = 4
        self.text_size = 22
        self.shapes = []          # list of dicts, each with "ids" of canvas items
        self.current = None
        self.drag_start = None
        self.crop_photo = None
        self.text_entry = None

        win = self.win = tk.Toplevel(app.root)
        win.overrideredirect(True)
        win.geometry(f"{self.w}x{self.h}+{self.left}+{self.top}")
        win.attributes("-topmost", True)
        win.configure(cursor="crosshair")

        c = self.canvas = tk.Canvas(win, width=self.w, height=self.h,
                                    highlightthickness=0, bd=0)
        c.pack(fill="both", expand=True)
        c.create_image(0, 0, image=self.bg_photo, anchor="nw")
        self.crop_item = c.create_image(0, 0, anchor="nw")
        self.border = c.create_rectangle(0, 0, 0, 0, outline=ACCENT, width=1, dash=(4, 2))
        self.size_label = c.create_text(0, 0, anchor="sw", fill="white",
                                        font=("Arial", -12, "bold"))
        self.hint = c.create_text(self.w // 2, 40, fill="white", font=("Arial", -16),
                                  text="Drag to select an area   •   Esc to cancel")
        self.toolbar_win = None

        c.bind("<ButtonPress-1>", self.on_press)
        c.bind("<B1-Motion>", self.on_drag)
        c.bind("<ButtonRelease-1>", self.on_release)
        c.bind("<MouseWheel>", self.on_wheel)
        c.bind("<Button-4>", lambda e: self.change_size(+1))
        c.bind("<Button-5>", lambda e: self.change_size(-1))
        c.bind("<Button-3>", lambda e: self.close())

        mod = "Command" if SYSTEM == "Darwin" else "Control"
        win.bind("<Escape>", lambda e: self.close())
        for m in {mod, "Control"}:
            win.bind(f"<{m}-c>", lambda e: self.copy())
            win.bind(f"<{m}-s>", lambda e: self.save())
            win.bind(f"<{m}-z>", lambda e: self.undo())
        win.bind("<Return>", lambda e: self.copy())

        win.lift()
        win.after(30, self._grab_focus)

    def _grab_focus(self):
        try:
            self.win.focus_force()
            self.canvas.focus_set()
            self.win.grab_set()
        except tk.TclError:
            pass

    # ---------------- selection ----------------
    def set_selection(self, x0, y0, x1, y1):
        x0, x1 = sorted((max(0, min(self.w, x0)), max(0, min(self.w, x1))))
        y0, y1 = sorted((max(0, min(self.h, y0)), max(0, min(self.h, y1))))
        self.sel = (x0, y0, x1, y1)
        c = self.canvas
        if x1 - x0 >= 1 and y1 - y0 >= 1:
            self.crop_photo = ImageTk.PhotoImage(self.view.crop((x0, y0, x1, y1)))
            c.itemconfigure(self.crop_item, image=self.crop_photo)
            c.coords(self.crop_item, x0, y0)
        c.coords(self.border, x0, y0, x1, y1)
        pw, ph = round((x1 - x0) * self.scale), round((y1 - y0) * self.scale)
        c.coords(self.size_label, x0 + 2, y0 - 4 if y0 > 18 else y0 + 18)
        c.itemconfigure(self.size_label, text=f"{pw} × {ph}")
        c.tag_raise(self.border)
        c.tag_raise(self.size_label)

    # ---------------- mouse ----------------
    def clamp(self, x, y):
        x0, y0, x1, y1 = self.sel
        return (min(max(x, x0), x1), min(max(y, y0), y1))

    def on_press(self, e):
        self.commit_text()
        if self.mode == "select" or self.tool is None:
            self.canvas.itemconfigure(self.hint, state="hidden")
            self.mode = "select"
            self.hide_toolbar()
            self.drag_start = (e.x, e.y)
            self.set_selection(e.x, e.y, e.x, e.y)
            return
        x, y = self.clamp(e.x, e.y)
        if self.tool == "text":
            self.start_text(x, y)
            return
        self.current = {"type": self.tool, "color": self.color, "width": self.width,
                        "points": [(x, y)] if self.tool in ("pen", "marker") else [(x, y), (x, y)],
                        "ids": []}
        if self.tool == "marker":
            self.current["width"] = self.width * 4
        self.redraw_shape(self.current)

    def on_drag(self, e):
        if self.mode == "select" and self.drag_start:
            self.set_selection(*self.drag_start, e.x, e.y)
            return
        if not self.current:
            return
        x, y = self.clamp(e.x, e.y)
        if self.current["type"] in ("pen", "marker"):
            self.current["points"].append((x, y))
        else:
            self.current["points"][1] = (x, y)
        self.redraw_shape(self.current)

    def on_release(self, e):
        if self.mode == "select" and self.drag_start:
            self.drag_start = None
            x0, y0, x1, y1 = self.sel
            if x1 - x0 < 4 or y1 - y0 < 4:      # a click, not a drag
                return
            self.mode = "edit"
            self.canvas.configure(cursor="arrow" if self.tool is None else "crosshair")
            for sh in self.shapes:              # keep annotations on top
                for i in sh["ids"]:
                    self.canvas.tag_raise(i)
            self.show_toolbar()
            return
        if self.current:
            self.shapes.append(self.current)
            self.current = None

    def on_wheel(self, e):
        self.change_size(1 if e.delta > 0 else -1)

    def change_size(self, step):
        if self.tool == "text":
            self.text_size = max(8, min(120, self.text_size + 2 * step))
        else:
            self.width = max(1, min(40, self.width + step))
        self.update_size_label()

    # ---------------- drawing on the canvas (preview) ----------------
    def redraw_shape(self, sh):
        c = self.canvas
        for i in sh["ids"]:
            c.delete(i)
        sh["ids"] = []
        pts, col, w, kind = sh["points"], sh["color"], sh["width"], sh["type"]
        flat = [v for p in pts for v in p]
        if kind in ("pen", "marker"):
            if len(pts) == 1:
                flat = flat * 2
            opts = dict(fill=col, width=w, capstyle="round", joinstyle="round", smooth=True)
            if kind == "marker" and SYSTEM != "Darwin":
                opts["stipple"] = "gray50"   # fake translucency on screen
            sh["ids"].append(c.create_line(*flat, **opts))
        elif kind == "line":
            sh["ids"].append(c.create_line(*flat, fill=col, width=w))
        elif kind == "arrow":
            (ax, ay), (bx, by) = pts
            head = arrow_head(ax, ay, bx, by, w)
            mx = (head[1][0] + head[2][0]) / 2
            my = (head[1][1] + head[2][1]) / 2
            sh["ids"].append(c.create_line(ax, ay, mx, my, fill=col, width=w))
            sh["ids"].append(c.create_polygon(*[v for p in head for v in p], fill=col, outline=col))
        elif kind == "rect":
            sh["ids"].append(c.create_rectangle(*flat, outline=col, width=w))
        elif kind == "text":
            sh["ids"].append(c.create_text(*pts[0], text=sh["text"], fill=col, anchor="nw",
                                           font=("Arial", -sh["size"])))

    # ---------------- text tool ----------------
    def start_text(self, x, y):
        ent = tk.Entry(self.canvas, fg=self.color, bg="#ffffff" if self.color != "#ffffff" else "#333333",
                       insertbackground=self.color, relief="flat", bd=0,
                       font=("Arial", -self.text_size))
        win_id = self.canvas.create_window(x, y, anchor="nw", window=ent)
        self.text_entry = (ent, win_id, x, y, self.color, self.text_size)
        ent.focus_set()
        ent.bind("<Return>", lambda e: (self.commit_text(), "break")[1])
        ent.bind("<Escape>", lambda e: (self.cancel_text(), "break")[1])
        for key in ("<Control-c>", "<Control-s>", "<Control-z>",
                    "<Command-c>", "<Command-s>", "<Command-z>"):
            try:
                ent.bind(key, lambda e: "break")
            except tk.TclError:
                pass

    def cancel_text(self):
        if self.text_entry:
            ent, win_id, *_ = self.text_entry
            self.canvas.delete(win_id)
            ent.destroy()
            self.text_entry = None
            self.canvas.focus_set()

    def commit_text(self):
        if not self.text_entry:
            return
        ent, win_id, x, y, col, size = self.text_entry
        text = ent.get()
        self.cancel_text()
        if text.strip():
            sh = {"type": "text", "color": col, "width": 1, "size": size,
                  "points": [(x, y)], "text": text, "ids": []}
            self.redraw_shape(sh)
            self.shapes.append(sh)

    # ---------------- toolbar ----------------
    def show_toolbar(self):
        if self.toolbar_win is None:
            self.build_toolbar()
        self.canvas.itemconfigure(self.toolbar_win, state="normal")
        self.toolbar.update_idletasks()
        tw, th = self.toolbar.winfo_reqwidth(), self.toolbar.winfo_reqheight()
        x0, y0, x1, y1 = self.sel
        x = min(max(0, x1 - tw), self.w - tw)
        if y1 + th + 8 <= self.h:
            y = y1 + 6
        elif y0 - th - 8 >= 0:
            y = y0 - th - 6
        else:
            y = y1 - th - 6
        self.canvas.coords(self.toolbar_win, x, y)
        self.canvas.tag_raise(self.toolbar_win)

    def hide_toolbar(self):
        if self.toolbar_win is not None:
            self.canvas.itemconfigure(self.toolbar_win, state="hidden")

    def build_toolbar(self):
        bar = self.toolbar = tk.Frame(self.canvas, bg="#f2f2f2", bd=1, relief="solid")
        btn = dict(relief="flat", bd=0, padx=8, pady=4, bg="#f2f2f2",
                   activebackground="#dcdcdc", font=("Arial", -12), cursor="hand2")
        self.tool_buttons = {}
        for key, label in TOOLS:
            b = tk.Button(bar, text=label, command=lambda k=key: self.select_tool(k), **btn)
            b.pack(side="left")
            self.tool_buttons[key] = b
        tk.Frame(bar, width=1, bg="#bbbbbb").pack(side="left", fill="y", padx=4, pady=3)

        self.swatches = []
        for col in PALETTE:
            s = tk.Label(bar, bg=col, width=2, height=1, bd=1, relief="solid", cursor="hand2")
            s.pack(side="left", padx=2, pady=4)
            s.bind("<Button-1>", lambda e, cc=col: self.select_color(cc))
            self.swatches.append((col, s))
        tk.Button(bar, text="+", command=self.pick_color, **btn).pack(side="left")
        self.size_lbl = tk.Label(bar, bg="#f2f2f2", fg="#555", font=("Arial", -11), width=6)
        self.size_lbl.pack(side="left")
        tk.Frame(bar, width=1, bg="#bbbbbb").pack(side="left", fill="y", padx=4, pady=3)

        tk.Button(bar, text="Undo", command=self.undo, **btn).pack(side="left")
        tk.Button(bar, text="Copy", command=self.copy, **btn).pack(side="left")
        tk.Button(bar, text="Save", command=self.save, **btn).pack(side="left")
        tk.Button(bar, text="✕", command=self.close, fg="#c00", **btn).pack(side="left")

        self.toolbar_win = self.canvas.create_window(0, 0, anchor="nw", window=bar)
        self.select_color(self.color)
        self.update_size_label()

    def select_tool(self, key):
        self.commit_text()
        self.tool = None if self.tool == key else key
        for k, b in self.tool_buttons.items():
            b.configure(bg="#cfe3ff" if k == self.tool else "#f2f2f2")
        self.canvas.configure(cursor="xterm" if self.tool == "text"
                              else "crosshair" if self.tool else "arrow")
        self.update_size_label()

    def select_color(self, col):
        self.color = col
        for c, s in self.swatches:
            s.configure(relief="sunken" if c == col else "solid",
                        bd=3 if c == col else 1)

    def pick_color(self):
        self.win.attributes("-topmost", False)
        res = colorchooser.askcolor(color=self.color, parent=self.win)
        self.win.attributes("-topmost", True)
        if res and res[1]:
            self.select_color(res[1])

    def update_size_label(self):
        if hasattr(self, "size_lbl"):
            self.size_lbl.configure(text=f"{self.text_size}px" if self.tool == "text"
                                    else f"{self.width}px")

    # ---------------- actions ----------------
    def undo(self):
        if self.text_entry:
            self.cancel_text()
            return
        if self.shapes:
            for i in self.shapes.pop()["ids"]:
                self.canvas.delete(i)

    def result(self):
        self.commit_text()
        if not self.sel or self.mode != "edit":
            return None
        return render_shapes(self.img, self.sel, self.shapes, self.scale)

    def copy(self):
        img = self.result()
        if img is None:
            return
        try:
            copy_image_to_clipboard(img)
        except Exception as exc:
            self.win.attributes("-topmost", False)
            messagebox.showerror("LocalShot", f"Could not copy to clipboard:\n{exc}", parent=self.win)
            return
        print("Copied screenshot to clipboard")
        self.close()

    def save(self):
        img = self.result()
        if img is None:
            return
        os.makedirs(SAVE_DIR, exist_ok=True)
        if self.app.quick_save:
            path = os.path.join(SAVE_DIR, timestamp_name())
        else:
            self.win.attributes("-topmost", False)
            self.win.grab_release()
            path = filedialog.asksaveasfilename(
                parent=self.win, initialdir=SAVE_DIR, initialfile=timestamp_name(),
                defaultextension=".png",
                filetypes=[("PNG image", "*.png"), ("JPEG image", "*.jpg *.jpeg")])
            if not path:
                self.win.attributes("-topmost", True)
                self._grab_focus()
                return
        if path.lower().endswith((".jpg", ".jpeg")):
            img.save(path, quality=92)
        else:
            img.save(path)
        print(f"Saved {path}")
        self.close()

    def close(self):
        try:
            self.win.grab_release()
        except tk.TclError:
            pass
        self.win.destroy()
        self.app.overlay_closed()


# --------------------------------------------------------------------------- #
# Application: hidden Tk root + global hotkey listener
# --------------------------------------------------------------------------- #
class App:
    def __init__(self, hotkey, oneshot=False, quick_save=False, delay=0):
        self.root = tk.Tk()
        self.root.withdraw()
        self.oneshot = oneshot
        self.quick_save = quick_save
        self.busy = False
        self.requests = queue.Queue()

        if oneshot:
            self.root.after(int(delay * 1000) + 50, self.capture)
        else:
            self.start_hotkey(hotkey)
            self.root.after(100, self.poll)

    def start_hotkey(self, hotkey):
        try:
            from pynput import keyboard
        except ImportError:
            sys.exit("pynput is not installed - run: pip install pynput  (or use --now)")
        self.listener = keyboard.GlobalHotKeys({hotkey: lambda: self.requests.put(1)})
        self.listener.daemon = True
        self.listener.start()
        print(f"LocalShot running. Press {hotkey} to take a screenshot (Ctrl+C here to quit).")

    def poll(self):
        try:
            while True:
                self.requests.get_nowait()
                self.capture()
        except queue.Empty:
            pass
        self.root.after(100, self.poll)

    def capture(self):
        if self.busy:
            return
        self.busy = True
        try:
            img, mon = grab_screen()
        except Exception as exc:
            self.busy = False
            print(f"Screen capture failed: {exc}", file=sys.stderr)
            if self.oneshot:
                self.root.quit()
            return
        Overlay(self, img, mon)

    def overlay_closed(self):
        self.busy = False
        if self.oneshot:
            self.root.quit()

    def run(self):
        try:
            self.root.mainloop()
        except KeyboardInterrupt:
            pass


def main():
    ap = argparse.ArgumentParser(description="Lightshot-style local screenshot tool")
    ap.add_argument("--now", action="store_true", help="take one screenshot immediately, then exit")
    ap.add_argument("--delay", type=float, default=0, help="seconds to wait before --now capture")
    ap.add_argument("--hotkey", default=DEFAULT_HOTKEY,
                    help=f"global hotkey in pynput format (default: {DEFAULT_HOTKEY})")
    ap.add_argument("--quick-save", action="store_true",
                    help=f"Save writes straight to {SAVE_DIR} without a dialog")
    args = ap.parse_args()
    App(args.hotkey, oneshot=args.now, quick_save=args.quick_save, delay=args.delay).run()


if __name__ == "__main__":
    main()
