# LocalShot

Lightshot-style screenshots, screen recordings and a video editor that **never leave your computer**: no uploads, no account, no network calls.

Press a hotkey, drag over part of the screen, mark it up with arrows, boxes and text, then copy or save it. Or record that area to an `.mp4`, with your clicks and shortcuts shown in the video.

| | macOS | Windows | Linux |
|---|:-:|:-:|:-:|
| Screenshots + annotations + smart guides | ✅ | ✅ | ✅ |
| Screen recording to MP4 (pause, sound, clicks, keystrokes) | ✅ | ✅ | ✅ X11 |
| Video editor (trim, timed annotations, blur, spotlight) | ✅ | coming next | coming next |

---

## Built by a QA engineer, for QA work

LocalShot was built by a QA engineer to cover the evidence-gathering part of everyday testing work: capture the defect, point at it, and get it into the ticket fast. It does that without sending anything to a third-party server.

**Why local-only matters in QA.** Testers routinely capture staging and internal environments, test accounts, client products under NDA, and real customer data. Many screenshot tools upload captures to the cloud, or generate share links, by default. LocalShot never makes a network call, so evidence stays on the tester's machine until it is pasted into the team's own tracker.

### How it maps to real QA tasks

| QA task | What LocalShot gives you |
|---|---|
| **Filing a bug with a screenshot** | Hotkey → select the area → arrow at the defect, box around it, text label (e.g. *Expected: 3 items · Actual: 2*) → **copy** → paste straight into Jira, Linear, Azure DevOps or a GitHub issue |
| **Visual / layout bugs** | Smart guides show **pixel sizes and distances** while you draw, so you can report "the button is 12 px off-centre" or "padding is 16 px instead of 24 px" with the measurement visible in the screenshot |
| **Steps-to-reproduce videos** | Record just the app window area. **Clicks show as rings and shortcuts as on-screen keys**, so developers see exactly what was clicked and pressed, with no narration needed |
| **Long or flaky reproductions** | **Pause** while you reset test data, wait for a deploy or retry a step. The paused time is cut out, so the video only shows the steps that matter |
| **Protecting sensitive data** | Typing is **hidden by default** in recordings, so passwords entered during login flows don't end up in the video. On macOS, **blur** emails, tokens or customer details in the editor before sharing |
| **Making the defect obvious** | On macOS, **trim** the video to the failing moment, add **timed arrows and labels**, and use **spotlight** to dim everything except the broken element |
| **Cross-platform testing** | The same tool and the same workflow on macOS, Windows and Linux test machines |
| **Restricted or offline labs** | Works fully offline, with no account and no sign-in, which also suits locked-down client laptops and air-gapped test environments |

### Example: a bug report in under a minute

1. Reproduce the issue, then press **Ctrl+Shift+2** (**⇧⌘2** on macOS).
2. Drag over the broken part of the page.
3. Press **A** and draw an arrow at the problem, **R** to box it, then **T** to type *"Total should be $120.00"*.
4. Press **Enter** to copy, and paste it into the ticket.

For behaviour bugs, press **Ctrl+Shift+Alt+2** (**⌥⇧⌘2** on macOS) instead, record the steps, and stop. The `.mp4` is ready to attach, with every click and shortcut visible.

---

## Contents

- [Built by a QA engineer, for QA work](#built-by-a-qa-engineer-for-qa-work)
- [Download and install](#download-and-install)
- [Screenshots](#screenshots)
- [Smart guides](#smart-guides)
- [Screen recording](#screen-recording)
- [Video editor (macOS)](#video-editor-macos)
- [Settings and folders](#settings-and-folders)
- [Platform notes](#platform-notes)
- [Repository](#repository)
- [Building from source](#building-from-source)

---

## Download and install

Get the latest version from **[Releases](../../releases)**, or from the **[Actions](../../actions)** tab (open the newest successful run and download the artifact).

### macOS 14 Sonoma or later (Apple Silicon and Intel)

1. Open `LocalShot.dmg` and drag **LocalShot** into **Applications**.
2. The app isn't notarized by Apple, so macOS blocks the first launch. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to LocalShot. (Or run `xattr -dr com.apple.quarantine /Applications/LocalShot.app` in Terminal.)
3. Allow **Screen Recording** when asked: System Settings → Privacy & Security → **Screen & System Audio Recording**. Then quit and reopen LocalShot.
4. For screen recordings with keystrokes, also allow **Accessibility**. For the microphone, allow **Microphone**.

LocalShot sits in the **menu bar** (viewfinder icon) and the **Dock**. Clicking the Dock icon takes a screenshot.

### Windows 10 (2004+) / 11

1. Run `LocalShot_x.y.z_x64-setup.exe`. It installs for your user account, with no admin rights needed. If SmartScreen warns about an unknown publisher, click **More info → Run anyway**.
2. LocalShot starts in the **system tray** (by the clock; it may be under the **^** arrow).

### Linux (2024 or newer distros: Ubuntu 24.04+, Debian 13, Fedora 40+, current Arch/openSUSE)

- **Debian/Ubuntu:** `sudo apt install ./LocalShot_x.y.z_amd64.deb` (this also installs ffmpeg).
- **Any distro:** make the AppImage executable (`chmod +x LocalShot_*.AppImage`) and run it. For screen recording, install **ffmpeg** with your package manager.

LocalShot sits in the **tray**. GNOME needs the *AppIndicator and KStatusNotifierItem Support* extension to show tray icons; KDE, Ubuntu, Xfce and Cinnamon show them out of the box.

---

## Screenshots

| Action | macOS | Windows & Linux |
|---|---|---|
| Take a screenshot | **⇧⌘2** (changeable in the menu), or menu bar → Take Screenshot, or click the Dock icon | **Ctrl+Shift+2** or **Print Screen**, or tray → Take Screenshot |
| Select an area | Drag | Drag |
| Resize / move the area | Drag the 8 white handles. With the Move tool, drag inside it | Same |
| Tools | Move **V** · Pen **P** · Line **L** · Arrow **A** · Box **R** · Marker **M** · Text **T** | Same |
| Colour | Click one of the 8 colours (also recolours the selected annotation) | Same |
| Straight lines / squares | Hold **Shift** while drawing | Hold **Shift** |
| Box from its centre | Hold **⌥ Option** | Hold **Alt** |
| Move an annotation | Drag it (with any tool except Pen/Marker, or the Move tool) | Same |
| Nudge | Arrow keys (Shift: 10 px) | Same |
| Re-aim an arrow or line | Select it, drag the round handle at either end | Same |
| Resize an annotation | Select it, drag a square corner handle (Shift keeps proportions), or press **]** / **[** | Same |
| Thicker / thinner, bigger / smaller text | Point at it and **scroll**. **⌥ + scroll** scales the whole shape | **Scroll**. **Alt + scroll** scales the whole shape |
| Size for the next annotation | Scroll over empty space | Same |
| Edit text | Double-click it | Same |
| Delete an annotation | Select it, press **Delete** | Same |
| Undo | **⌘Z** | **Ctrl+Z** |
| Copy to clipboard | **⌘C** or **Return** | **Ctrl+C** or **Enter** |
| Save | **⌘S** (PNG or JPG) | **Ctrl+S** (asks where). **Ctrl+Shift+S** saves straight to the screenshots folder |
| Cancel | **Esc** or right-click | Same |

## Smart guides

Drawing and moving work like Miro or Figma:

- **Snapping:** shapes snap to the **centre and edges** of the selected area and of other annotations, and a **pink guide line** shows the alignment. Boxes also snap by their own centre, so centring something is automatic.
- **Measurements:** while drawing you see a box's size (W × H) or an arrow's length and angle, and when moving, the X/Y position. Dashed pink lines show the distance in pixels to each edge of the area.
- **Rulers (macOS):** pixel rulers along the top and left edges, with the current shape's span highlighted.
- **Draw without snapping:** hold **⌘** (macOS) or **Ctrl** (Windows/Linux) while dragging. On macOS you can switch it off entirely with **Smart Guides & Rulers** in the menu.

---

## Screen recording

| Action | macOS | Windows & Linux |
|---|---|---|
| Start | **⌥⇧⌘2** (changeable), or menu bar → Record Screen | **Ctrl+Shift+Alt+2**, or tray → Record Screen |
| Choose what to record | Drag an area, then adjust it with the handles or drag inside it to move it. Press **Record** or **Return**. **Click without dragging** = full screen | Same (**Enter** to start) |
| Sound | Speaker and microphone buttons on the bar | Same |
| Pause / resume | **⏸** next to the menu-bar timer, or **⌥⇧⌘P** | **⏸** on the floating control bar, tray → Pause, or **Ctrl+Shift+Alt+P** |
| Stop | Click the red **■ 0:12** timer in the menu bar, press the start hotkey again, or click the Dock icon | **■** on the control bar, tray → Stop Recording, or **Ctrl+Shift+Alt+2** again |

While recording:

- **Border:** a red border marks the area on screen. It is never in the video. While paused it turns **orange and dashed**, nothing is recorded, and the video continues without a gap.
- **Countdown:** a 3-2-1 countdown runs first. It can be turned off.
- **Clicks:** each one shows a ring in the video, yellow for left and blue for right.
- **Keystrokes:** shortcuts you press appear as a pill at the top of the recorded area, for example **⌘ Z** or **Ctrl + Z**. Ordinary typing stays hidden (so passwords never end up in a video) unless you turn on **Show All Typing**. LocalShot's own hotkeys are never shown.
- **Sound:** computer sound and microphone are mixed into one audio track, so every player plays both.

**When you stop**, the video is saved as an H.264/AAC **.mp4**:

| | Saved to | Then |
|---|---|---|
| macOS | `~/Pictures/LocalShot` | Copied to the clipboard (⌘V pastes the file into Finder, Slack or Mail) and opened in the **video editor** |
| Windows | `Videos\LocalShot` | Shown in File Explorer |
| Linux | `~/Videos/LocalShot` | Shown in the file manager |

**Recording Options** (menu bar on macOS, tray on Windows/Linux): Record Computer Sound, Record Microphone, Highlight Clicks, Show Keystrokes, Show All Typing, 3-2-1 Countdown, and 30 or 60 fps. On macOS there's also Open Editor After Recording, Show in Finder When Done, and the recording hotkey.

---

## Video editor (macOS)

The editor opens when you stop a recording. You can also open it with **Edit Video…** in the menu, or by dropping any `.mp4`/`.mov` on the Dock icon. The Windows/Linux version is next on the roadmap.

| Action | How |
|---|---|
| Trim | Drag the **yellow ends** of the thumbnail strip. Click or drag in the strip to jump around |
| Play / pause | **Space** or the play button. **← / →** step one frame (Shift: 1 second) |
| Annotate | Arrow **A**, Line **L**, Box **R**, Pen **P**, Marker **M**, Text **T**: draw on the video. Each shows for 3 seconds from the playhead |
| Spotlight **S** | Draw a box; everything outside it is dimmed |
| Blur **B** | Draw a box over anything private; it's blurred in the exported video (shown as a grey box while editing) |
| When it shows | Each annotation has a bar under the strip. Drag the bar to move it in time; drag its ends to make it show longer or shorter |
| Fade in/out | Checkbox for the selected annotation and new ones (on by default) |
| Edit | Click to select, drag to move, **double-click text** to change it, drag **corner handles** to resize, **round end handles** to re-aim arrows. Scroll to change thickness or text size. Colours recolour it. **Delete** removes it, **⌘Z** undoes |
| Export | **Export MP4** (⌘E) saves *name (edited).mp4* next to the original and copies it to the clipboard. The original is never changed |

---

## Settings and folders

| | macOS | Windows & Linux |
|---|---|---|
| Screenshots | `~/Pictures/LocalShot` (or wherever you last saved) | `Pictures/LocalShot` |
| Recordings | `~/Pictures/LocalShot` | `Videos/LocalShot` |
| Open the folders | Menu bar → Open Screenshots Folder | Tray → Open Screenshots / Recordings Folder |
| Other options | Show Icon in Dock, Save Without Asking, Launch at Login, hotkey choices | Recording Options in the tray |

## Platform notes

**macOS**
- **Screen Recording permission keeps asking after an update:** if you build the app yourself without a developer certificate, macOS forgets the permission each rebuild. Run `tccutil reset ScreenCapture com.bayuari.localshot`, then allow it again. See [Building from source](#building-from-source) for a permanent fix.
- **Microphone in recordings** needs macOS 15 Sequoia or later.

**Windows**
- **Print Screen opens the Snipping Tool (Windows 11):** use **Ctrl+Shift+2**, or turn off *Settings → Accessibility → Keyboard → Use the Print screen key to open screen capture*.
- **Recording:** uses the bundled ffmpeg (Desktop Duplication capture, H.264 video), with automatic fallbacks, for example over Remote Desktop. The border and control bar are hidden from the video.

**Linux**
- **Screenshots** work on X11 and Wayland. On Wayland the desktop may ask for permission.
- **Recording currently needs an X11 session.** On Wayland, pick the "Xorg"/"X11" session on the login screen. Click and keystroke effects also need X11.
- **Global hotkeys on Wayland** may have to be set in your desktop's keyboard settings instead (point them at `localshot`).
- **Full-screen recordings** have no on-screen control bar (it would be in the video); use the tray or **Ctrl+Shift+Alt+2**. Without a compositor (some bare window managers) the border and effects are skipped.

---

## Repository

```
macos/      Native Swift app (AppKit, ScreenCaptureKit, AVFoundation) → LocalShot.dmg
desktop/    Tauri 2 app for Windows and Linux (Rust + HTML/JS) → setup.exe, AppImage, .deb
python/     The first prototype (Python/Tkinter), kept for reference
.github/workflows/
  macos.yml     builds the .dmg when macos/ changes
  desktop.yml   builds Windows and Linux when desktop/ changes
```

- **macOS** (`macos/`): `Sources/LocalShot.swift` covers screenshots, annotations and the menu bar. `Recorder.swift` does screen recording, `Editor.swift` the video editor, and `build.sh` builds a universal `.app` and the `.dmg`.
- **Windows & Linux** (`desktop/`):
  - `src-tauri/src/lib.rs`: tray, hotkeys, capture and clipboard.
  - `src-tauri/src/recorder.rs`: recording with ffmpeg, plus click and keystroke capture.
  - `src/overlay.*`: the screenshot and area-selection editor.
  - `src/fx.*`, `border.html`, `recbar.html`: the recording overlays.

Pushing to `main` builds whichever app changed. Pushing a tag such as `v1.0.0` builds all three and attaches `LocalShot.dmg`, the Windows installer, the AppImage and the `.deb` to one GitHub Release.

## Building from source

**macOS** (needs Xcode or the Command Line Tools):
```bash
cd macos && ./build.sh          # → macos/build/LocalShot.dmg
```
`build.sh` signs with your **Apple Development** certificate when one is installed, so Screen Recording permission survives rebuilds. To get one for free: Xcode → Settings → Accounts → add your Apple ID → Manage Certificates → **+** → Apple Development.

**Windows / Linux** (needs Rust, Node 18+; on Linux also the WebKitGTK and AppIndicator libraries listed in `.github/workflows/desktop.yml`):
```bash
cd desktop
npm install
npx tauri dev                   # run it
npx tauri build                 # installer / packages for this OS
```
On Windows, put an `ffmpeg.exe` at `desktop/src-tauri/binaries/ffmpeg-x86_64-pc-windows-msvc.exe` before building (CI downloads one automatically). On Linux, install ffmpeg from your package manager.

---

Made by [BayuAri](https://github.com/BayuAri).
