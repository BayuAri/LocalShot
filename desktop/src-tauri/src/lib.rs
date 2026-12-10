//! LocalShot for Windows and Linux.
//!
//! A tray app. A global hotkey captures every monitor and opens a full-screen overlay
//! window per monitor (the web UI in `src/`):
//! - screenshot mode: select an area, annotate, then copy or save (PNG comes back here);
//! - record mode: select an area (or click for full screen), then record it to .mp4
//!   (see `recorder.rs`);
//! - long mode: select an area, then scroll and stitch it into one tall image
//!   (see `longshot.rs`).
//! Nothing ever leaves the computer.

mod editor;
mod longshot;
mod recorder;
mod stitch;

use std::path::{Path, PathBuf};
use std::sync::Mutex;

use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use image::ImageEncoder;
use tauri::image::Image;
use tauri::ipc::{InvokeBody, Request, Response};
use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem, Submenu};
use tauri::tray::TrayIconBuilder;
use tauri::{AppHandle, Manager, PhysicalPosition, PhysicalSize, RunEvent, State, WebviewUrl, WebviewWindowBuilder, Wry};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_dialog::{DialogExt, MessageDialogKind};
use tauri_plugin_global_shortcut::{Code, GlobalShortcutExt, Modifiers, Shortcut, ShortcutState};
use tauri_plugin_opener::OpenerExt;

use recorder::{Area, Monitor, RecState};

/// One captured monitor.
struct Capture {
    png: Vec<u8>,
    monitor: Monitor,
}

#[derive(Clone, Copy, PartialEq)]
enum Mode {
    Screenshot,
    Record,
    Long,
}

struct AppState {
    captures: Mutex<Vec<Capture>>,
    busy: Mutex<bool>,
    mode: Mutex<Mode>,
    stop_item: Mutex<Option<MenuItem<Wry>>>,
}

impl Default for AppState {
    fn default() -> Self {
        AppState {
            captures: Mutex::new(Vec::new()),
            busy: Mutex::new(false),
            mode: Mutex::new(Mode::Screenshot),
            stop_item: Mutex::new(None),
        }
    }
}

const SCREENSHOT_HOTKEY: &str = "Ctrl+Shift+2";
const RECORD_HOTKEY: &str = "Ctrl+Shift+Alt+2";
const PAUSE_HOTKEY: &str = "Ctrl+Shift+Alt+P";
const LONG_HOTKEY: &str = "Ctrl+Shift+Alt+L";

fn screenshot_shortcut() -> Shortcut {
    Shortcut::new(Some(Modifiers::CONTROL | Modifiers::SHIFT), Code::Digit2)
}
fn record_shortcut() -> Shortcut {
    Shortcut::new(Some(Modifiers::CONTROL | Modifiers::SHIFT | Modifiers::ALT), Code::Digit2)
}
fn long_shortcut() -> Shortcut {
    Shortcut::new(Some(Modifiers::CONTROL | Modifiers::SHIFT | Modifiers::ALT), Code::KeyL)
}
fn pause_shortcut() -> Shortcut {
    Shortcut::new(Some(Modifiers::CONTROL | Modifiers::SHIFT | Modifiers::ALT), Code::KeyP)
}

/// Save folders chosen in the tray (screenshots, recordings); read from settings at start.
static FOLDERS: Mutex<(Option<PathBuf>, Option<PathBuf>)> = Mutex::new((None, None));

fn default_screenshot_dir() -> PathBuf {
    dirs::picture_dir().or_else(dirs::home_dir).unwrap_or_else(|| PathBuf::from(".")).join("LocalShot")
}

fn default_videos_dir() -> PathBuf {
    dirs::video_dir().or_else(dirs::home_dir).unwrap_or_else(|| PathBuf::from(".")).join("LocalShot")
}

fn screenshot_dir() -> PathBuf {
    FOLDERS.lock().unwrap().0.clone().unwrap_or_else(default_screenshot_dir)
}

pub(crate) fn videos_dir() -> PathBuf {
    FOLDERS.lock().unwrap().1.clone().unwrap_or_else(default_videos_dir)
}

fn load_folders(app: &AppHandle) {
    let s = recorder::load_settings(app);
    *FOLDERS.lock().unwrap() = (s.screenshot_folder.map(PathBuf::from), s.video_folder.map(PathBuf::from));
}

/// "Pictures/LocalShot" style: the last two parts of a folder, for menu labels.
fn short_path(p: &std::path::Path) -> String {
    let parts: Vec<_> = p.components().rev().take(2).collect();
    parts.into_iter().rev().map(|c| c.as_os_str().to_string_lossy().to_string()).collect::<Vec<_>>().join("/")
}

/// Ask for a new save folder (screenshots or recordings) and remember it.
fn choose_save_folder(app: &AppHandle, videos: bool) {
    let app = app.clone();
    std::thread::spawn(move || {
        let current = if videos { videos_dir() } else { screenshot_dir() };
        let _ = std::fs::create_dir_all(&current);
        let picked = app
            .dialog()
            .file()
            .set_title(if videos { "Choose where recordings are saved" } else { "Choose where screenshots are saved" })
            .set_directory(&current)
            .blocking_pick_folder()
            .and_then(|p| p.into_path().ok());
        let Some(dir) = picked else { return };
        let mut s = recorder::load_settings(&app);
        if videos { s.video_folder = Some(dir.display().to_string()) } else { s.screenshot_folder = Some(dir.display().to_string()) }
        recorder::save_settings(&app, &s);
        load_folders(&app);
        let handle = app.clone();
        let _ = app.run_on_main_thread(move || rebuild_tray(&handle));
    });
}

fn file_name() -> String {
    chrono::Local::now().format("Screenshot %Y-%m-%d at %H.%M.%S.png").to_string()
}

pub(crate) fn show_error(app: &AppHandle, title: &str, text: &str) {
    app.dialog().message(text).title(title).kind(MessageDialogKind::Error).show(|_| {});
}

// MARK: - Capture

pub(crate) fn encode_png(img: &image::RgbaImage) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    // Fast compression: this PNG only travels to the overlay window.
    PngEncoder::new_with_quality(&mut out, CompressionType::Fast, FilterType::NoFilter)
        .write_image(img.as_raw(), img.width(), img.height(), image::ExtendedColorType::Rgba8)
        .map_err(|e| e.to_string())?;
    Ok(out)
}

fn capture_all() -> Result<Vec<Capture>, String> {
    let monitors = xcap::Monitor::all().map_err(|e| format!("Couldn't list screens: {e}"))?;
    let mut captures = Vec::new();
    for m in monitors {
        let img = m.capture_image().map_err(|e| format!("Couldn't capture the screen: {e}"))?;
        let scale = m.scale_factor().map(|s| s as f64).unwrap_or(1.0).max(0.5);
        captures.push(Capture {
            png: encode_png(&img)?,
            monitor: Monitor {
                x: m.x().map_err(|e| e.to_string())?,
                y: m.y().map_err(|e| e.to_string())?,
                w: img.width(),
                h: img.height(),
                scale,
            },
        });
    }
    if captures.is_empty() {
        return Err("No screens found".into());
    }
    Ok(captures)
}

fn begin(app: &AppHandle, mode: Mode) {
    if longshot::is_active() {
        longshot::finish(); // any capture hotkey finishes a running long screenshot
        return;
    }
    if mode == Mode::Long {
        if let Err(e) = longshot::preflight() {
            show_error(app, "Can't take a long screenshot", &e);
            return;
        }
    }
    if mode == Mode::Record {
        if recorder::is_recording(app) {
            recorder::stop(app); // the record hotkey also stops a running recording
            return;
        }
        if let Err(e) = recorder::preflight() {
            show_error(app, "Can't record the screen", &e);
            return;
        }
    }
    let state = app.state::<AppState>();
    {
        let mut busy = state.busy.lock().unwrap();
        if *busy {
            return;
        }
        *busy = true;
    }
    *state.mode.lock().unwrap() = mode;
    let app = app.clone();
    std::thread::spawn(move || match capture_all() {
        Ok(captures) => {
            let handle = app.clone();
            let _ = app.run_on_main_thread(move || open_overlays(&handle, captures));
        }
        Err(err) => {
            *app.state::<AppState>().busy.lock().unwrap() = false;
            show_error(&app, "LocalShot", &err);
        }
    });
}

fn open_overlays(app: &AppHandle, captures: Vec<Capture>) {
    let geometry: Vec<Monitor> = captures.iter().map(|c| c.monitor).collect();
    *app.state::<AppState>().captures.lock().unwrap() = captures;

    for (i, m) in geometry.into_iter().enumerate() {
        let label = format!("overlay-{i}");
        let built = WebviewWindowBuilder::new(app, &label, WebviewUrl::App("overlay.html".into()))
            .title("LocalShot")
            .decorations(false)
            .resizable(false)
            .always_on_top(true)
            .skip_taskbar(true)
            .shadow(false)
            .visible(false)
            .build();
        let Ok(win) = built else { continue };
        let _ = win.set_position(PhysicalPosition::new(m.x, m.y));
        let _ = win.set_size(PhysicalSize::new(m.w, m.h));
        // Full screen covers taskbars/panels on Windows and Linux.
        #[cfg(not(target_os = "macos"))]
        let _ = win.set_fullscreen(true);
        let _ = win.show();
        if i == 0 {
            let _ = win.set_focus();
        }
    }
}

fn close_all_overlays(app: &AppHandle) {
    for (label, win) in app.webview_windows() {
        if label.starts_with("overlay-") {
            let _ = win.close();
        }
    }
    let state = app.state::<AppState>();
    state.captures.lock().unwrap().clear();
    *state.busy.lock().unwrap() = false;
}

// MARK: - Commands (called from the overlay and helper windows)

/// The captured PNG for overlay `index`, as raw bytes.
#[tauri::command]
fn get_capture(index: usize, state: State<'_, AppState>) -> Result<Response, String> {
    let caps = state.captures.lock().unwrap();
    let cap = caps.get(index).ok_or("No capture for this screen")?;
    Ok(Response::new(cap.png.clone()))
}

#[tauri::command]
fn get_mode(app: AppHandle, state: State<'_, AppState>, index: Option<usize>) -> serde_json::Value {
    let s = recorder::load_settings(&app);
    let current = *state.mode.lock().unwrap();
    let mode = match current {
        Mode::Record => "record",
        Mode::Long => "long",
        Mode::Screenshot => "screenshot",
    };
    // Offer the last area again (like the macOS screen recorder) on the screen it was on.
    let last = match current {
        Mode::Record => s.last_record,
        Mode::Long => s.last_long,
        Mode::Screenshot => None,
    };
    let monitor = index.and_then(|i| state.captures.lock().unwrap().get(i).map(|c| c.monitor));
    let last = match (last, monitor) {
        (Some(a), Some(m)) if a.on(&m) => Some(serde_json::json!({ "x": a.x, "y": a.y, "w": a.w, "h": a.h })),
        _ => None,
    };
    serde_json::json!({ "mode": mode, "sound": s.sound, "mic": s.mic, "last": last })
}

/// Remember the area for next time (a full-screen choice forgets it).
fn remember_area(app: &AppHandle, area: &Area, long: bool) {
    let mut s = recorder::load_settings(app);
    let last = recorder::LastArea::of(area);
    if long { s.last_long = last } else { s.last_record = last }
    recorder::save_settings(app, &s);
}

#[tauri::command]
fn set_record_audio(app: AppHandle, sound: bool, mic: bool) {
    let mut s = recorder::load_settings(&app);
    s.sound = sound;
    s.mic = mic;
    recorder::save_settings(&app, &s);
    rebuild_tray(&app);
}

#[tauri::command]
fn close_overlays(app: AppHandle) {
    close_all_overlays(&app);
}

/// Start recording an area of overlay `index`'s monitor (physical pixels, monitor-relative).
#[tauri::command]
async fn start_recording(app: AppHandle, index: usize, x: i32, y: i32, w: u32, h: u32, full: bool) -> Result<(), String> {
    let monitor = {
        let state = app.state::<AppState>();
        let caps = state.captures.lock().unwrap();
        caps.get(index).map(|c| c.monitor).ok_or("No capture for this screen")?
    };
    close_all_overlays(&app);
    let area = if full {
        Area { monitor, x: 0, y: 0, w: monitor.w, h: monitor.h, full: true }
    } else {
        Area { monitor, x, y, w, h, full: false }
    };
    remember_area(&app, &area, false);
    recorder::start(&app, area).map_err(|e| {
        show_error(&app, "Couldn't start recording", &e);
        e
    })
}

/// Start a long screenshot of an area of overlay `index`'s monitor (physical pixels).
#[tauri::command]
async fn start_long(app: AppHandle, index: usize, x: i32, y: i32, w: u32, h: u32, full: bool) -> Result<(), String> {
    let monitor = {
        let state = app.state::<AppState>();
        let caps = state.captures.lock().unwrap();
        caps.get(index).map(|c| c.monitor).ok_or("No capture for this screen")?
    };
    close_all_overlays(&app);
    let area = if full {
        Area { monitor, x: 0, y: 0, w: monitor.w, h: monitor.h, full: true }
    } else {
        Area { monitor, x, y, w, h, full: false }
    };
    remember_area(&app, &area, true);
    longshot::start(&app, area).map_err(|e| {
        show_error(&app, "Long screenshot", &e);
        e
    })
}

/// Discard button of the video editor: after a confirmation, close the editor and move
/// the recording to the Trash / Recycle Bin.
#[tauri::command]
async fn discard_video(app: AppHandle, window: tauri::WebviewWindow, path: String) -> Result<bool, String> {
    use tauri_plugin_dialog::{MessageDialogButtons, MessageDialogKind};
    let path = PathBuf::from(path);
    let is_video = path.extension().and_then(|e| e.to_str()).map(|e| e.eq_ignore_ascii_case("mp4")).unwrap_or(false);
    if !is_video || !path.is_file() {
        return Err("This recording can't be discarded.".into());
    }
    let name = path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    let dialog = app.clone();
    let sure = tauri::async_runtime::spawn_blocking(move || {
        dialog
            .dialog()
            .message(format!("\"{name}\" will be moved to the {}.", if cfg!(windows) { "Recycle Bin" } else { "Trash" }))
            .title("Discard this recording?")
            .kind(MessageDialogKind::Warning)
            .buttons(MessageDialogButtons::OkCancelCustom("Discard".into(), "Keep".into()))
            .blocking_show()
    })
    .await
    .map_err(|e| e.to_string())?;
    if !sure {
        return Ok(false);
    }
    let _ = window.close();
    // Give the player a moment to let go of the file (Windows won't move open files).
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(600));
        if let Err(e) = trash::delete(&path) {
            show_error(&app, "Couldn't discard the recording", &e.to_string());
        }
    });
    Ok(true)
}

#[tauri::command]
fn long_finish() {
    longshot::finish();
}

#[tauri::command]
fn long_cancel() {
    longshot::cancel();
}

/// The stitched PNG for long screenshot `id`.
#[tauri::command]
fn get_long_image(id: u32, state: State<'_, longshot::LongState>) -> Result<Response, String> {
    let images = state.images.lock().unwrap();
    let img = images.get(&id).ok_or("This long screenshot is gone")?;
    Ok(Response::new(img.png.clone()))
}

fn header_u32(request: &Request<'_>, name: &str) -> Result<u32, String> {
    request
        .headers()
        .get(name)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse().ok())
        .ok_or_else(|| format!("Missing {name}"))
}

/// One horizontal band of the annotated long screenshot (PNG), starting at row `x-y`.
#[tauri::command]
fn long_tile(request: Request<'_>, state: State<'_, longshot::LongState>) -> Result<(), String> {
    let id = header_u32(&request, "x-id")?;
    let y = header_u32(&request, "x-y")?;
    let bytes = raw_body(&request)?;
    let mut images = state.images.lock().unwrap();
    let img = images.get_mut(&id).ok_or("This long screenshot is gone")?;
    if y == 0 {
        img.tiles.clear();
    }
    img.tiles.push((y, bytes));
    Ok(())
}

/// Put the tiles sent with `long_tile` together, then copy or save the result.
#[tauri::command]
async fn long_output(
    app: AppHandle,
    id: u32,
    action: String,
    width: Option<u32>,
    height: Option<u32>,
) -> Result<Option<String>, String> {
    let (w, h, tiles, original, source) = {
        let state = app.state::<longshot::LongState>();
        let mut images = state.images.lock().unwrap();
        let img = images.get_mut(&id).ok_or("This image is gone")?;
        // A cropped image is smaller than the original.
        (width.unwrap_or(img.w), height.unwrap_or(img.h), std::mem::take(&mut img.tiles), img.png.clone(), img.source.clone())
    };
    let handle = app.clone();
    let rgba = tauri::async_runtime::spawn_blocking(move || -> Result<image::RgbaImage, String> {
        if tiles.is_empty() {
            return Ok(image::load_from_memory(&original).map_err(|e| e.to_string())?.to_rgba8());
        }
        let mut out = image::RgbaImage::new(w, h);
        for (y, png) in tiles {
            let tile = image::load_from_memory_with_format(&png, image::ImageFormat::Png).map_err(|e| e.to_string())?.to_rgba8();
            image::imageops::replace(&mut out, &tile, 0, y as i64);
        }
        Ok(out)
    })
    .await
    .map_err(|e| e.to_string())??;

    if action == "copy" {
        let (w, h) = rgba.dimensions();
        return handle
            .clipboard()
            .write_image(&Image::new_owned(rgba.into_raw(), w, h))
            .map(|_| None)
            .map_err(|e| format!("Couldn't copy to the clipboard: {e}"));
    }
    // Edited files go next to the original as "name (edited).png".
    let (dir, name) = match &source {
        Some(src) => (
            src.parent().map(|p| p.to_path_buf()).unwrap_or_else(screenshot_dir),
            format!("{} (edited).png", src.file_stem().map(|s| s.to_string_lossy().to_string()).unwrap_or_default()),
        ),
        None => (screenshot_dir(), file_name()),
    };
    let quick = action == "quick";
    let path = tauri::async_runtime::spawn_blocking(move || pick_save_path_in(&handle, quick, dir, name))
        .await
        .map_err(|e| e.to_string())?;
    let Some(path) = path else { return Ok(None) };
    tauri::async_runtime::spawn_blocking(move || {
        let format = match path.extension().and_then(|e| e.to_str()).map(|e| e.to_ascii_lowercase()).as_deref() {
            Some("jpg") | Some("jpeg") => image::ImageFormat::Jpeg,
            _ => image::ImageFormat::Png,
        };
        let out = if format == image::ImageFormat::Jpeg {
            image::DynamicImage::ImageRgba8(rgba).to_rgb8().save_with_format(&path, format)
        } else {
            rgba.save_with_format(&path, format)
        };
        out.map_err(|e| format!("Couldn't save: {e}"))?;
        Ok(Some(path.display().to_string()))
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
fn toggle_pause(app: AppHandle) {
    let handle = app.clone();
    std::thread::spawn(move || recorder::toggle_pause(&handle));
}

#[tauri::command]
fn stop_recording(app: AppHandle) {
    recorder::stop(&app);
}

fn raw_body(request: &Request<'_>) -> Result<Vec<u8>, String> {
    match request.body() {
        InvokeBody::Raw(bytes) => Ok(bytes.clone()),
        _ => Err("Expected image bytes".into()),
    }
}

/// Copies the finished PNG to the clipboard as an image.
#[tauri::command]
fn copy_image(app: AppHandle, request: Request<'_>) -> Result<(), String> {
    let bytes = raw_body(&request)?;
    let rgba = image::load_from_memory_with_format(&bytes, image::ImageFormat::Png)
        .map_err(|e| e.to_string())?
        .to_rgba8();
    let (w, h) = rgba.dimensions();
    close_all_overlays(&app);
    app.clipboard()
        .write_image(&Image::new_owned(rgba.into_raw(), w, h))
        .map_err(|e| format!("Couldn't copy to the clipboard: {e}"))
}

/// Saves the finished PNG. Asks where, unless `x-quick-save` is set.
#[tauri::command]
async fn save_image(app: AppHandle, request: Request<'_>) -> Result<Option<String>, String> {
    let bytes = raw_body(&request)?;
    let quick = request.headers().get("x-quick-save").is_some();
    close_all_overlays(&app);
    let Some(path) = pick_save_path(&app, quick) else { return Ok(None) };
    std::fs::write(&path, bytes).map_err(|e| format!("Couldn't save: {e}"))?;
    Ok(Some(path.display().to_string()))
}

/// Where to save a screenshot: asks, unless `quick`. Blocks, so not on the main thread.
fn unused_path(dir: &std::path::Path, name: &str) -> PathBuf {
    let first = dir.join(name);
    if !first.exists() {
        return first;
    }
    let p = std::path::Path::new(name);
    let stem = p.file_stem().map(|s| s.to_string_lossy().to_string()).unwrap_or_default();
    let ext = p.extension().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "png".into());
    (2..).map(|n| dir.join(format!("{stem} {n}.{ext}"))).find(|p| !p.exists()).unwrap()
}

/// Open files given on the command line: images in the image editor, videos in the
/// video editor.
fn open_paths(app: &AppHandle, paths: impl Iterator<Item = PathBuf>) {
    for p in paths.filter(|p| p.is_file()) {
        let ext = p.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
        if longshot::is_image(&p) {
            if let Err(e) = longshot::open_file(app, &p) {
                show_error(app, "Edit image", &e);
            }
        } else if ["mp4", "mov", "m4v", "webm", "mkv"].contains(&ext.as_str()) {
            editor::open(app, &p, false);
        }
    }
}

/// Ask for an image file and open it in the image editor.
fn choose_image_to_edit(app: &AppHandle) {
    let app = app.clone();
    std::thread::spawn(move || {
        let dir = screenshot_dir();
        let picked = app
            .dialog()
            .file()
            .set_title("Choose an image to annotate")
            .set_directory(&dir)
            .add_filter("Image", longshot::IMAGE_EXTENSIONS)
            .blocking_pick_files()
            .unwrap_or_default();
        for p in picked.into_iter().filter_map(|p| p.into_path().ok()) {
            if let Err(e) = longshot::open_file(&app, &p) {
                show_error(&app, "Edit image", &e);
            }
        }
    });
}

#[tauri::command]
fn open_image_dialog(app: AppHandle) {
    choose_image_to_edit(&app);
}

fn pick_save_path(app: &AppHandle, quick: bool) -> Option<PathBuf> {
    pick_save_path_in(app, quick, screenshot_dir(), file_name())
}

/// `quick` saves to `dir/name` without asking (adding " 2", " 3"… if it exists).
fn pick_save_path_in(app: &AppHandle, quick: bool, dir: PathBuf, name: String) -> Option<PathBuf> {
    let _ = std::fs::create_dir_all(&dir);
    let path = if quick {
        Some(unused_path(&dir, &name))
    } else {
        app.dialog()
            .file()
            .set_title("Save image")
            .set_directory(&dir)
            .set_file_name(&name)
            .add_filter("PNG image", &["png"])
            .add_filter("JPEG image", &["jpg", "jpeg"])
            .blocking_save_file()
            .and_then(|p| p.into_path().ok())
    };
    let mut path = path?;
    if path.extension().is_none() {
        path.set_extension("png");
    }
    Some(path)
}

// MARK: - Recording callbacks (from recorder.rs)

pub(crate) fn recording_changed(app: &AppHandle) {
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || rebuild_tray(&handle));
}

pub(crate) fn update_tray_timer(app: &AppHandle, secs: u64, paused: bool) {
    let text = format!("{}:{:02}", secs / 60, secs % 60);
    if let Some(item) = app.state::<AppState>().stop_item.lock().unwrap().as_ref() {
        let _ = item.set_text(format!("■  Stop Recording   {text}"));
    }
    if let Some(tray) = app.tray_by_id("main") {
        let what = if paused { "paused" } else { "recording" };
        let _ = tray.set_tooltip(Some(format!("LocalShot — {what} {text}")));
    }
}

pub(crate) fn recording_saved(app: &AppHandle, path: &Path) {
    if recorder::load_settings(app).open_editor {
        editor::open(app, path, true);
    } else {
        let _ = app.opener().reveal_item_in_dir(path);
    }
}

// MARK: - Video editor commands

#[tauri::command]
async fn export_video(source: String, start: f64, end: f64, items: Vec<editor::ExportItem>) -> Result<String, String> {
    let source = PathBuf::from(source);
    tauri::async_runtime::spawn_blocking(move || editor::export(&source, start, end, items))
        .await
        .map_err(|e| e.to_string())?
        .map(|p| p.display().to_string())
}

#[tauri::command]
fn reveal_file(app: AppHandle, path: String) {
    let _ = app.opener().reveal_item_in_dir(PathBuf::from(path));
}

fn choose_video_to_edit(app: &AppHandle) {
    let app = app.clone();
    std::thread::spawn(move || {
        let dir = videos_dir();
        let _ = std::fs::create_dir_all(&dir);
        let picked = app
            .dialog()
            .file()
            .set_title("Choose a video to trim and annotate")
            .set_directory(&dir)
            .add_filter("Video", &["mp4", "mov", "m4v", "webm", "mkv"])
            .blocking_pick_file()
            .and_then(|p| p.into_path().ok());
        if let Some(path) = picked {
            editor::open(&app, &path, false);
        }
    });
}

// MARK: - Tray

fn open_folder(app: &AppHandle, dir: PathBuf) {
    let _ = std::fs::create_dir_all(&dir);
    let _ = app.opener().open_path(dir.display().to_string(), None::<&str>);
}

fn tray_icon(app: &AppHandle, recording: bool) -> Option<Image<'static>> {
    if recording {
        Image::from_bytes(include_bytes!("../icons/recording.png")).ok()
    } else {
        app.default_window_icon().map(|i| i.clone().to_owned())
    }
}

fn build_menu(app: &AppHandle) -> tauri::Result<Menu<Wry>> {
    let state = app.state::<AppState>();
    let rec = app.state::<RecState>();
    let saving = rec.saving.load(std::sync::atomic::Ordering::SeqCst);
    let menu = Menu::new(app)?;

    if recorder::is_recording(app) {
        let stop = MenuItem::with_id(app, "stop", "■  Stop Recording", true, None::<&str>)?;
        let pause_label = if recorder::is_paused(app) { "▶  Resume Recording" } else { "❚❚  Pause Recording" };
        let pause = MenuItem::with_id(app, "pause", format!("{pause_label}   {PAUSE_HOTKEY}"), true, None::<&str>)?;
        menu.append(&stop)?;
        menu.append(&pause)?;
        *state.stop_item.lock().unwrap() = Some(stop);
    } else {
        *state.stop_item.lock().unwrap() = None;
        let take = MenuItem::with_id(app, "take", format!("Take Screenshot    {SCREENSHOT_HOTKEY}"), true, None::<&str>)?;
        let long = MenuItem::with_id(app, "long", format!("Long Screenshot    {LONG_HOTKEY}"), true, None::<&str>)?;
        let edit_image = MenuItem::with_id(app, "edit-image", "Edit Image…", true, None::<&str>)?;
        let record_label = if saving { "Saving recording…".to_string() } else { format!("Record Screen    {RECORD_HOTKEY}") };
        let record = MenuItem::with_id(app, "record", record_label, !saving, None::<&str>)?;
        menu.append(&take)?;
        menu.append(&long)?;
        menu.append(&record)?;

        let s = recorder::load_settings(app);
        let options = Submenu::with_id(app, "options", "Recording Options", true)?;
        options.append(&CheckMenuItem::with_id(app, "opt-sound", "Record Computer Sound", true, s.sound, None::<&str>)?)?;
        options.append(&CheckMenuItem::with_id(app, "opt-mic", "Record Microphone", true, s.mic, None::<&str>)?)?;
        options.append(&CheckMenuItem::with_id(app, "opt-clicks", "Highlight Clicks", true, s.clicks, None::<&str>)?)?;
        options.append(&CheckMenuItem::with_id(app, "opt-keys", "Show Keystrokes", true, s.keys, None::<&str>)?)?;
        options.append(&CheckMenuItem::with_id(app, "opt-typing", "Show All Typing (not just shortcuts)", s.keys, s.all_typing, None::<&str>)?)?;
        options.append(&CheckMenuItem::with_id(app, "opt-countdown", "3-2-1 Countdown", true, s.countdown, None::<&str>)?)?;
        options.append(&CheckMenuItem::with_id(app, "opt-editor", "Open Editor After Recording", true, s.open_editor, None::<&str>)?)?;
        options.append(&PredefinedMenuItem::separator(app)?)?;
        options.append(&CheckMenuItem::with_id(app, "opt-fps30", "30 fps", true, s.fps != 60, None::<&str>)?)?;
        options.append(&CheckMenuItem::with_id(app, "opt-fps60", "60 fps", true, s.fps == 60, None::<&str>)?)?;
        menu.append(&options)?;
        menu.append(&edit_image)?;
        menu.append(&MenuItem::with_id(app, "edit", "Edit Video…", !saving, None::<&str>)?)?;
    }
    menu.append(&PredefinedMenuItem::separator(app)?)?;
    menu.append(&MenuItem::with_id(app, "shots", "Open Screenshots Folder", true, None::<&str>)?)?;
    menu.append(&MenuItem::with_id(app, "videos", "Open Recordings Folder", true, None::<&str>)?)?;
    let folders = Submenu::with_id(app, "folders", "Save Folders", true)?;
    folders.append(&MenuItem::with_id(
        app,
        "folder-shots",
        format!("Screenshots: {}…", short_path(&screenshot_dir())),
        true,
        None::<&str>,
    )?)?;
    folders.append(&MenuItem::with_id(
        app,
        "folder-videos",
        format!("Recordings: {}…", short_path(&videos_dir())),
        true,
        None::<&str>,
    )?)?;
    let custom = { let f = FOLDERS.lock().unwrap(); f.0.is_some() || f.1.is_some() };
    folders.append(&PredefinedMenuItem::separator(app)?)?;
    folders.append(&MenuItem::with_id(app, "folder-reset", "Use Default Folders", custom, None::<&str>)?)?;
    menu.append(&folders)?;
    menu.append(&PredefinedMenuItem::separator(app)?)?;
    menu.append(&MenuItem::with_id(app, "quit", "Quit LocalShot", true, None::<&str>)?)?;
    Ok(menu)
}

fn rebuild_tray(app: &AppHandle) {
    let Some(tray) = app.tray_by_id("main") else { return };
    if let Ok(menu) = build_menu(app) {
        let _ = tray.set_menu(Some(menu));
    }
    let recording = recorder::is_recording(app);
    let _ = tray.set_icon(tray_icon(app, recording));
    if !recording {
        let _ = tray.set_tooltip(Some(format!("LocalShot — {SCREENSHOT_HOTKEY} screenshot, {RECORD_HOTKEY} record")));
    }
}

fn after_menu_closes(app: &AppHandle, mode: Mode) {
    let app = app.clone();
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(250));
        begin(&app, mode);
    });
}

fn on_menu(app: &AppHandle, id: &str) {
    let mut s = recorder::load_settings(app);
    match id {
        "take" => after_menu_closes(app, Mode::Screenshot),
        "long" => after_menu_closes(app, Mode::Long),
        "record" => after_menu_closes(app, Mode::Record),
        "stop" => recorder::stop(app),
        "pause" => {
            let app = app.clone();
            std::thread::spawn(move || recorder::toggle_pause(&app));
        }
        "edit" => choose_video_to_edit(app),
        "edit-image" => choose_image_to_edit(app),
        "shots" => open_folder(app, screenshot_dir()),
        "videos" => open_folder(app, videos_dir()),
        "folder-shots" => choose_save_folder(app, false),
        "folder-videos" => choose_save_folder(app, true),
        "folder-reset" => {
            s.screenshot_folder = None;
            s.video_folder = None;
            recorder::save_settings(app, &s);
            load_folders(app);
            rebuild_tray(app);
        }
        "quit" => {
            if recorder::is_recording(app) {
                recorder::stop(app);
            }
            app.exit(0)
        }
        id if id.starts_with("opt-") => {
            match id {
                "opt-sound" => s.sound = !s.sound,
                "opt-mic" => s.mic = !s.mic,
                "opt-clicks" => s.clicks = !s.clicks,
                "opt-keys" => s.keys = !s.keys,
                "opt-typing" => s.all_typing = !s.all_typing,
                "opt-countdown" => s.countdown = !s.countdown,
                "opt-editor" => s.open_editor = !s.open_editor,
                "opt-fps30" => s.fps = 30,
                "opt-fps60" => s.fps = 60,
                _ => {}
            }
            recorder::save_settings(app, &s);
            rebuild_tray(app);
        }
        _ => {}
    }
}

fn build_tray(app: &AppHandle) -> tauri::Result<()> {
    let menu = build_menu(app)?;
    let mut tray = TrayIconBuilder::with_id("main")
        .tooltip(format!("LocalShot — {SCREENSHOT_HOTKEY} screenshot, {RECORD_HOTKEY} record"))
        .menu(&menu)
        .show_menu_on_left_click(true)
        .on_menu_event(|app, event| on_menu(app, event.id().as_ref()));
    if let Some(icon) = tray_icon(app, false) {
        tray = tray.icon(icon);
    }
    tray.build(app)?;
    Ok(())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let app = tauri::Builder::default()
        // A second launch (e.g. "Open with LocalShot") hands its files to the running app.
        .plugin(tauri_plugin_single_instance::init(|app, argv, cwd| {
            open_paths(app, argv.iter().skip(1).map(|a| std::path::Path::new(&cwd).join(a)));
        }))
        .manage(AppState::default())
        .manage(RecState::default())
        .manage(longshot::LongState::default())
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(
            tauri_plugin_global_shortcut::Builder::new()
                .with_handler(|app, shortcut, event| {
                    if event.state() != ShortcutState::Pressed {
                        return;
                    }
                    if *shortcut == record_shortcut() {
                        begin(app, Mode::Record);
                    } else if *shortcut == long_shortcut() {
                        begin(app, Mode::Long);
                    } else if *shortcut == pause_shortcut() {
                        let app = app.clone();
                        std::thread::spawn(move || recorder::toggle_pause(&app));
                    } else {
                        begin(app, Mode::Screenshot);
                    }
                })
                .build(),
        )
        .invoke_handler(tauri::generate_handler![
            get_capture,
            get_mode,
            set_record_audio,
            close_overlays,
            copy_image,
            save_image,
            start_recording,
            start_long,
            long_finish,
            long_cancel,
            get_long_image,
            long_tile,
            long_output,
            discard_video,
            open_image_dialog,
            toggle_pause,
            stop_recording,
            export_video,
            reveal_file
        ])
        .setup(|app| {
            load_folders(app.handle());
            build_tray(app.handle())?;
            open_paths(app.handle(), std::env::args_os().skip(1).map(PathBuf::from));
            let shortcuts = app.global_shortcut();
            for (shortcut, label) in [
                (screenshot_shortcut(), SCREENSHOT_HOTKEY),
                (record_shortcut(), RECORD_HOTKEY),
                (pause_shortcut(), PAUSE_HOTKEY),
                (long_shortcut(), LONG_HOTKEY),
            ] {
                if let Err(e) = shortcuts.register(shortcut) {
                    eprintln!("Couldn't register {label}: {e}");
                }
            }
            // Print Screen too, when the system lets us have it.
            let _ = shortcuts.register(Shortcut::new(None, Code::PrintScreen));
            recorder::start_input_listener(app.handle());
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building LocalShot");

    app.run(|app, event| match event {
        // Stay in the tray when the last overlay window closes.
        RunEvent::ExitRequested { api, code, .. } => {
            if code.is_none() {
                api.prevent_exit();
            }
        }
        RunEvent::Exit => {
            if recorder::is_recording(app) {
                recorder::stop(app);
            }
        }
        _ => {}
    });
}
