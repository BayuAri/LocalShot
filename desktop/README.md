# LocalShot for Windows and Linux

A tray app built with [Tauri 2](https://tauri.app): Rust for the system side (hotkey, capture, clipboard, saving), plain HTML/JS for the screenshot editor. Everything stays on your computer.

## Use

| Action | How |
|---|---|
| Take a screenshot | **Ctrl+Shift+2** (or **Print Screen** if the system lets LocalShot have it), or tray icon → Take Screenshot |
| Select an area | Drag. Resize it with the 8 white handles. With the Move tool, drag inside it to move it |
| Tools | Move **V**, Pen **P**, Line **L**, Arrow **A**, Box **R**, Marker **M**, Text **T**, plus 8 colours |
| Straight lines / squares | Hold **Shift**. **Alt** draws a box from its centre |
| Smart guides | Shapes snap to the centre and edges of the area and of other annotations (pink guides), with live sizes and distances. Hold **Ctrl** to draw without snapping |
| Edit annotations | Drag to move (any tool except Pen/Marker). Corner handles resize, round end handles re-aim arrows and lines. **Double-click text** to edit it |
| Resize with the scroll wheel | Point at an annotation and scroll (thickness or text size). **Alt + scroll** scales the whole shape. **[ ]** keys also scale the selection |
| Nudge / delete | Arrow keys (Shift: 10 px) / **Delete** |
| Undo | **Ctrl+Z** |
| Copy | **Ctrl+C** or **Enter** |
| Save | **Ctrl+S** (asks where; default `Pictures/LocalShot`). **Ctrl+Shift+S** saves straight there without asking |
| Cancel | **Esc** or right-click |

### Platform notes

- **Linux versions:** the AppImage and .deb are built on Ubuntu 24.04, so they need a distro from 2024 or later (Ubuntu 24.04+, Debian 13, Fedora 40+, current Arch/openSUSE). The screen-capture library needs PipeWire 1.0 or newer.

- **Windows 11:** if Print Screen opens the Snipping Tool, use Ctrl+Shift+2, or turn off *Settings → Accessibility → Keyboard → Use the Print screen key to open screen capture*.
- **Linux (X11):** everything works.
- **Linux (Wayland):** screenshots go through the desktop's screenshot portal, which may ask for permission. Global hotkeys may need to be set in your desktop's keyboard settings instead (point them at `localshot`). A tray icon needs an AppIndicator-capable panel (built in on KDE and Ubuntu; GNOME needs the *AppIndicator* extension).

## Build

Requirements: Rust (stable), Node 18+, and on Linux the WebKitGTK/AppIndicator libraries (see `.github/workflows/desktop.yml`).

```bash
cd desktop
npm install
npx tauri dev                    # run it
npx tauri build                  # installer for this OS
```

The overlay UI lives in `src/` (no framework, no bundler). The Rust side is `src-tauri/src/lib.rs`.
