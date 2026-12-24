# Screen Recording

Record the steps to reproduce a bug as an MP4, with clicks and shortcuts visible so developers can follow without narration.

## Start, pause, stop

| | macOS | Windows & Linux |
|---|---|---|
| Start | **⌥⇧⌘2** (changeable), or menu bar → **Record Screen** | **Ctrl+Shift+Alt+2**, or tray → **Record Screen** |
| Pause / resume | **⏸ / ▶** on the control bar, **⏸** next to the menu-bar timer, or **⌥⇧⌘P** (only active while recording) | **⏸ / ▶** on the control bar, tray → Pause, or **Ctrl+Shift+Alt+P** |
| Stop | **■** on the control bar, the red **■ 0:12** timer in the menu bar, the start hotkey again, or the Dock icon | **■** on the control bar, tray → Stop Recording, or **Ctrl+Shift+Alt+2** again |

## Choose what to record

1. **Drag** an area, then adjust it with the handles or drag inside it to move it. A single click (no drag) records the **whole screen**.
2. Use the **speaker** and **microphone** buttons on the bar to turn sound on or off.
3. Press **Record** or **Return / Enter**.

LocalShot **remembers the last area** on each screen: next time it's already selected, so **Return / Enter** records the same area again. Choosing the full screen clears it.

## While recording

- **Border:** a red border marks the recorded area, from the start of the countdown. It's never in the video.
- **Countdown:** 3-2-1 before recording starts (can be turned off).
- **Control bar:** a small bar under the area shows the time, **⏸ / ▶** and **■**. Drag it aside if it's in the way. It's never in the video.
- **Pause:** the border turns **orange and dashed** and nothing is recorded. The video continues without a gap, so you can reset test data or wait for a deploy without editing it out later.
- **Clicks:** each click shows a ring: **yellow** for left, **blue** for right.
- **Keystrokes:** shortcuts appear as a pill at the **bottom centre** of the area, for example **⌘ Z**, **⌃ C**, **⌥ ⌫** or **Ctrl + Z**, including shortcuts another app or the system takes for itself. Special keys (Enter, Esc, Tab, arrows) show too.
  - **Ordinary typing is hidden**, so passwords never end up in a video. Turn on **Show All Typing** to show everything.
  - LocalShot's own hotkeys are never shown.
  - macOS needs the **Accessibility** permission for this; LocalShot tells you before recording if it's missing. See [[Troubleshooting]].
- **Sound:** computer sound and microphone are mixed into one track, so every player plays both. (Microphone on macOS needs macOS 15 or later.)

## When you stop

The video is saved as an **H.264 / AAC .mp4**:

| | Saved to (default) | Then |
|---|---|---|
| macOS | `~/Pictures/LocalShot` | Copied to the clipboard (⌘V pastes the file into Finder, Slack or Mail) and opened in the [[Video Editor]] |
| Windows | `Videos\LocalShot` | Opened in the [[Video Editor]] |
| Linux | `~/Videos/LocalShot` | Opened in the [[Video Editor]] |

**Discard a take:** in the editor that opens after recording, **Discard** moves the recording to the Trash / Recycle Bin after you confirm.

The folders can be changed: see [[Settings and Folders]].

## Recording Options

In the menu bar (macOS) or tray (Windows/Linux):

| Option | What it does |
|---|---|
| Record Computer Sound | Sound from apps in the video |
| Record Microphone | Your voice, mixed in |
| Highlight Clicks | Rings where you click |
| Show Keystrokes | The shortcut pill |
| Show All Typing | Also show ordinary typing (off by default, to keep passwords private) |
| 3-2-1 Countdown | Countdown before recording |
| 30 / 60 fps | Frame rate |
| Open Editor After Recording | Open the video editor when you stop |
| Show in Finder When Done (macOS) | Reveal the file after saving |

## Platform notes

- **Windows:** uses the bundled ffmpeg with Desktop Duplication capture, falling back automatically (for example over Remote Desktop). The border and control bar are excluded from capture.
- **Linux:** needs an **X11** session. Full-screen recordings have no control bar (it would be in the video); use the tray or the hotkey. Without a compositor, the border and effects are skipped.

Next: [[Video Editor]]
