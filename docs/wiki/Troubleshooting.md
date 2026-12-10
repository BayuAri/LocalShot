# Troubleshooting

## macOS

### "LocalShot can't be opened" / "Apple could not verify…"
The app isn't notarized by Apple yet. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to LocalShot. Or run:
```bash
xattr -dr com.apple.quarantine /Applications/LocalShot.app
```

### It keeps asking for Screen Recording permission
Turn LocalShot on under **System Settings → Privacy & Security → Screen & System Audio Recording**, then **quit and reopen** LocalShot. macOS only applies the permission after a restart of the app.

If you build LocalShot yourself without a developer certificate, macOS forgets the permission on every rebuild. Run `tccutil reset ScreenCapture com.bayuari.localshot`, then allow it again. See [[For Developers]] for a permanent fix.

### Keystrokes don't show in recordings (macOS)
Showing keystrokes needs the **Accessibility** permission. Without it, macOS quietly hides key presses from LocalShot.

After an **update**, LocalShot can still look switched **on** in the list while the old permission no longer applies. To fix it:
1. System Settings → Privacy & Security → **Accessibility**.
2. Select LocalShot and remove it with **−**.
3. Add it again with **+** (from Applications) and switch it on.
4. Quit and reopen LocalShot.

LocalShot also warns you before recording when the permission is missing.

Also check that **Show Keystrokes** is on in Recording Options. Ordinary typing is hidden on purpose; turn on **Show All Typing** if you want to see it.

### Long screenshots don't scroll by themselves (macOS)
Scrolling for you also needs **Accessibility** (see above). Without it, LocalShot lets you scroll yourself.

### No microphone in recordings (macOS)
Microphone recording needs **macOS 15 Sequoia** or later, and the **Microphone** permission.

## Windows

### SmartScreen warns about an unknown publisher
The installer isn't code-signed yet. Click **More info → Run anyway**.

### Print Screen opens the Snipping Tool (Windows 11)
Use **Ctrl+Shift+2**, or turn off *Settings → Accessibility → Keyboard → Use the Print screen key to open screen capture*.

### I can't find the tray icon
It may be hidden under the **^** arrow next to the clock. Drag it onto the taskbar to keep it visible.

### Recording over Remote Desktop
LocalShot automatically falls back to another capture method when Desktop Duplication isn't available, so recording works over Remote Desktop too. If it still fails, [open an issue](https://github.com/BayuAri/LocalShot/issues) with the error message.

## Linux

### Linux: Wayland
Screenshots and the editors work on Wayland (the desktop may ask for permission). **Screen recording, long screenshots, and click/keystroke effects need an X11 session for now.** On the login screen, pick the "Xorg" or "on X11" session.

**Global hotkeys** may not work on Wayland. Set them in your desktop's keyboard settings instead and point them at `localshot`.

### No tray icon on GNOME
Install and enable the *AppIndicator and KStatusNotifierItem Support* extension.

### The video editor can't play the recording
The editor uses GStreamer. The `.deb` installs what it needs; with the AppImage, install `gstreamer1.0-libav` and `gstreamer1.0-plugins-good` (or your distro's equivalents).

### Recording or export says ffmpeg is missing
Install **ffmpeg** with your package manager (the `.deb` installs it for you).

### No border or click rings while recording
Some bare window managers run without a compositor, so see-through windows don't work. Recording still works; only the on-screen effects are skipped.

## Everywhere

### A long screenshot stopped early
Animated content (videos, spinners, carousels) in the area can confuse the stitching. Take over by moving the mouse and scroll yourself, or choose an area without the animation. The maximum height is about 30,000 pixels.

### Where did my file go?
See [[Settings and Folders]]. The tray / menu bar has **Open Screenshots Folder** (and **Open Recordings Folder** on Windows/Linux).

### Something else
[Open an issue](https://github.com/BayuAri/LocalShot/issues) with your OS and version, the LocalShot version (About LocalShot on Mac; the installer name on Windows/Linux), what you did, and what happened. A screenshot or recording helps.
