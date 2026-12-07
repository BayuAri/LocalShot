# LocalShot for Windows and Linux

A tray app built with [Tauri 2](https://tauri.app): Rust for the system side (hotkeys, capture, clipboard, saving, recording with ffmpeg) and plain HTML/JS (no framework or bundler) for the on-screen UI.

**How to install and use LocalShot is in the [main README](../README.md).**

## Files

| File | What it does |
|---|---|
| `src-tauri/src/lib.rs` | Tray menu, global hotkeys, multi-monitor capture (xcap), overlay windows, clipboard, saving |
| `src-tauri/src/recorder.rs` | Screen recording with ffmpeg: segments for pause/resume, joining and audio mixing, border/effects/control-bar windows, global click and keystroke listener (rdev), Windows audio capture (cpal) |
| `src/overlay.html/.js/.css` | Screenshot editor and the area picker for recordings |
| `src/fx.html/.js` | Click ripples, keystroke pill and countdown (these are recorded) |
| `src/border.html` | Red border around the recorded area (kept out of the video) |
| `src/recbar.html` | Floating timer with pause and stop |
| `src/shapes.js` | Annotation model, drawing and hit-testing shared by the screenshot overlay and the editor |
| `src/editor.html/.js/.css` | Video editor: trim strip, timing lanes, annotations, spotlight, blur |
| `src-tauri/src/editor.rs` | Opens editor windows, serves the video to the editor over loopback HTTP, exports with ffmpeg |
| `src-tauri/src/longshot.rs` | Long screenshots: parks the mouse, scrolls with simulated wheel events (rdev), detects when you take over, captures the area after each step |
| `src-tauri/src/stitch.rs` | Finds how far each frame scrolled (row signatures, sticky header/footer detection) and stitches the frames; unit tests with `cargo test` |
| `src/long.html/.js/.css` | Image editor (long screenshots and Edit Image…): image in bands, fit or fit-width, annotations, spotlight, mosaic blur, copy/save in bands, drop to open |
| `src/longbar.html` | Control bar under the area: height so far, Cancel, Done |

### Recording pipeline

- **Windows:** the bundled `ffmpeg.exe` captures with `ddagrab` (Desktop Duplication) and encodes H.264 with OpenH264, falling back to Media Foundation, `gdigrab` or MPEG-4. Computer sound (WASAPI loopback) and the microphone are captured with cpal into WAV files and mixed in when the recording finishes. The border and control bar use `WDA_EXCLUDEFROMCAPTURE`, so they're never recorded.
- **Linux (X11):** the system ffmpeg captures with `x11grab` + libx264, and sound comes from PulseAudio/PipeWire (`@DEFAULT_MONITOR@` and the default microphone).
- **Pause:** each pause ends an ffmpeg segment; at the end the segments are joined without re-encoding.

### Editor pipeline

- **Playback:** the web view's `<video>` element. The file is streamed from a small HTTP server bound to `127.0.0.1` with a random token per file and Range support, because WebKitGTK can't stream media from custom protocols.
- **Export:** each annotation is rendered to a transparent PNG (shapes, text, spotlight) or sent as a rectangle (blur). ffmpeg trims the source (`-ss`/`-to`) and layers them with `overlay=…:enable='between(t,…)'`, `boxblur` and alpha `fade` filters.

## Build

Requirements: Rust (stable), Node 18+. On Linux also the libraries installed in `.github/workflows/desktop.yml` (WebKitGTK 4.1, AppIndicator, libxdo, libxtst, PipeWire headers).

```bash
npm install
npx tauri dev       # run
npx tauri build     # installer / packages for this OS
```

On Windows, place an `ffmpeg.exe` at `src-tauri/binaries/ffmpeg-x86_64-pc-windows-msvc.exe` first (CI downloads the newest static LGPL build from BtbN/FFmpeg-Builds automatically). The Linux packages are built on Ubuntu 24.04 and need PipeWire 1.0+.
