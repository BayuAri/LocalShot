# LocalShot for macOS

A Lightshot-style screenshot tool for macOS that runs entirely on your Mac. It has no uploads, no account and makes no network calls.

## Install

1. Open `LocalShot.dmg` and drag **LocalShot** into **Applications**.
2. The app isn't notarized by Apple, so the first launch is blocked. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to LocalShot.
   Or run this in Terminal: `xattr -dr com.apple.quarantine /Applications/LocalShot.app`
3. When asked, allow **Screen Recording**: System Settings → Privacy & Security → Screen & System Audio Recording. Then quit and reopen LocalShot.

Requires macOS 14 Sonoma or later. It runs natively on both Apple Silicon and Intel Macs.

## Use

LocalShot shows an icon in the Dock and in the menu bar (the viewfinder icon). Clicking the Dock icon takes a screenshot. To keep it in the menu bar only, turn off **Show Icon in Dock** in the menu bar menu.

| Action | How |
|---|---|
| Take a screenshot | **⇧⌘2**, or menu bar → Take Screenshot (the hotkey can be changed in the menu) |
| Select an area | Drag. Then drag any of the 8 white handles on its corners and edges to resize it, or drag inside it (Move tool) to move it |
| Tools | Move **V**, Pen **P**, Line **L**, Arrow **A**, Box **R**, Marker **M**, Text **T** |
| Straight lines / squares | Hold **Shift** while drawing |
| Draw a box from its centre | Hold **Option** while drawing |
| Move an annotation | Drag it (works with any tool except Pen/Marker, or use Move **V**). Arrow keys nudge it 1 px (Shift+arrow: 10 px) |
| Re-aim an arrow or line | Click it, then drag the round handle on either end |
| Resize an annotation | Select it and drag a square corner handle (Shift keeps proportions). Or press **]** / **=** to enlarge and **[** / **-** to shrink (Shift: bigger steps) |
| Resize with the scroll wheel | Point at an annotation (with any tool) and scroll: thickness / text size, and an arrow's head grows with it. **⌥ + scroll** scales the whole shape |
| Edit text | Double-click it |
| Recolour / delete an annotation | Select it, then click a colour, or press **Delete** |
| Line width / text size | Scroll |
| Undo | **⌘Z** |
| Copy to clipboard | **⌘C** or **Return** |
| Save (PNG or JPG) | **⌘S** |
| Cancel | **Esc** or right-click |

### Screen recording (.mp4)

| Action | How |
|---|---|
| Start | **⌥⇧⌘2**, or menu bar → Record Screen (the hotkey can be changed under Recording Options) |
| Choose what to record | Drag an area, adjust it with the handles or drag inside it to move it, then press **Record** or **Return**. Click without dragging to record the full screen |
| Sound | Use the speaker and microphone buttons on the bar. Computer sound and microphone are mixed into one track (the microphone needs macOS 15+) |
| Pause / resume | Click the **⏸** button next to the timer, or press **⌥⇧⌘P**. While paused, the timer and border turn orange and nothing is recorded, and the video continues without a gap |
| Stop | Click the red **■ 0:12** timer in the menu bar, press the hotkey again, or click the Dock icon |
| Clicks | Each click shows a ring in the video: yellow for left-click, blue for right-click. Toggle with **Highlight Clicks** |
| Keystrokes | Shortcuts you press appear as a pill at the top of the recording (for example **⌘ Z**, **⇧⌘ S**, **⎋ Esc**). Needs **Accessibility** permission. Ordinary typing is hidden unless you turn on **Show All Typing** |

The recording is saved as an H.264/AAC **.mp4** in `~/Pictures/LocalShot` (or your chosen folder). The file is copied to the clipboard, so ⌘V pastes the video into Finder, Slack or Mail, and it's shown in Finder. A 3-2-1 countdown, a frame rate of 30 or 60 fps, and showing the file in Finder can be changed under **Recording Options**. A solid red border marks the recorded area on screen, including in full-screen recordings, and never appears in the video. Recordings larger than 4K are scaled down to fit 3840×2160.

### Video editor

The editor opens automatically when you stop a recording (switch this off with **Open Editor After Recording**). You can also open it with **Edit Video…** in the menu, or by dropping any .mp4/.mov file on the Dock icon.

| Action | How |
|---|---|
| Trim | Drag the yellow ends of the thumbnail strip. Click or drag inside the strip to scrub |
| Play / pause | **Space**, or the play button. **←/→** step one frame (Shift: 1 second) |
| Annotate | Pick Arrow **A**, Line **L**, Box **R**, Pen **P**, Marker **M** or Text **T**, then draw on the video. Each annotation shows for 3 s from the playhead |
| Spotlight **S** | Draw a box. Everything outside it is dimmed |
| Blur **B** | Draw a box over anything private. It shows as a grey box in the editor and is blurred in the exported video |
| Timing | Every annotation has a bar under the strip. Drag the bar to move it in time, or drag its ends to make it show longer or shorter |
| Fade in/out | The checkbox applies to the selected annotation and new ones (on by default) |
| Edit | Click an annotation to select it, then drag it to move it. **Double-click text** to change the words (Esc cancels). Drag the **corner handles** to resize boxes, spotlights, blurs, pen strokes and text (Shift keeps proportions). Drag the **round end handles** to re-aim arrows and lines (Shift: 45°). Scroll to change thickness or text size (⌥ + scroll scales the whole shape). Colour swatches recolour the selection. **Delete** removes it, **⌘Z** undoes |
| Export | **Export MP4** (⌘E) saves *name (edited).mp4* next to the original and copies it to the clipboard. The original is never changed |

### Smart guides and rulers

Drawing and moving work like Miro or Figma:

- **Snapping:** shapes snap to the **centre and edges** of the screenshot area and of other annotations, and a pink guide line shows the alignment. Boxes also snap by their own centre, so centring a box is automatic.
- **Rulers:** pixel rulers appear along the top and left edges while you draw. The span of the current shape is highlighted on them.
- **Measurements:** a live readout shows a box's size (W × H), a line's or arrow's length and angle, or a moved shape's X/Y position. Dashed lines show the distance in pixels to each edge.
- **Turning it off:** hold **⌘** while dragging to draw without snapping. You can switch the feature off entirely with **Smart Guides & Rulers** in the menu.

The menu bar menu also has **Save Without Asking** (saves straight to `~/Pictures/LocalShot`), **Open Screenshots Folder** and **Launch at Login**.

## Build it yourself

    ./build.sh      # needs Xcode or the Command Line Tools; produces build/LocalShot.dmg

`build.sh` signs the app with your **Apple Development** certificate if one is installed, so macOS keeps the Screen Recording permission between rebuilds. To get one for free, open Xcode → Settings → Accounts, add your Apple ID, then Manage Certificates → **+** → Apple Development. To check which certificates you have, run `security find-identity -v -p codesigning`.

Without a certificate the app is ad-hoc signed. Each rebuild then needs the permission granted again: run `tccutil reset ScreenCapture com.bayuari.localshot`, open LocalShot and allow it again.

Pushing changes under `macos/` to `main` builds the DMG on GitHub Actions. Pushing a `v*` tag, for example `v1.0.1`, also attaches it to a release.

## Python version

`../python/` has the earlier cross-platform Python/Tkinter prototype. The Windows and Linux app now lives in `../desktop/`.
