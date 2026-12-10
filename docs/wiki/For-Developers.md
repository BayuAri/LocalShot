# For Developers

LocalShot is two native apps in one repository, sharing the same features and shortcuts.

## Repository layout

```
macos/      Native Swift app (AppKit, ScreenCaptureKit, AVFoundation) → LocalShot.dmg
desktop/    Tauri 2 app for Windows and Linux (Rust + HTML/JS) → setup.exe, AppImage, .deb
python/     The first prototype (Python/Tkinter), kept for reference
docs/wiki/  These wiki pages; edit them here, not in the Wiki tab
.github/workflows/
  macos.yml     builds the .dmg when macos/ changes
  desktop.yml   builds Windows and Linux when desktop/ changes
  wiki.yml      publishes docs/wiki/ to the wiki after each merge
  release-downloads.yml  adds a Downloads table with live counters to each release
```

### macOS (`macos/`)

| File | What it does |
|---|---|
| `Sources/LocalShot.swift` | App delegate, menu bar, hotkeys, screenshot overlay, annotations, smart guides |
| `Sources/Recorder.swift` | Area selection, ScreenCaptureKit recording, pause, control bar, click and keystroke overlays |
| `Sources/Editor.swift` | Video editor: trim, timed annotations, spotlight, blur, MP4 export |
| `Sources/LongShot.swift` | Long screenshots (auto-scroll, stitching) and the image editor (annotations, crop) |
| `build.sh` | Builds a universal `.app` and the `.dmg` |

### Windows & Linux (`desktop/`)

| File | What it does |
|---|---|
| `src-tauri/src/lib.rs` | Tray, hotkeys, capture, clipboard, saving, commands |
| `src-tauri/src/recorder.rs` | Recording with ffmpeg, click and keystroke capture, helper windows, settings |
| `src-tauri/src/editor.rs` | Video editor windows, loopback media server, ffmpeg export |
| `src-tauri/src/longshot.rs` | Long screenshots (auto-scroll with rdev, take-over) and opening image files |
| `src-tauri/src/stitch.rs` | Frame stitching with sticky header/footer detection (unit tests: `cargo test`) |
| `src/overlay.*` | Screenshot and area-selection overlay |
| `src/long.*` | Image editor |
| `src/editor.*` | Video editor UI |
| `src/shapes.js` | Annotation drawing shared by all editors |
| `src/fx.*`, `border.html`, `recbar.html`, `longbar.html` | Recording and long-screenshot overlays |

## Building from source

**macOS** (Xcode or the Command Line Tools):
```bash
cd macos && ./build.sh          # → macos/build/LocalShot.dmg
```
`build.sh` signs with your **Apple Development** certificate when one is installed, so the Screen Recording permission survives rebuilds. To get one for free: Xcode → Settings → Accounts → add your Apple ID → Manage Certificates → **+** → Apple Development.

**Windows / Linux** (Rust and Node 18+; on Linux also the WebKitGTK and AppIndicator libraries listed in `.github/workflows/desktop.yml`):
```bash
cd desktop
npm install
npx tauri dev        # run it
npx tauri build      # installer / packages for this OS
```
On Windows, put an `ffmpeg.exe` at `desktop/src-tauri/binaries/ffmpeg-x86_64-pc-windows-msvc.exe` before building (CI downloads one automatically). On Linux, install ffmpeg from your package manager.

## How releases are made

1. Changes go into `main` through pull requests (**Squash and merge**, so the commits are signed by GitHub).
2. Pushing to `main` builds whichever app changed.
3. Publishing a GitHub Release with a new tag such as `v1.2.3` builds all three apps and attaches `LocalShot.dmg`, the Windows installer, the AppImage and the `.deb` to that release. The version number comes from the tag.
4. When the files are attached, the **Release downloads** workflow adds a *Downloads* table to the release notes, with a live counter per file (shields.io badges reading GitHub's download counts). Run it by hand from **Actions → Release downloads → Run workflow** to refresh every release.

## Editing the wiki

The wiki pages live in `docs/wiki/` in the repository. Change them in a pull request; after it's merged, the **Wiki** workflow copies them to the Wiki tab. Edits made directly in the Wiki tab are overwritten by the next update.

## Contributing

Ideas and bug reports are welcome as [issues](https://github.com/BayuAri/LocalShot/issues). LocalShot is built for QA work, so reports from testers about what slows down their bug reporting are the most useful kind.
