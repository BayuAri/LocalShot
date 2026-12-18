# LocalShot for macOS

The native macOS app (Swift, AppKit, ScreenCaptureKit, AVFoundation): screenshots with annotations and smart guides, screen recording to MP4, and a video editor.

**How to install and use LocalShot is in the [main README](../README.md).**

## Files

| File | What it does |
|---|---|
| `Sources/LocalShot.swift` | Menu bar/Dock app, hotkeys, screenshot overlay, annotation tools, smart guides and rulers, copy/save |
| `Sources/Recorder.swift` | Screen recording: area selection, countdown, border, pause/resume, sound and microphone, click and keystroke overlays, MP4 writer |
| `Sources/Editor.swift` | Video editor: trim, timed annotations with fade, spotlight, blur, rename/move the file (QuickTime-style title popover), MP4 export |
| `Sources/LongShot.swift` | Long screenshots: auto-scroll with pixel scroll events, take-over detection, stitching, and the result window with annotations |
| `Resources/` | `Info.plist`, entitlements (microphone), app icon |
| `build.sh` | Builds a universal (Apple Silicon + Intel) `LocalShot.app` and `LocalShot.dmg` |

## Build

```bash
./build.sh      # needs Xcode or the Command Line Tools → build/LocalShot.dmg
```

`build.sh` signs the app with your **Apple Development** certificate if one is installed, so macOS keeps the Screen Recording permission between rebuilds. To get one for free: Xcode → Settings → Accounts → add your Apple ID → Manage Certificates → **+** → Apple Development. To check which certificates you have, run `security find-identity -v -p codesigning`. Certificates marked revoked or expired (`CSSMERR_…`) are skipped, and the app is signed by the certificate's hash, so a valid and a revoked certificate with the same name don't clash. Set `SIGN_IDENTITY` to choose one yourself, or `SIGN_IDENTITY=-` for ad-hoc signing.

Without a certificate the app is ad-hoc signed, and each rebuild needs the permission granted again. Run `tccutil reset ScreenCapture com.bayuari.localshot`, open LocalShot and allow it.

Pushing changes under `macos/` to `main` builds the DMG on GitHub Actions (`.github/workflows/macos.yml`).
