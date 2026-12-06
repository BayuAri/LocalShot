//! LocalShot for Windows and Linux.
//!
//! A tray app: a global hotkey captures every monitor, opens a full-screen overlay
//! window per monitor (the web UI in `src/`), and the overlay sends the finished,
//! annotated PNG back here to be copied or saved. Nothing ever leaves the computer.

use std::path::PathBuf;
use std::sync::Mutex;

use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use image::ImageEncoder;
use tauri::image::Image;
use tauri::ipc::{InvokeBody, Request, Response};
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::TrayIconBuilder;
use tauri::{AppHandle, Manager, PhysicalPosition, PhysicalSize, RunEvent, State, WebviewUrl, WebviewWindowBuilder};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_global_shortcut::{Code, GlobalShortcutExt, Modifiers, Shortcut, ShortcutState};
use tauri_plugin_opener::OpenerExt;

/// One captured monitor.
struct Capture {
    png: Vec<u8>,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
}

#[derive(Default)]
struct AppState {
    captures: Mutex<Vec<Capture>>,
    busy: Mutex<bool>,
}

const HOTKEY_LABEL: &str = "Ctrl+Shift+2";

fn screenshot_dir() -> PathBuf {
    dirs::picture_dir()
        .or_else(dirs::home_dir)
        .unwrap_or_else(|| PathBuf::from("."))
        .join("LocalShot")
}

fn file_name() -> String {
    chrono::Local::now().format("Screenshot %Y-%m-%d at %H.%M.%S.png").to_string()
}

// MARK: - Capture

fn encode_png(img: &image::RgbaImage) -> Result<Vec<u8>, String> {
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
        captures.push(Capture {
            png: encode_png(&img)?,
            x: m.x().map_err(|e| e.to_string())?,
            y: m.y().map_err(|e| e.to_string())?,
            width: img.width(),
            height: img.height(),
        });
    }
    if captures.is_empty() {
        return Err("No screens found".into());
    }
    Ok(captures)
}

fn take_screenshot(app: &AppHandle) {
    let state = app.state::<AppState>();
    {
        let mut busy = state.busy.lock().unwrap();
        if *busy {
            return;
        }
        *busy = true;
    }
    let app = app.clone();
    std::thread::spawn(move || match capture_all() {
        Ok(captures) => {
            let handle = app.clone();
            let _ = app.run_on_main_thread(move || open_overlays(&handle, captures));
        }
        Err(err) => {
            *app.state::<AppState>().busy.lock().unwrap() = false;
            app.dialog().message(err).title("LocalShot").show(|_| {});
        }
    });
}

fn open_overlays(app: &AppHandle, captures: Vec<Capture>) {
    let geometry: Vec<(i32, i32, u32, u32)> = captures.iter().map(|c| (c.x, c.y, c.width, c.height)).collect();
    *app.state::<AppState>().captures.lock().unwrap() = captures;

    for (i, (x, y, w, h)) in geometry.into_iter().enumerate() {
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
        let _ = win.set_position(PhysicalPosition::new(x, y));
        let _ = win.set_size(PhysicalSize::new(w, h));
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

// MARK: - Commands (called from the overlay)

/// The captured PNG for overlay `index`, as raw bytes.
#[tauri::command]
fn get_capture(index: usize, state: State<'_, AppState>) -> Result<Response, String> {
    let caps = state.captures.lock().unwrap();
    let cap = caps.get(index).ok_or("No capture for this screen")?;
    Ok(Response::new(cap.png.clone()))
}

#[tauri::command]
fn close_overlays(app: AppHandle) {
    close_all_overlays(&app);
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

/// Saves the finished PNG. Asks where, unless `quick` is set in the header.
#[tauri::command]
async fn save_image(app: AppHandle, request: Request<'_>) -> Result<Option<String>, String> {
    let bytes = raw_body(&request)?;
    let quick = request.headers().get("x-quick-save").is_some();
    close_all_overlays(&app);

    let dir = screenshot_dir();
    let _ = std::fs::create_dir_all(&dir);
    let path = if quick {
        Some(dir.join(file_name()))
    } else {
        app.dialog()
            .file()
            .set_title("Save screenshot")
            .set_directory(&dir)
            .set_file_name(file_name())
            .add_filter("PNG image", &["png"])
            .blocking_save_file()
            .and_then(|p| p.into_path().ok())
    };
    let Some(mut path) = path else { return Ok(None) };
    if path.extension().is_none() {
        path.set_extension("png");
    }
    std::fs::write(&path, bytes).map_err(|e| format!("Couldn't save: {e}"))?;
    Ok(Some(path.display().to_string()))
}

// MARK: - App

fn open_folder(app: &AppHandle) {
    let dir = screenshot_dir();
    let _ = std::fs::create_dir_all(&dir);
    let _ = app.opener().open_path(dir.display().to_string(), None::<&str>);
}

fn build_tray(app: &AppHandle) -> tauri::Result<()> {
    let take = MenuItem::with_id(app, "take", format!("Take Screenshot    {HOTKEY_LABEL}"), true, None::<&str>)?;
    let folder = MenuItem::with_id(app, "folder", "Open Screenshots Folder", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "Quit LocalShot", true, None::<&str>)?;
    let separator = PredefinedMenuItem::separator(app)?;
    let menu = Menu::with_items(app, &[&take, &folder, &separator, &quit])?;

    let mut tray = TrayIconBuilder::with_id("main")
        .tooltip(format!("LocalShot — {HOTKEY_LABEL} to take a screenshot"))
        .menu(&menu)
        .show_menu_on_left_click(true)
        .on_menu_event(|app, event| match event.id().as_ref() {
            "take" => {
                // Let the menu close before capturing.
                let app = app.clone();
                std::thread::spawn(move || {
                    std::thread::sleep(std::time::Duration::from_millis(250));
                    take_screenshot(&app);
                });
            }
            "folder" => open_folder(app),
            "quit" => app.exit(0),
            _ => {}
        });
    if let Some(icon) = app.default_window_icon() {
        tray = tray.icon(icon.clone());
    }
    tray.build(app)?;
    Ok(())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let app = tauri::Builder::default()
        .manage(AppState::default())
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(
            tauri_plugin_global_shortcut::Builder::new()
                .with_handler(|app, _shortcut, event| {
                    if event.state() == ShortcutState::Pressed {
                        take_screenshot(app);
                    }
                })
                .build(),
        )
        .invoke_handler(tauri::generate_handler![get_capture, close_overlays, copy_image, save_image])
        .setup(|app| {
            build_tray(app.handle())?;
            let shortcuts = app.global_shortcut();
            if let Err(e) = shortcuts.register(Shortcut::new(Some(Modifiers::CONTROL | Modifiers::SHIFT), Code::Digit2)) {
                eprintln!("Couldn't register {HOTKEY_LABEL}: {e}");
            }
            // Print Screen too, when the system lets us have it.
            let _ = shortcuts.register(Shortcut::new(None, Code::PrintScreen));
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building LocalShot");

    app.run(|_app, event| {
        // Stay in the tray when the last overlay window closes.
        if let RunEvent::ExitRequested { api, code, .. } = event {
            if code.is_none() {
                api.prevent_exit();
            }
        }
    });
}
