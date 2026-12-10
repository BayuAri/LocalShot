# Long Screenshots

Capture more than fits on the screen: a full form with its validation errors, a long settings page, a table of test results, a chat thread. LocalShot scrolls the area for you and stitches the frames into one tall image.

## Take a long screenshot

| | macOS | Windows & Linux |
|---|---|---|
| Start | **⌥⇧⌘L**, or menu bar → **Long Screenshot** | **Ctrl+Shift+Alt+L**, or tray → **Long Screenshot** |
| From a normal screenshot | Select the area, then press the **long-page** button at the left end of the toolbar | Same |

1. **Choose the area.** Drag over the part that scrolls: the page content, not the browser's address bar or tabs. Press **Capture** or **Return / Enter**. A single click (no drag) uses the whole screen.
   LocalShot **remembers the last area** on that screen and offers it again next time.
2. **LocalShot scrolls.** It puts the mouse in the middle of the area and scrolls step by step until the end of the page. A blue border marks the area, and the bar under it shows how tall the image is so far.
3. **It finishes** by itself at the end of the page. Press **Done** (or **Esc**) to stop earlier, or **Cancel** to throw it away.

The result opens in the [[Image Editor]], where you can annotate, crop, copy or save it.

## Take over the scrolling

Move the mouse, scroll or press a key, and scrolling becomes yours. The bar changes to *"Your turn: scroll, then Done"*. Scroll at your own pace and LocalShot keeps adding what's new. Scrolling back up and down again is fine; only new content is added. Press **Done** when you're at the bottom.

This is useful for pages that load content as you scroll, or when you only want part of a page.

## Good to know

- **Sticky headers and footers** (top bars, cookie banners, bottom navigation) are detected and appear once, at the top and bottom of the image.
- **Maximum height** is about 30,000 pixels; the capture stops there.
- **Animated content** (videos, spinners, carousels) inside the area can confuse the stitching and make it stop early. Take over and scroll yourself, or choose an area without the animation.
- **macOS:** scrolling for you needs the **Accessibility** permission. Without it, LocalShot asks once and then lets you scroll yourself.
- **Linux:** needs an X11 session (see [[Troubleshooting]]).
- **Windows:** the control bar can sit inside the area when there's no room outside it; it's left out of the capture.

Next: [[Image Editor]]
