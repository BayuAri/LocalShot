//! Long (scrolling) screenshots.
//!
//! After an area is chosen, LocalShot parks the mouse in it and scrolls with the mouse
//! wheel, capturing the area after each step and stitching the frames (`stitch.rs`).
//! It stops at the end of the page, at the height limit, or when you press Done / Esc.
//! Moving the mouse, scrolling yourself or using the keyboard hands scrolling over to
//! you: LocalShot then keeps capturing while you scroll at your own pace.
//!
//! The result opens in a window where it can be annotated, copied or saved.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicU8, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindowBuilder};

use crate::recorder::{self, Area};
use crate::stitch::{Frame, Step, Stitcher};

const RUN: u8 = 0;
const DONE: u8 = 1;
const CANCEL: u8 = 2;

static ACTIVE: AtomicBool = AtomicBool::new(false);
static STOP: AtomicU8 = AtomicU8::new(RUN);
static MANUAL: AtomicBool = AtomicBool::new(false);
/// Where we parked the mouse (physical pixels), and when we last moved it or scrolled.
static PARKED: Mutex<Option<(f64, f64)>> = Mutex::new(None);
static LAST_OWN_INPUT_MS: AtomicU64 = AtomicU64::new(0);
static EPOCH: OnceLock<Instant> = OnceLock::new();

/// Finished long screenshots waiting for (or shown in) their window.
pub struct LongImage {
    pub png: Vec<u8>,
    pub w: u32,
    pub h: u32,
    pub scale: f64,
    /// Tiles of the annotated image sent back for copying/saving, by y offset.
    pub tiles: Vec<(u32, Vec<u8>)>,
}

#[derive(Default)]
pub struct LongState {
    pub images: Mutex<HashMap<u32, LongImage>>,
    next: Mutex<u32>,
}

fn now_ms() -> u64 {
    EPOCH.get_or_init(Instant::now).elapsed().as_millis() as u64
}

fn mark_own_input() {
    LAST_OWN_INPUT_MS.store(now_ms(), Ordering::SeqCst);
}

pub fn is_active() -> bool {
    ACTIVE.load(Ordering::SeqCst)
}

pub fn finish() {
    STOP.store(DONE, Ordering::SeqCst);
}

pub fn cancel() {
    STOP.store(CANCEL, Ordering::SeqCst);
}

fn take_over(app: Option<&AppHandle>) {
    if !MANUAL.swap(true, Ordering::SeqCst) {
        if let Some(app) = app {
            let _ = app.emit_to("long-bar", "long-manual", ());
        }
    }
}

/// Called from the global input listener for every mouse/keyboard event.
pub fn on_event(app: &AppHandle, event: &rdev::EventType) {
    use rdev::EventType::*;
    if !is_active() {
        return;
    }
    let ours = now_ms().saturating_sub(LAST_OWN_INPUT_MS.load(Ordering::SeqCst)) < 250;
    match event {
        KeyPress(rdev::Key::Escape) => finish(),
        KeyPress(k) => {
            if !matches!(k, rdev::Key::ControlLeft | rdev::Key::ControlRight | rdev::Key::ShiftLeft | rdev::Key::ShiftRight | rdev::Key::Alt | rdev::Key::MetaLeft | rdev::Key::MetaRight) {
                take_over(Some(app));
            }
        }
        MouseMove { x, y } => {
            // We only ever move the mouse to the parked spot, so anything else is you.
            if MANUAL.load(Ordering::SeqCst) {
                return;
            }
            if let Some((px, py)) = *PARKED.lock().unwrap() {
                if (x - px).abs() + (y - py).abs() > 8.0 {
                    take_over(Some(app));
                }
            }
        }
        Wheel { .. } if !ours => take_over(Some(app)),
        ButtonPress(_) => take_over(Some(app)),
        _ => {}
    }
}

/// Long screenshots need global input, which Wayland doesn't allow.
pub fn preflight() -> Result<(), String> {
    #[cfg(target_os = "linux")]
    {
        let wayland = std::env::var("XDG_SESSION_TYPE").map(|v| v == "wayland").unwrap_or(false)
            || std::env::var_os("WAYLAND_DISPLAY").is_some();
        if wayland {
            return Err("Long screenshots need an X11 session for now.\n\nLog out, pick the \"Xorg\" / \"X11\" session on the login screen, and try again. Normal screenshots work on Wayland.".into());
        }
    }
    Ok(())
}

pub fn start(app: &AppHandle, area: Area) -> Result<(), String> {
    preflight()?;
    if ACTIVE.swap(true, Ordering::SeqCst) {
        return Err("A long screenshot is already running.".into());
    }
    STOP.store(RUN, Ordering::SeqCst);
    MANUAL.store(false, Ordering::SeqCst);
    let app = app.clone();
    std::thread::spawn(move || {
        let result = run(&app, area);
        let handle = app.clone();
        let _ = app.run_on_main_thread(move || recorder::close_long_helpers(&handle));
        ACTIVE.store(false, Ordering::SeqCst);
        *PARKED.lock().unwrap() = None;
        match result {
            Ok(Some(img)) => open_viewer(&app, img),
            Ok(None) => {}
            Err(e) => crate::show_error(&app, "Long screenshot", &e),
        }
    });
    Ok(())
}

fn find_monitor(area: &Area) -> Result<xcap::Monitor, String> {
    let all = xcap::Monitor::all().map_err(|e| format!("Couldn't list screens: {e}"))?;
    let m = area.monitor;
    all.into_iter()
        .find(|x| x.x().ok() == Some(m.x) && x.y().ok() == Some(m.y))
        .ok_or_else(|| "The screen for this area went away.".to_string())
}

fn grab(monitor: &xcap::Monitor, area: &Area) -> Result<Frame, String> {
    let img = monitor
        .capture_region(area.x.max(0) as u32, area.y.max(0) as u32, area.w, area.h)
        .map_err(|e| format!("Couldn't capture the screen: {e}"))?;
    Ok(Frame { w: img.width() as usize, h: img.height() as usize, rgba: img.into_raw() })
}

/// Capture once the screen stops changing (smooth scrolling, lazy loading).
fn settled(monitor: &xcap::Monitor, area: &Area) -> Result<Frame, String> {
    let mut last = grab(monitor, area)?;
    for _ in 0..8 {
        std::thread::sleep(Duration::from_millis(70));
        let next = grab(monitor, area)?;
        if next.rgba == last.rgba {
            return Ok(next);
        }
        last = next;
    }
    Ok(last)
}

fn simulate(event: rdev::EventType) {
    mark_own_input();
    let _ = rdev::simulate(&event);
    mark_own_input();
}

fn scroll(notches: i64) {
    // rdev: negative delta_y scrolls down.
    simulate(rdev::EventType::Wheel { delta_x: 0, delta_y: -notches });
}

fn progress(app: &AppHandle, s: &Stitcher) {
    let _ = app.emit_to("long-bar", "long-progress", s.height());
}

/// Biggest image we build: tall enough for very long pages, small enough to edit.
fn max_height(w: usize) -> usize {
    (120_000_000 / w.max(1)).clamp(2_000, 30_000)
}

fn run(app: &AppHandle, area: Area) -> Result<Option<LongImage>, String> {
    // Let the selection overlay disappear before the first capture.
    std::thread::sleep(Duration::from_millis(350));
    let monitor = find_monitor(&area)?;
    let m = area.monitor;
    let area = Area {
        w: area.w.min(m.w.saturating_sub(area.x.max(0) as u32)),
        h: area.h.min(m.h.saturating_sub(area.y.max(0) as u32)),
        ..area
    };
    if area.w < 20 || area.h < 60 {
        return Err("Choose a taller area for a long screenshot (at least 60 pixels).".into());
    }
    {
        let handle = app.clone();
        let a = area;
        let _ = app.run_on_main_thread(move || recorder::open_long_helpers(&handle, &a));
    }

    let first = settled(&monitor, &area)?;
    let mut stitcher = Stitcher::new(&first, max_height(first.w));

    // Park the mouse in the middle of the area so the wheel scrolls what's under it.
    let center = ((m.x + area.x) as f64 + area.w as f64 / 2.0, (m.y + area.y) as f64 + area.h as f64 / 2.0);
    *PARKED.lock().unwrap() = Some(center);
    simulate(rdev::EventType::MouseMove { x: center.0, y: center.1 });
    std::thread::sleep(Duration::from_millis(120));

    let mut notches: i64 = 3;
    let mut same = 0;
    let mut misses = 0;
    loop {
        if STOP.load(Ordering::SeqCst) != RUN || stitcher.full() {
            break;
        }
        if MANUAL.load(Ordering::SeqCst) {
            std::thread::sleep(Duration::from_millis(90));
            let frame = grab(&monitor, &area)?;
            if let Step::Added(_) = stitcher.push(&frame) {
                progress(app, &stitcher);
            }
            continue;
        }

        scroll(notches);
        let frame = settled(&monitor, &area)?;
        if MANUAL.load(Ordering::SeqCst) {
            stitcher.push(&frame);
            continue;
        }
        match stitcher.push(&frame) {
            Step::Added(dy) => {
                same = 0;
                misses = 0;
                progress(app, &stitcher);
                // Aim for about half a frame per step.
                let per_notch = (dy as f64 / notches as f64).max(1.0);
                notches = ((area.h as f64 * 0.5 / per_notch).floor() as i64).clamp(1, 15);
            }
            Step::Same => {
                // Maybe still loading; give it one more try before calling it the end.
                same += 1;
                if same >= 2 {
                    break;
                }
                std::thread::sleep(Duration::from_millis(400));
            }
            Step::NoMatch => {
                // Scrolled too far to line up: go back and take smaller steps.
                misses += 1;
                if misses > 4 {
                    break;
                }
                scroll(-notches);
                let back = settled(&monitor, &area)?;
                stitcher.push(&back);
                notches = (notches / 2).max(1);
            }
        }
    }

    if STOP.load(Ordering::SeqCst) == CANCEL {
        return Ok(None);
    }
    let (w, h, rgba) = stitcher.into_image();
    let img = image::RgbaImage::from_raw(w as u32, h as u32, rgba).ok_or("Couldn't build the image")?;
    let png = crate::encode_png(&img)?;
    Ok(Some(LongImage { png, w: w as u32, h: h as u32, scale: m.scale, tiles: Vec::new() }))
}

fn open_viewer(app: &AppHandle, img: LongImage) {
    let state = app.state::<LongState>();
    let id = {
        let mut n = state.next.lock().unwrap();
        *n += 1;
        *n
    };
    let (w, h, scale) = (img.w, img.h, img.scale);
    state.images.lock().unwrap().insert(id, img);
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || {
        let url = format!("long.html#id={id}&scale={scale}");
        let built = WebviewWindowBuilder::new(&handle, format!("long-view-{id}"), WebviewUrl::App(url.into()))
            .title(format!("Long screenshot — {w} × {h}"))
            .inner_size(1100.0, 820.0)
            .min_inner_size(640.0, 420.0)
            .center()
            .focused(true)
            .build();
        if let Ok(win) = built {
            let _ = win.set_focus();
            let label = win.label().to_string();
            let h2 = handle.clone();
            win.on_window_event(move |e| {
                if let tauri::WindowEvent::Destroyed = e {
                    if let Some(id) = label.strip_prefix("long-view-").and_then(|s| s.parse::<u32>().ok()) {
                        h2.state::<LongState>().images.lock().unwrap().remove(&id);
                    }
                }
            });
        }
    });
}
