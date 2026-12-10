# Release Notes

Downloads for every version are on the [Releases page](https://github.com/BayuAri/LocalShot/releases).

## v1.1.2 (10 Dec 2026)
- **New:** choose where files are saved. macOS: menu bar → **Save Folder: …** (one folder for everything). Windows & Linux: tray → **Save Folders**, separate folders for screenshots and recordings, plus **Use Default Folders**.
- **Changed:** new tagline, *"Lightshot-style screenshots that never leave your Machine"*.
- **Build:** the Windows build now extracts ffmpeg with 7-Zip, because GitHub's build machines dropped `unzip`.

## v1.1.1 (9 Dec 2026)
- **New:** **Crop** in the image editor (**C**), for normal images and long screenshots. Annotations move with the image; undoable.
- **Fixed:** taking a screenshot could start a long screenshot by accident. The long-screenshot button sat where **Copy** used to be on the toolbar; it's now at the left end.
- **Fixed:** larger, easier-to-read hint text in the image and video editors.
- **Changed (macOS):** in the image editor, Return applies a crop; use ⌘C to copy.

## v1.1.0 (8 Dec 2026)
- **New:** the last recording / long-screenshot area is remembered per screen and offered again, like the macOS screen recorder.
- **New:** **Discard** in the video editor for a recording you just made (moves it to the Trash / Recycle Bin).
- **New (macOS):** floating control bar while recording, with time, pause/resume and stop; never in the video.
- **Fixed (macOS):** shortcuts without ⌘ (⌥ combinations, shortcuts other apps or macOS take for themselves) now show in the keystroke pill.
- **Fixed (macOS):** the red border appears before the 3-2-1 countdown.

## v1.0.2 (8 Dec 2026)
- **Fixed:** the keystroke pill is back at the bottom centre of the recorded area, always inside it.
- **Fixed (macOS):** LocalShot warns before recording when the Accessibility permission is missing, instead of silently recording without keystrokes.

## v1.0.1 (7 Dec 2026)
- **New:** edit existing images. **Edit Image…**, drag and drop, **Open…**, Open With (macOS) and `localshot image.png` (Windows/Linux). Normal images fit the window, tall ones scroll. Saves as *name (edited).png* next to the original.
- **Build:** release tags written as `v.1.2.3` are accepted.

## v1.0.0 (6 Dec 2026)
First release:
- Annotated screenshots with smart guides and pixel measurements
- Long (scrolling) screenshots with automatic scrolling and sticky-header detection
- Screen recording to MP4 with pause, computer sound and microphone, click rings and keystrokes
- Video editor: trim, timed annotations with fades, spotlight, blur, MP4 export
- macOS (Swift), Windows and Linux (Tauri) from one repository
