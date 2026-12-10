# Image Editor

The image editor opens **long screenshots** and **any image file**: screenshots from a phone, a device farm or a teammate's message, a long page captured with another tool, a photo of a device. Normal images fit the window; tall images fit the width and scroll.

## Open an image

| | macOS | Windows & Linux |
|---|---|---|
| From the menu | Menu bar → **Edit Image…** (pick one or several) | Tray → **Edit Image…** (pick one or several) |
| Drag and drop | Drop images on the **Dock icon** or on an open editor window | Drop images on an open editor window |
| Other ways | Finder → right-click → **Open With → LocalShot** | Run `localshot image.png`; it opens in the running LocalShot |
| Another image from the editor | **Open…** (**⌘O**) | **Open…** (**Ctrl+O**) |
| Formats | Anything macOS can read: PNG, JPG, HEIC, GIF, TIFF, WebP… | PNG, JPG, WebP, GIF, BMP, TIFF, ICO |

Photos taken sideways are shown upright (their rotation tag is applied). Long screenshots open here automatically when they finish.

## Tools

| Tool | Key | What it does |
|---|---|---|
| Move | **V** | Select and move annotations |
| Arrow | **A** | |
| Line | **L** | |
| Box | **R** | |
| Pen | **P** | Freehand |
| Marker | **M** | See-through highlighter |
| Text | **T** | Click and type; double-click a label to change it |
| Spotlight | **S** | Draw a box; everything outside it is dimmed |
| Blur | **B** | Draw a box over anything private; it's pixelated in the file you copy or save |
| Crop | **C** | Keep only part of the image (see below) |

Hold **Shift** for straight lines and squares. Pick a colour from the palette; with an annotation selected, it recolours it.

## Editing

| Action | macOS | Windows & Linux |
|---|---|---|
| Move through a tall image | Scroll | Scroll, **Page Up/Down**, **Home/End** |
| Move an annotation | Drag it, or arrow keys (**Shift**: 10 px) | Same |
| Resize | Drag a corner handle; arrows and lines have round end handles | Same, or **[** / **]** |
| Thicker / thinner, text size | **⌥ + scroll** over it | **Alt + scroll** over it |
| Edit text | Double-click it | Same |
| Delete | **Delete** | **Delete** |
| Undo (including crops) | **⌘Z** | **Ctrl+Z** |

While dragging near the top or bottom edge, the image scrolls so you can draw across a long page.

## Crop

1. Pick **Crop** (**C**).
2. Drag over the part you want to keep. The rest is dimmed and the size is shown in pixels.
3. Press **Return / Enter** or the **Crop** button. **Esc** cancels.

Annotations move with the image. **⌘Z / Ctrl+Z** undoes the crop. You can crop several times, for example to trim a long screenshot down to the section that matters.

## Copy and save

| | macOS | Windows & Linux |
|---|---|---|
| Copy | **Copy** or **⌘C** | **Copy** or **Ctrl+C** |
| Save | **Save…** or **⌘S** | **Save** or **Ctrl+S**. **Ctrl+Shift+S** saves without asking |

- **Images you opened** are saved as **name (edited).png** next to the original, so **the original is never overwritten**. You can pick PNG or JPG.
- **Long screenshots** are saved to your screenshots folder (see [[Settings and Folders]]).
- The copied or saved image is full resolution, with annotations, spotlight and blur applied.
- On macOS, Return applies a crop rather than copying; use ⌘C to copy.

Next: [[Screen Recording]]
