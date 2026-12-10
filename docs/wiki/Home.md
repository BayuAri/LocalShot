# LocalShot

**The bug-evidence toolkit for QA engineers, built by a QA engineer.**
*Lightshot-style screenshots that never leave your Machine.*

[![Total downloads](https://img.shields.io/github/downloads/BayuAri/LocalShot/total?label=downloads&color=0a84ff)](https://github.com/BayuAri/LocalShot/releases) [![Latest release downloads](https://img.shields.io/github/downloads/BayuAri/LocalShot/latest/total?label=latest%20release&color=0a84ff)](https://github.com/BayuAri/LocalShot/releases/latest) [![Latest version](https://img.shields.io/github/v/release/BayuAri/LocalShot?label=version)](https://github.com/BayuAri/LocalShot/releases/latest)

LocalShot is one tool for all the evidence a tester needs to report a bug: annotated screenshots with pixel measurements, long screenshots of whole pages, screen recordings that show clicks and shortcuts, and a video editor for trimming, pointing at and blurring things. Everything stays on your own computer. There's no account, no upload and no network call, so it's safe for staging environments, NDA projects and screens full of real customer data.

It runs on **macOS**, **Windows** and **Linux**, with the same workflow and the same shortcuts (⌘ on Mac, Ctrl elsewhere).

| | macOS | Windows | Linux |
|---|:-:|:-:|:-:|
| Annotated screenshots with pixel measurements | ✅ | ✅ | ✅ |
| Long (scrolling) screenshots of whole pages | ✅ | ✅ | ✅ X11 |
| Annotate and crop existing images, normal or long | ✅ | ✅ | ✅ |
| Screen recording to MP4 (pause, sound, clicks, keystrokes) | ✅ | ✅ | ✅ X11 |
| Video editor (trim, timed annotations, blur, spotlight) | ✅ | ✅ | ✅ |

## Start here

1. **[[Installation]]**: download and set up LocalShot on your computer.
2. **[[Quick Start]]**: your first bug report with a screenshot and with a video, in a few minutes.
3. **[[Keyboard Shortcuts]]**: everything on one page.

## Guides

| Page | What it covers |
|---|---|
| [[Screenshots]] | Taking a screenshot, the annotation tools, smart guides and measurements, copy and save |
| [[Long Screenshots]] | Capturing a whole scrolling page as one image, taking over the scrolling |
| [[Image Editor]] | Annotating and cropping any image, including long screenshots and images from elsewhere |
| [[Screen Recording]] | Recording an area or the screen, pause, sound, clicks and keystrokes, discarding takes |
| [[Video Editor]] | Trim, timed arrows and labels, spotlight, blur, export to MP4 |
| [[Settings and Folders]] | Where files go, changing the save folder, recording options |
| [[QA Workflows]] | Recipes for common QA tasks: layout bugs, steps to reproduce, sensitive data, regressions |
| [[Troubleshooting]] | Permissions, keystrokes not showing, Wayland, tray icons, installers |
| [[Release Notes]] | What changed in each version |
| [[For Developers]] | Repository layout, building from source, how releases are made |

## Why it exists

A big part of QA work is *proving* what went wrong: a screenshot with the defect pointed out, a video of the steps to reproduce, a measurement showing the layout is off. Usually that takes several tools, and many of them upload your captures to someone else's cloud. LocalShot puts all of it in one place and keeps it on your machine.

The goal is a **one-stop toolkit for QA evidence**: everything between "I found a bug" and "the developer understands it". If there's a part of that job you wish one tool handled, [open an issue](https://github.com/BayuAri/LocalShot/issues).

---
Built and maintained by **Bayu** ([@BayuAri](https://github.com/BayuAri)), a QA engineer. · [Download the latest release](https://github.com/BayuAri/LocalShot/releases/latest) · [README](https://github.com/BayuAri/LocalShot#readme)
