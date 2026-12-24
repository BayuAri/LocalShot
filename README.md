# LocalShot

### The bug-evidence toolkit for QA engineers, built by a QA engineer

[![Total downloads](https://img.shields.io/github/downloads/BayuAri/LocalShot/total?label=downloads&color=0a84ff)](https://github.com/BayuAri/LocalShot/releases) [![Latest release downloads](https://img.shields.io/github/downloads/BayuAri/LocalShot/latest/total?label=latest%20release&color=0a84ff)](https://github.com/BayuAri/LocalShot/releases/latest) [![Latest version](https://img.shields.io/github/v/release/BayuAri/LocalShot?label=version)](https://github.com/BayuAri/LocalShot/releases/latest)

Hi, I'm **Bayu** ([@BayuAri](https://github.com/BayuAri)), a QA engineer.

A big part of QA work is *proving* what went wrong: a screenshot with the defect pointed out, a video of the steps to reproduce, a measurement showing the layout is off. Usually that means several tools, and many of them upload your captures to someone else's cloud. That's a problem when you're testing staging environments, client products under NDA, or screens full of real customer data.

So I built **LocalShot**: one tool for all the evidence a tester needs, which keeps everything on your own machine. It has no uploads, no account and no network calls, and the same workflow works on macOS, Windows and Linux.

| | macOS | Windows | Linux |
|---|:-:|:-:|:-:|
| Annotated screenshots with pixel measurements | ✅ | ✅ | ✅ |
| Long (scrolling) screenshots of whole pages | ✅ | ✅ | ✅ X11 |
| Annotate and crop existing images (PNG, JPG, WebP…), normal or long | ✅ | ✅ | ✅ |
| Screen recording to MP4 (pause, sound, clicks, keystrokes) | ✅ | ✅ | ✅ X11 |
| Video editor (trim, timed annotations, blur, spotlight) | ✅ | ✅ | ✅ |
| Rename or move a recording from the editor (QuickTime-style title) | ✅ | — | — |

---

## How I use it in QA work

| QA task | How LocalShot handles it |
|---|---|
| **Filing a bug with a screenshot** | Hotkey → select the area → arrow at the defect, box around it, a label like *Expected: 3 items · Actual: 2* → **copy** → paste straight into Jira, Linear, Azure DevOps or a GitHub issue |
| **A whole page as evidence** | A **long screenshot** scrolls the page for you and stitches it into one tall image: a full form with its validation errors, a long settings page, a table of test results, a chat thread. Sticky headers appear once, not on every screen |
| **Screenshots from somewhere else** | Open a screenshot from a phone, a device farm, a tester's chat message or an older bug, mark it up with the same tools, and save it next to the original as *name (edited).png* |
| **Visual / layout bugs** | Smart guides show **pixel sizes and distances** while you draw, so the report can say "the button is 12 px off-centre" or "padding is 16 px instead of 24 px", with the measurement visible in the screenshot |
| **Steps-to-reproduce videos** | Record just the app's area. **Clicks show as rings and shortcuts as on-screen keys**, so developers see exactly what was clicked and pressed, with no narration needed |
| **Long or flaky reproductions** | **Pause** while you reset test data, wait for a deploy or retry a step. The paused time is cut out, so the video only shows the steps that matter |
| **Protecting sensitive data** | Typing is **hidden by default** in recordings, so passwords entered during login flows don't end up in the video. In the editor, **blur** emails, tokens or customer details before sharing |
| **Making the defect obvious** | **Trim** the video to the failing moment, add **timed arrows and labels**, and use **spotlight** to dim everything except the broken element |
| **Cross-platform testing** | The same tool and shortcuts on macOS, Windows and Linux test machines |
| **Restricted or offline labs** | Works fully offline, with no account or sign-in. Fine on locked-down client laptops and air-gapped test environments |

### A bug report in under a minute

1. Reproduce the issue, then press **Ctrl+Shift+2** (**⇧⌘2** on macOS).
2. Drag over the broken part of the page.
3. Press **A** and draw an arrow at the problem, **R** to box it, then **T** to type *"Total should be $120.00"*.
4. Press **Enter** to copy, and paste it into the ticket.

For behaviour bugs, press **Ctrl+Shift+Alt+2** (**⌥⇧⌘2** on macOS) instead and record the steps. When you stop, the editor opens: trim it, add an arrow or blur, export, and attach the `.mp4`.

### Where it's going

LocalShot started as my own daily tool. The goal is a **one-stop toolkit for QA evidence**: everything between "I found a bug" and "the developer understands it". If you're a QA engineer and there's a part of that job you wish one tool handled, [open an issue](../../issues) and tell me.

---

## Contents

📖 **Full user guide: [LocalShot Wiki](../../wiki)** (installation, every feature, shortcuts, QA workflows, troubleshooting).

- [How I use it in QA work](#how-i-use-it-in-qa-work)
- [Download and install](#download-and-install)
- [Screenshots](#screenshots)
- [Long screenshots](#long-screenshots)
- [Edit an existing image](#edit-an-existing-image)
- [Smart guides](#smart-guides)
- [Screen recording](#screen-recording)
- [Video editor](#video-editor)
- [Settings and folders](#settings-and-folders)
- [Platform notes](#platform-notes)
- [Repository](#repository)
- [Building from source](#building-from-source)

---

## Download and install

Get the latest version from **[Releases](../../releases)**, or from the **[Actions](../../actions)** tab (open the newest successful run and download the artifact). Each release lists its files with a live download counter.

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

- **Debian/Ubuntu:** `sudo apt install ./LocalShot_x.y.z_amd64.deb` (this also installs ffmpeg and the GStreamer video plugins the editor uses).
- **Any distro:** make the AppImage executable (`chmod +x LocalShot_*.AppImage`) and run it. For screen recording and video export, install **ffmpeg** with your package manager.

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

## Long screenshots

Captures more than fits on the screen: LocalShot scrolls the area for you and stitches it into one tall image.

| Action | macOS | Windows & Linux |
|---|---|---|
| Start | **⌥⇧⌘L**, or menu bar → Long Screenshot. Or take a normal screenshot and press the **long-page** button at the left end of its toolbar | **Ctrl+Shift+Alt+L**, or tray → Long Screenshot. Or the **long-page** button at the left end of the screenshot toolbar |
| Choose the area | Drag over the part that scrolls (the page, not the browser's address bar), then **Capture** or **Return**. A click without dragging takes the whole screen. The last area is remembered and offered again | Same (**Enter**) |
| Scrolling | LocalShot puts the mouse in the middle of the area and scrolls until the end of the page. The size so far is shown on the bar under the area | Same |
| Take over | Move the mouse, scroll or press a key and scrolling is yours: scroll at your own pace (up and back down is fine) and LocalShot keeps adding what's new | Same |
| Finish | **Done** or **Esc**. It also stops by itself at the end of the page | Same (or press the hotkey again) |
| Cancel | **Cancel** on the bar | Same |
| Then | The result opens in the image editor: scroll through it, annotate it (arrow, line, box, pen, marker, text, **spotlight**, **blur**), then **Copy** (⌘C) or **Save** (⌘S) | Same, with **Ctrl+C** / **Ctrl+S** (**Ctrl+Shift+S** saves straight to the screenshots folder) |
| Editing in the image editor | Tools: Move **V**, Arrow **A**, Line **L**, Box **R**, Pen **P**, Marker **M**, Text **T**, Spotlight **S**, Blur **B**, Crop **C**. Scroll moves through the image; **⌥ + scroll** changes thickness or text size. Drag to move, drag corner handles to resize, double-click text to edit, **Delete** removes, **⌘Z** undoes | Same, with **Alt + scroll**, **[ / ]** to resize the selection, and **Ctrl+Z** |

- **Sticky headers and footers** (top bars, cookie banners, bottom navigation) are detected and appear once, at the top and bottom.
- The longest image is about 30,000 pixels; the capture stops there.
- **macOS:** scrolling for you needs **Accessibility** permission (System Settings → Privacy & Security → Accessibility → LocalShot). Without it LocalShot asks once and lets you scroll yourself.
- **Linux:** needs an X11 session, like recording. Animated content (videos, spinners) in the area can make the stitching stop early; take over and scroll yourself if that happens.

## Edit an existing image

Annotate any image, not just ones LocalShot took: screenshots from a phone, a device farm or a teammate, a long page captured elsewhere, a photo of a device.

| Action | macOS | Windows & Linux |
|---|---|---|
| Open | Menu bar → **Edit Image…** (pick one or more), drop images on the **Dock icon**, or Finder → Open With → LocalShot | Tray → **Edit Image…** (pick one or more), or run `localshot image.png` (also works while LocalShot is running) |
| Open another | **Open…** in the editor (⌘O), or drop images on the editor window | **Open…** (Ctrl+O), or drop images on the editor window |
| Formats | Anything macOS can read: PNG, JPG, HEIC, GIF, TIFF, WebP… | PNG, JPG, WebP, GIF, BMP, TIFF, ICO |
| Size | Normal images fit the window. Tall images (like long screenshots) fit the width and scroll | Same |
| Annotate | Arrow, line, box, pen, marker, text, **spotlight** and **blur**, the same as for long screenshots (see the table above) | Same |
| Crop | **Crop** tool (**C**): drag over the part to keep (the rest dims), then **Return** or the **Crop** button. Annotations move with the image; **⌘Z** undoes the crop | Same, with **Enter** and **Ctrl+Z** |
| Save | **Save** (⌘S) suggests *name (edited).png* in the original's folder, so the original is never overwritten. PNG or JPG | **Save** (Ctrl+S) suggests *name (edited).png* next to the original; **Ctrl+Shift+S** saves it there without asking |
| Copy | **Copy** (⌘C) | **Copy** (Ctrl+C) |

Photos taken sideways are shown upright (their rotation tag is applied).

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
| Choose what to record | Drag an area, then adjust it with the handles or drag inside it to move it. Press **Record** or **Return**. **Click without dragging** = full screen. **The last area is remembered**: next time it's already selected on the same screen, so **Return** records it again | Same (**Enter** to start) |
| Sound | Speaker and microphone buttons on the bar | Same |
| Pause / resume | **⏸ / ▶** on the floating control bar under the area, **⏸** next to the menu-bar timer, or **⌥⇧⌘P** (only active while recording) | **⏸ / ▶** on the floating control bar, tray → Pause, or **Ctrl+Shift+Alt+P** |
| Stop | **■** on the control bar, the red **■ 0:12** timer in the menu bar, the start hotkey again, or the Dock icon | **■** on the control bar, tray → Stop Recording, or **Ctrl+Shift+Alt+2** again |

While recording:

- **Border and control bar:** a red border marks the area on screen, already during the countdown. A small bar under the area shows the time with pause/resume and stop (drag it aside if it's in the way). Neither is ever in the video. While paused it turns **orange and dashed**, nothing is recorded, and the video continues without a gap.
- **Countdown:** a 3-2-1 countdown runs first. It can be turned off.
- **Clicks:** each one shows a ring in the video, yellow for left and blue for right.
- **Keystrokes:** shortcuts you press appear as a pill at the bottom centre of the recorded area, for example **⌘ Z**, **⌃ C**, **⌥ ⌫** or **Ctrl + Z**, including shortcuts that another app or the system takes for itself. Ordinary typing stays hidden (so passwords never end up in a video) unless you turn on **Show All Typing**. LocalShot's own hotkeys are never shown. On macOS this needs the **Accessibility** permission; if keys don't show after an update, remove LocalShot from the Accessibility list with − and add it again (LocalShot also tells you when you start recording).
- **Sound:** computer sound and microphone are mixed into one audio track, so every player plays both.

**When you stop**, the video is saved as an H.264/AAC **.mp4**:

| | Saved to | Then |
|---|---|---|
| macOS | `~/Pictures/LocalShot` | Copied to the clipboard (⌘V pastes the file into Finder, Slack or Mail) and opened in the **video editor**. Give it a proper name by clicking the title (or ⌘R). A take you don't want: **Discard** in the editor moves it to the Trash |
| Windows | `Videos\LocalShot` | Opened in the **video editor** (or shown in File Explorer). **Discard** in the editor moves an unwanted take to the Recycle Bin |
| Linux | `~/Videos/LocalShot` | Opened in the **video editor** (or shown in the file manager). **Discard** moves it to the Trash |

**Recording Options** (menu bar on macOS, tray on Windows/Linux): Record Computer Sound, Record Microphone, Highlight Clicks, Show Keystrokes, Show All Typing, 3-2-1 Countdown, and 30 or 60 fps. Also Open Editor After Recording, and on macOS Show in Finder When Done and the recording hotkey.

---

## Video editor

The editor opens when you stop a recording; switch this off with **Open Editor After Recording** in Recording Options. You can also open any `.mp4`/`.mov` with **Edit Video…** in the menu bar or tray, or on macOS by dropping it on the Dock icon.

| Action | macOS | Windows & Linux |
|---|---|---|
| Trim | Drag the **yellow ends** of the thumbnail strip. Click or drag in the strip to jump around | Same |
| Play / pause | **Space** or the play button. **← / →** step one frame (Shift: 1 second) | Same |
| Annotate | Arrow **A**, Line **L**, Box **R**, Pen **P**, Marker **M**, Text **T**: draw on the video. Each shows for 3 seconds from the playhead | Same |
| Spotlight **S** | Draw a box; everything outside it is dimmed | Same |
| Blur **B** | Draw a box over anything private; it's blurred in the exported video | Same |
| When it shows | Each annotation has a bar under the strip. Drag the bar to move it in time; drag its ends to make it show longer or shorter | Same |
| Fade in/out | Checkbox for the selected annotation and new ones (on by default) | Same |
| Edit | Click to select, drag to move, **double-click text** to change it, drag **corner handles** to resize, **round end handles** to re-aim arrows. Scroll to change thickness or text size (**⌥ + scroll** scales). Colours recolour it. **Delete** removes it | Same, with **Alt + scroll** to scale |
| Undo | **⌘Z** | **Ctrl+Z** |
| Rename | Click the **file name in the title bar** (like QuickTime Player), **Rename…** or **⌘R**. Edit **Name** and pick a folder in **Where** (or **Other…**), then press Return or click outside; Esc cancels. The file is renamed (and moved) on disk; the playhead and annotations stay | Not yet |
| Export | **Export MP4** (⌘E): saves *name (edited).mp4* next to the original and copies it to the clipboard | **Export MP4** (Ctrl+E): saves *name (edited).mp4* next to the original and shows it in the file manager |

The original video is never changed.

## Settings and folders

| | macOS | Windows & Linux |
|---|---|---|
| Screenshots | `~/Pictures/LocalShot` by default | `Pictures/LocalShot` by default |
| Recordings | Same folder as screenshots | `Videos/LocalShot` by default |
| Change the save folder | Menu bar → **Save Folder: …** (or LocalShot menu → Change Save Folder…). One folder for screenshots, long screenshots and recordings | Tray → **Save Folders** → Screenshots… / Recordings…, each its own folder. **Use Default Folders** goes back to the defaults |
| Open the folders | Menu bar → Open Screenshots Folder | Tray → Open Screenshots / Recordings Folder |
| Other options | Show Icon in Dock, Save Without Asking, Launch at Login, hotkey choices | Recording Options in the tray (including Open Editor After Recording) |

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
- **Long screenshots** need an X11 session too.
- **Full-screen recordings** have no on-screen control bar (it would be in the video); use the tray or **Ctrl+Shift+Alt+2**. Without a compositor (some bare window managers) the border and effects are skipped.

---

## Repository

```
macos/      Native Swift app (AppKit, ScreenCaptureKit, AVFoundation) → LocalShot.dmg
desktop/    Tauri 2 app for Windows and Linux (Rust + HTML/JS) → setup.exe, AppImage, .deb
python/     The first prototype (Python/Tkinter), kept for reference
docs/wiki/  The wiki pages (published to the Wiki tab automatically)
.github/workflows/
  macos.yml     builds the .dmg when macos/ changes
  desktop.yml   builds Windows and Linux when desktop/ changes
  wiki.yml      copies docs/wiki/ to the GitHub wiki when it changes
  release-downloads.yml  adds a Downloads table with live counters to each release
```

- **macOS** (`macos/`): `Sources/LocalShot.swift` covers screenshots, annotations and the menu bar. `Recorder.swift` does screen recording, `Editor.swift` the video editor, `LongShot.swift` long screenshots and the image editor, and `build.sh` builds a universal `.app` and the `.dmg`.
- **Windows & Linux** (`desktop/`):
  - `src-tauri/src/lib.rs`: tray, hotkeys, capture and clipboard.
  - `src-tauri/src/recorder.rs`: recording with ffmpeg, plus click and keystroke capture.
  - `src/overlay.*`: the screenshot and area-selection editor.
  - `src/fx.*`, `border.html`, `recbar.html`: the recording overlays.
  - `src-tauri/src/editor.rs` and `src/editor.*`: the video editor and its ffmpeg export.
  - `src-tauri/src/longshot.rs` and `stitch.rs`: long screenshots (auto-scroll, stitching) and opening image files; `src/long.*`: the image editor; `longbar.html`: the long screenshot control bar.
  - `src/shapes.js`: annotation drawing shared by the screenshot overlay and the editors.

Pushing to `main` builds whichever app changed. Pushing a tag such as `v1.0.0` builds all three and attaches `LocalShot.dmg`, the Windows installer, the AppImage and the `.deb` to one GitHub Release, then adds a Downloads table with a live counter for each file to its notes.

## Building from source

**macOS** (needs Xcode or the Command Line Tools):
```bash
cd macos && ./build.sh          # → macos/build/LocalShot.dmg
```
`build.sh` signs with your **Apple Development** certificate when one is installed, so Screen Recording permission survives rebuilds. Revoked or expired certificates are skipped automatically; set `SIGN_IDENTITY` to pick one yourself (`SIGN_IDENTITY=- ./build.sh` forces ad-hoc signing). To get one for free: Xcode → Settings → Accounts → add your Apple ID → Manage Certificates → **+** → Apple Development.

**Windows / Linux** (needs Rust, Node 18+; on Linux also the WebKitGTK and AppIndicator libraries listed in `.github/workflows/desktop.yml`):
```bash
cd desktop
npm install
npx tauri dev                   # run it
npx tauri build                 # installer / packages for this OS
```
On Windows, put an `ffmpeg.exe` at `desktop/src-tauri/binaries/ffmpeg-x86_64-pc-windows-msvc.exe` before building (CI downloads one automatically). On Linux, install ffmpeg from your package manager.

---

## About

LocalShot is built and maintained by **Bayu** ([@BayuAri](https://github.com/BayuAri)), a QA engineer building the tools he wants to use at work. Feedback from other testers is the most useful kind, so issues and ideas are welcome.
