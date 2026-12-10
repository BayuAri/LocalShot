# QA Workflows

How LocalShot fits into everyday testing. Shortcuts are shown as **Mac / Windows & Linux**.

## Filing a bug with a screenshot

**⇧⌘2 / Ctrl+Shift+2** → select the area → **A** arrow at the defect → **R** box around it → **T** label such as *Expected: 3 items · Actual: 2* → **Return / Enter** to copy → paste into Jira, Linear, Azure DevOps or a GitHub issue.

Tip: keep labels in the *Expected / Actual* form so the screenshot makes sense on its own, even out of context.

## Layout and visual bugs

Use the [smart guides](Screenshots#smart-guides-and-measurements). Draw a box over the element and read its size; move it and read the distances to the edges. The measurement is in the screenshot, so the report can say *"the button is 12 px off-centre"* or *"padding is 16 px instead of 24 px"*, with the proof attached.

## Whole pages: forms, settings, results

A [long screenshot](Long-Screenshots) (**⌥⇧⌘L / Ctrl+Shift+Alt+L**) captures the whole scrolling page in one image: every validation error on a long form, a full settings page, a complete table of results. Then **crop** it in the [[Image Editor]] to the part that matters and add arrows.

## Steps-to-reproduce videos

Record only the app's area (**⌥⇧⌘2 / Ctrl+Shift+Alt+2**). Clicks show as rings and shortcuts as on-screen keys, so the developer sees exactly what you did, without narration. LocalShot remembers the area, so re-takes are one keypress.

When you stop, the [[Video Editor]] opens:
- **Trim** to the failing moment.
- Add a timed **arrow** or **label** where it breaks.
- Use **spotlight** to dim everything except the broken element.
- **Export** and attach the MP4.

## Long or flaky reproductions

**Pause** (⏸ on the control bar, or **⌥⇧⌘P / Ctrl+Shift+Alt+P**) while you reset test data, wait for a deploy or retry a step. The paused time isn't in the video, so there's nothing to cut afterwards.

A take didn't work out? **Discard** in the editor moves it to the Trash, so your folder only has the good ones.

## Protecting sensitive data

- **Typing is hidden by default** in recordings, so passwords typed during a login flow never appear.
- **Blur** emails, tokens, card numbers or customer names: in the video editor for recordings, in the image editor for screenshots.
- Everything stays on your machine. Nothing is uploaded, and no account is needed.

## Screenshots from somewhere else

A tester sends a phone screenshot in chat, a device farm produces images, or an old ticket has a screenshot of a bug that just came back. Open them with **Edit Image…** (or drop them on the editor), mark them up with the same tools, crop, and save. The result is saved as *name (edited).png* next to the original, which stays unchanged.

## Cross-platform and restricted environments

- The same tool and the same shortcuts (⌘ on Mac, Ctrl elsewhere) on macOS, Windows and Linux test machines.
- Works fully offline, with no sign-in: fine on locked-down client laptops and air-gapped labs.
- Point the [save folder](Settings-and-Folders) at your project's evidence folder, or a folder your team already syncs.
