# Installation

Download the latest version from **[Releases](https://github.com/BayuAri/LocalShot/releases/latest)**. Each release lists its files with a live download counter.

[![Total downloads](https://img.shields.io/github/downloads/BayuAri/LocalShot/total?label=downloads&color=0a84ff)](https://github.com/BayuAri/LocalShot/releases) [![Latest release downloads](https://img.shields.io/github/downloads/BayuAri/LocalShot/latest/total?label=latest%20release&color=0a84ff)](https://github.com/BayuAri/LocalShot/releases/latest) [![Latest version](https://img.shields.io/github/v/release/BayuAri/LocalShot?label=version)](https://github.com/BayuAri/LocalShot/releases/latest)

| Platform | File |
|---|---|
| macOS 14 Sonoma or later (Apple Silicon and Intel) | `LocalShot.dmg` |
| Windows 10 (version 2004 or later) / 11 | `LocalShot_x.y.z_x64-setup.exe` |
| Linux: Ubuntu 24.04+, Debian 13, Fedora 40+, current Arch / openSUSE | `LocalShot_x.y.z_amd64.deb` or `LocalShot_x.y.z_amd64.AppImage` |

## macOS

1. Open `LocalShot.dmg` and drag **LocalShot** into **Applications**.
2. The app isn't notarized by Apple yet, so macOS blocks the first launch. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to LocalShot.
   *Or* run this in Terminal: `xattr -dr com.apple.quarantine /Applications/LocalShot.app`
3. Allow **Screen Recording** when asked: System Settings → Privacy & Security → **Screen & System Audio Recording** → LocalShot. Then quit and reopen LocalShot.
4. Optional permissions, asked for when first needed:
   - **Accessibility**: shows keystrokes in recordings and lets long screenshots scroll for you.
   - **Microphone**: records your voice (macOS 15 or later).

LocalShot lives in the **menu bar** (viewfinder icon) and the **Dock**. Clicking the Dock icon takes a screenshot. You can hide the Dock icon in the menu (**Show Icon in Dock**).

**Updating:** drag the new version into Applications and replace the old one. Afterwards, if keystrokes stop showing in recordings, see [Troubleshooting → Keystrokes don't show](Troubleshooting#keystrokes-dont-show-in-recordings-macos).

## Windows

1. Run `LocalShot_x.y.z_x64-setup.exe`. It installs for your user account, with no admin rights needed.
   If SmartScreen warns about an unknown publisher, click **More info → Run anyway**.
2. LocalShot starts in the **system tray**, next to the clock. It may be hidden under the **^** arrow; drag it out to keep it visible.

ffmpeg, which recording and video export use, is included in the installer.

**Updating:** run the new installer over the old version. Your settings are kept.

## Linux

**Debian / Ubuntu:**
```bash
sudo apt install ./LocalShot_x.y.z_amd64.deb
```
This also installs ffmpeg and the GStreamer plugins the video editor needs.

**Any distro (AppImage):**
```bash
chmod +x LocalShot_x.y.z_amd64.AppImage
./LocalShot_x.y.z_amd64.AppImage
```
For screen recording and video export, install **ffmpeg** with your package manager.

LocalShot lives in the **tray**. KDE, Ubuntu, Xfce and Cinnamon show tray icons out of the box; GNOME needs the *AppIndicator and KStatusNotifierItem Support* extension.

**X11 or Wayland:** screenshots and the image and video editors work on both. **Recording and long screenshots need an X11 session for now.** On the login screen, pick the session called "Xorg" or "on X11". See [Troubleshooting → Linux: Wayland](Troubleshooting#linux-wayland).

## Next

→ [[Quick Start]]
