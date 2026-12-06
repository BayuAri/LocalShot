# LocalShot

Lightshot-style screenshots — and, on macOS, screen recordings and a video editor — that **never leave your computer**. No uploads, no account, no network calls.

| Platform | App | Folder | Status |
|---|---|---|---|
| **macOS 14+** | Native Swift app: screenshots, annotations, screen recording (MP4), video editor | [`macos/`](macos/) | Full feature set |
| **Windows 10/11, Linux** | Tauri app: screenshots and annotations | [`desktop/`](desktop/) | v1: screenshots. Recording and the editor are coming next |

## Download

Get the latest build from **Releases**, or from the **Actions** tab (open the latest run and download the artifact):

- macOS: `LocalShot.dmg`
- Windows: `LocalShot_x.y.z_x64-setup.exe`
- Linux: `LocalShot_x.y.z_amd64.AppImage` or `.deb`

## Repository layout

```
macos/     Swift app (AppKit, ScreenCaptureKit) + build.sh → .dmg
desktop/   Tauri 2 app (Rust + HTML/JS) → Windows installer, Linux AppImage/.deb
python/    The first prototype (Python/Tkinter), kept for reference
.github/workflows/
  macos.yml     builds the .dmg when macos/ changes
  desktop.yml   builds Windows and Linux when desktop/ changes
```

Pushing a tag like `v1.0.0` builds all three and attaches them to a GitHub Release.
