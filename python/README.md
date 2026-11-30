# LocalShot

A Lightshot-style screenshot tool that runs entirely on your own computer.
It makes no network calls, has no account and uploads nothing.

## Install

You need Python 3.9+ with Tkinter. Tkinter comes with the python.org installers. On Linux, install `python3-tk`.

    pip install -r requirements.txt

Linux also needs `xclip` (X11) or `wl-clipboard` (Wayland) to copy to the clipboard.

## Run

    python localshot.py              # stays in the background and listens for the hotkey
    python localshot.py --now        # take one screenshot now, then exit
    python localshot.py --now --delay 3
    python localshot.py --quick-save # Save goes straight to ~/Pictures/LocalShot with no dialog
    python localshot.py --hotkey "<ctrl>+<shift>+s"

Default hotkey: **Print Screen** on Windows and Linux, **Cmd+Shift+2** on macOS.
On Windows, `run_windows.bat` starts it with no console window. To start it at login,
put a shortcut to the .bat file in `shell:startup`.

## Using it

| Action | How |
|---|---|
| Select an area | Drag. Drag again with no tool selected to re-select |
| Tools | Pen, Line, Arrow, Box, Marker (highlighter), Text |
| Colour | Click a swatch, or **+** for any colour |
| Line width / text size | Mouse wheel |
| Undo | Ctrl+Z / Undo |
| Copy to clipboard | Ctrl+C, Enter or Copy |
| Save PNG/JPG | Ctrl+S / Save |
| Cancel | Esc or right-click |

Screenshots are saved at full resolution, including on Retina and HiDPI screens, and annotations are drawn into the saved image.

## Platform notes

- **Windows 11:** if Print Screen opens the Snipping Tool, turn off *Settings → Accessibility → Keyboard → "Use the Print screen key to open screen capture"*.
- **macOS:** grant your terminal or Python **Screen Recording** and **Accessibility** permission (System Settings → Privacy & Security). Without these, captures are blank and the hotkey does nothing.
- **Linux Wayland:** screen capture through `mss` only works on X11 or XWayland sessions. On pure Wayland (GNOME, KDE), run it under an X11 session.
