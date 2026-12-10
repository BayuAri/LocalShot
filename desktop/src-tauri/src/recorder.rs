//! Screen recording to .mp4 with ffmpeg.
//!
//! - Windows: bundled ffmpeg, `ddagrab` (Desktop Duplication) + Media Foundation H.264.
//!   Computer sound (WASAPI loopback) and the microphone are captured with cpal into WAV
//!   files and mixed in when the recording is finished.
//! - Linux (X11): system ffmpeg, `x11grab` + libx264, PulseAudio/PipeWire for sound.
//!
//! Pausing ends the current segment; resuming starts a new one. At the end the segments
//! are joined, so paused time never appears in the video.

use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter, Manager, PhysicalPosition, PhysicalSize, WebviewUrl, WebviewWindow, WebviewWindowBuilder};

// MARK: - Settings (persisted as JSON in the app config folder)

#[derive(Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub sound: bool,
    pub mic: bool,
    pub clicks: bool,
    pub keys: bool,
    pub all_typing: bool,
    pub countdown: bool,
    pub fps: u32,
    pub open_editor: bool,
    /// The last area chosen for a recording / a long screenshot, offered again next time.
    pub last_record: Option<LastArea>,
    pub last_long: Option<LastArea>,
    /// Chosen save folders (None: Pictures/LocalShot and Videos/LocalShot).
    pub screenshot_folder: Option<String>,
    pub video_folder: Option<String>,
}

/// An area (physical pixels, relative to its monitor) and the monitor it was on.
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq)]
pub struct LastArea {
    pub mx: i32,
    pub my: i32,
    pub mw: u32,
    pub mh: u32,
    pub x: i32,
    pub y: i32,
    pub w: u32,
    pub h: u32,
}

impl LastArea {
    pub fn of(area: &Area) -> Option<LastArea> {
        let m = area.monitor;
        (!area.full).then_some(LastArea { mx: m.x, my: m.y, mw: m.w, mh: m.h, x: area.x, y: area.y, w: area.w, h: area.h })
    }

    pub fn on(&self, m: &Monitor) -> bool {
        self.mx == m.x && self.my == m.y && self.mw == m.w && self.mh == m.h
    }
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            sound: true, mic: true, clicks: true, keys: true, all_typing: false, countdown: true, fps: 30,
            open_editor: true, last_record: None, last_long: None,
            screenshot_folder: None, video_folder: None,
        }
    }
}

fn settings_path(app: &AppHandle) -> Option<PathBuf> {
    app.path().app_config_dir().ok().map(|d| d.join("settings.json"))
}

pub fn load_settings(app: &AppHandle) -> Settings {
    settings_path(app)
        .and_then(|p| std::fs::read_to_string(p).ok())
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

pub fn save_settings(app: &AppHandle, s: &Settings) {
    if let Some(p) = settings_path(app) {
        if let Some(dir) = p.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let _ = std::fs::write(p, serde_json::to_string_pretty(s).unwrap_or_default());
    }
}

// MARK: - Geometry

/// A monitor in physical pixels, with its scale factor.
#[derive(Clone, Copy, Debug)]
pub struct Monitor {
    pub x: i32,
    pub y: i32,
    pub w: u32,
    pub h: u32,
    pub scale: f64,
}

/// What to record: an area in physical pixels, relative to its monitor.
#[derive(Clone, Copy, Debug)]
pub struct Area {
    pub monitor: Monitor,
    pub x: i32,
    pub y: i32,
    pub w: u32,
    pub h: u32,
    pub full: bool,
}

impl Area {
    /// H.264 needs even sizes.
    fn even(mut self) -> Self {
        self.w = (self.w.max(2)) & !1;
        self.h = (self.h.max(2)) & !1;
        self
    }
}

// MARK: - Session

struct Segment {
    video: PathBuf,
    #[cfg(windows)]
    sys_wav: Option<PathBuf>,
    #[cfg(windows)]
    mic_wav: Option<PathBuf>,
}

struct Running {
    child: Child,
    stdin: Option<ChildStdin>,
    log: std::sync::Arc<Mutex<Vec<String>>>,
    #[cfg(windows)]
    audio: Option<winaudio::Capture>,
}

pub struct Session {
    area: Area,
    settings: Settings,
    dir: PathBuf,
    segments: Vec<Segment>,
    running: Option<Running>,
    started: Instant,
    paused_total: Duration,
    pause_began: Option<Instant>,
    variant: usize,
}

impl Session {
    pub fn paused(&self) -> bool {
        self.pause_began.is_some()
    }

    pub fn elapsed(&self) -> Duration {
        let now_paused = self.pause_began.map(|b| b.elapsed()).unwrap_or_default();
        self.started.elapsed().saturating_sub(self.paused_total + now_paused)
    }
}

#[derive(Default)]
pub struct RecState {
    pub session: Mutex<Option<Session>>,
    pub saving: AtomicBool,
    /// Segments still being finished in the background after a pause.
    pub finishing: std::sync::Arc<std::sync::atomic::AtomicUsize>,
}

/// Global flags read by the input listener thread.
static RECORDING: AtomicBool = AtomicBool::new(false);
static PAUSED: AtomicBool = AtomicBool::new(false);
static OVERLAY_CONFIG: OnceLock<Mutex<(Settings, Monitor)>> = OnceLock::new();
static APP: OnceLock<AppHandle> = OnceLock::new();

// MARK: - ffmpeg

pub fn ffmpeg_path() -> PathBuf {
    #[cfg(windows)]
    {
        if let Ok(exe) = std::env::current_exe() {
            if let Some(dir) = exe.parent() {
                let bundled = dir.join("ffmpeg.exe");
                if bundled.exists() {
                    return bundled;
                }
            }
        }
        PathBuf::from("ffmpeg.exe")
    }
    #[cfg(not(windows))]
    {
        PathBuf::from("ffmpeg")
    }
}

fn command(program: &Path) -> Command {
    #[allow(unused_mut)]
    let mut cmd = Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW: no console flash
    }
    cmd
}

/// Problems that stop recording before it starts, in plain words.
pub fn preflight() -> Result<(), String> {
    #[cfg(target_os = "linux")]
    {
        let wayland = std::env::var("XDG_SESSION_TYPE").map(|v| v == "wayland").unwrap_or(false)
            || std::env::var_os("WAYLAND_DISPLAY").is_some();
        if wayland {
            return Err("Screen recording needs an X11 session for now.\n\nLog out, pick the \"Xorg\" / \"X11\" session on the login screen, and try again. Screenshots work on Wayland.".into());
        }
    }
    preflight_ffmpeg()
}

/// Is ffmpeg available? (Needed for recording and for exporting edited videos.)
pub fn preflight_ffmpeg() -> Result<(), String> {
    let ok = command(&ffmpeg_path()).arg("-version").stdout(Stdio::null()).stderr(Stdio::null()).status();
    match ok {
        Ok(s) if s.success() => Ok(()),
        _ => {
            if cfg!(windows) {
                Err("ffmpeg is missing from the LocalShot folder. Please reinstall LocalShot.".into())
            } else {
                Err("Screen recording needs ffmpeg.\n\nInstall it with your package manager, for example:\n  sudo apt install ffmpeg".into())
            }
        }
    }
}

#[cfg(windows)]
fn dxgi_output_index(x: i32, y: i32) -> u32 {
    use windows::Win32::Graphics::Dxgi::{CreateDXGIFactory1, IDXGIFactory1};
    unsafe {
        let Ok(factory) = CreateDXGIFactory1::<IDXGIFactory1>() else { return 0 };
        let Ok(adapter) = factory.EnumAdapters1(0) else { return 0 };
        let mut i = 0;
        while let Ok(output) = adapter.EnumOutputs(i) {
            if let Ok(desc) = output.GetDesc() {
                if desc.DesktopCoordinates.left == x && desc.DesktopCoordinates.top == y {
                    return i;
                }
            }
            i += 1;
        }
    }
    0
}

/// Windows capture/encoder combinations, best first. If one can't start (no Desktop
/// Duplication over Remote Desktop, an encoder missing from the ffmpeg build…), the next
/// is tried. The bundled LGPL ffmpeg has OpenH264; Media Foundation is used if present.
#[cfg(windows)]
const WINDOWS_VARIANTS: [(&str, &str); 5] = [
    ("ddagrab", "libopenh264"),
    ("ddagrab", "h264_mf"),
    ("gdigrab", "libopenh264"),
    ("gdigrab", "h264_mf"),
    ("gdigrab", "mpeg4"),
];

#[cfg(windows)]
pub const VARIANTS: usize = WINDOWS_VARIANTS.len();
#[cfg(not(windows))]
pub const VARIANTS: usize = 1;

fn segment_args(area: &Area, s: &Settings, out: &Path, variant: usize) -> Vec<String> {
    #[cfg(not(windows))]
    let _ = variant;
    let fps = s.fps.clamp(10, 60);
    let mut a: Vec<String> = vec!["-y".into(), "-hide_banner".into(), "-loglevel".into(), "info".into(), "-nostats".into()];

    #[cfg(windows)]
    {
        let (grab, encoder) = WINDOWS_VARIANTS[variant.min(WINDOWS_VARIANTS.len() - 1)];
        if grab == "ddagrab" {
            let idx = dxgi_output_index(area.monitor.x, area.monitor.y);
            a.extend([
                "-f".into(), "lavfi".into(), "-i".into(),
                format!(
                    "ddagrab=output_idx={idx}:framerate={fps}:draw_mouse=1:offset_x={}:offset_y={}:video_size={}x{}",
                    area.x, area.y, area.w, area.h
                ),
            ]);
        } else {
            a.extend([
                "-f".into(), "gdigrab".into(), "-framerate".into(), fps.to_string(), "-draw_mouse".into(), "1".into(),
                "-offset_x".into(), (area.monitor.x + area.x).to_string(),
                "-offset_y".into(), (area.monitor.y + area.y).to_string(),
                "-video_size".into(), format!("{}x{}", area.w, area.h),
                "-i".into(), "desktop".into(),
            ]);
        }
        let download = if grab == "ddagrab" { "hwdownload,format=bgra," } else { "" };
        let pix = if encoder == "h264_mf" { "nv12" } else { "yuv420p" };
        a.extend([
            "-vf".into(), format!("{download}format={pix}"),
            "-c:v".into(), encoder.into(),
            "-b:v".into(), format!("{}", bitrate(area, fps)),
            "-g".into(), format!("{}", fps * 2),
            "-an".into(),
        ]);
    }

    #[cfg(not(windows))]
    {
        let display = std::env::var("DISPLAY").unwrap_or_else(|_| ":0".into());
        a.extend([
            "-thread_queue_size".into(), "1024".into(),
            "-f".into(), "x11grab".into(),
            "-framerate".into(), fps.to_string(),
            "-draw_mouse".into(), "1".into(),
            "-video_size".into(), format!("{}x{}", area.w, area.h),
            "-i".into(), format!("{display}+{},{}", area.monitor.x + area.x, area.monitor.y + area.y),
        ]);
        let mut audio_inputs = 0;
        if s.sound {
            a.extend(["-thread_queue_size".into(), "1024".into(), "-f".into(), "pulse".into(), "-i".into(), "@DEFAULT_MONITOR@".into()]);
            audio_inputs += 1;
        }
        if s.mic {
            a.extend(["-thread_queue_size".into(), "1024".into(), "-f".into(), "pulse".into(), "-i".into(), "default".into()]);
            audio_inputs += 1;
        }
        a.extend(["-map".into(), "0:v".into()]);
        if audio_inputs == 2 {
            a.extend([
                "-filter_complex".into(),
                "[1:a][2:a]amix=inputs=2:duration=longest:normalize=0[a]".into(),
                "-map".into(), "[a]".into(),
            ]);
        } else if audio_inputs == 1 {
            a.extend(["-map".into(), "1:a".into()]);
        }
        a.extend([
            "-c:v".into(), "libx264".into(),
            "-preset".into(), "veryfast".into(),
            "-crf".into(), "23".into(),
            "-pix_fmt".into(), "yuv420p".into(),
        ]);
        if audio_inputs > 0 {
            a.extend(["-c:a".into(), "aac".into(), "-b:a".into(), "160k".into()]);
        }
    }

    a.push(out.display().to_string());
    a
}

#[cfg(windows)]
fn bitrate(area: &Area, fps: u32) -> u64 {
    let bits = area.w as u64 * area.h as u64 * fps as u64 / 10;
    bits.clamp(4_000_000, 50_000_000)
}

/// Starts ffmpeg for one segment and waits until it is actually capturing. Tries the
/// next capture/encoder variant if one fails right away, and remembers what worked.
fn start_segment(session: &mut Session) -> Result<(), String> {
    let mut last_err = String::new();
    for variant in session.variant..VARIANTS {
        match try_start_segment(session, variant) {
            Ok(()) => {
                session.variant = variant;
                return Ok(());
            }
            Err(e) => last_err = e,
        }
    }
    Err(last_err)
}

fn try_start_segment(session: &mut Session, variant: usize) -> Result<(), String> {
    let n = session.segments.len();
    let video = session.dir.join(format!("seg{n}.mp4"));
    let args = segment_args(&session.area, &session.settings, &video, variant);
    let mut child = command(&ffmpeg_path())
        .args(&args)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("Couldn't start ffmpeg: {e}"))?;

    // Read ffmpeg's log; tell us when encoding has started.
    let log = std::sync::Arc::new(Mutex::new(Vec::<String>::new()));
    let (ready_tx, ready_rx) = mpsc::channel::<()>();
    if let Some(stderr) = child.stderr.take() {
        let log = log.clone();
        std::thread::spawn(move || {
            let mut sent = false;
            for line in BufReader::new(stderr).lines().map_while(Result::ok) {
                if !sent && (line.contains("Press [q]") || line.contains("Output #0")) {
                    let _ = ready_tx.send(());
                    sent = true;
                }
                let mut l = log.lock().unwrap();
                l.push(line);
                if l.len() > 60 {
                    l.remove(0);
                }
            }
        });
    }
    let _ = ready_rx.recv_timeout(Duration::from_secs(6));
    if let Ok(Some(status)) = child.try_wait() {
        let tail = log.lock().unwrap().join("\n");
        let _ = std::fs::remove_file(&video);
        return Err(format!("ffmpeg stopped right away ({status}).\n\n{tail}"));
    }

    #[cfg(windows)]
    let (sys_wav, mic_wav, audio) = {
        let sys = session.settings.sound.then(|| session.dir.join(format!("seg{n}-sound.wav")));
        let mic = session.settings.mic.then(|| session.dir.join(format!("seg{n}-mic.wav")));
        let cap = winaudio::Capture::start(sys.clone(), mic.clone());
        (cap.sys_ok.then_some(sys).flatten(), cap.mic_ok.then_some(mic).flatten(), Some(cap))
    };

    let stdin = child.stdin.take();
    session.running = Some(Running {
        child,
        stdin,
        log,
        #[cfg(windows)]
        audio,
    });
    session.segments.push(Segment {
        video,
        #[cfg(windows)]
        sys_wav,
        #[cfg(windows)]
        mic_wav,
    });
    Ok(())
}

/// Asks ffmpeg to finish the file ("q"), waits, and stops audio capture.
fn end_segment(session: &mut Session) {
    if let Some(run) = session.running.take() {
        finish_running(run);
    }
}

fn finish_running(mut run: Running) {
    #[cfg(windows)]
    if let Some(audio) = run.audio.take() {
        audio.stop();
    }
    if let Some(mut stdin) = run.stdin.take() {
        let _ = stdin.write_all(b"q\n");
        let _ = stdin.flush();
    }
    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        match run.child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(50)),
            _ => {
                let _ = run.child.kill();
                let _ = run.child.wait();
                break;
            }
        }
    }
    let _ = run.log; // kept for debugging if needed
}

pub(crate) fn run_ffmpeg(args: &[String]) -> Result<(), String> {
    let out = command(&ffmpeg_path())
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .output()
        .map_err(|e| e.to_string())?;
    if out.status.success() {
        Ok(())
    } else {
        let err = String::from_utf8_lossy(&out.stderr);
        let tail: Vec<&str> = err.lines().rev().take(12).collect();
        Err(tail.into_iter().rev().collect::<Vec<_>>().join("\n"))
    }
}

/// Joins files with ffmpeg's concat demuxer (no re-encoding).
fn concat(files: &[PathBuf], list: &Path, out: &Path) -> Result<(), String> {
    if files.len() == 1 {
        return std::fs::copy(&files[0], out).map(|_| ()).map_err(|e| e.to_string());
    }
    let text: String = files
        .iter()
        .map(|f| format!("file '{}'\n", f.display().to_string().replace('\'', "'\\''")))
        .collect();
    std::fs::write(list, text).map_err(|e| e.to_string())?;
    run_ffmpeg(&[
        "-y".into(), "-hide_banner".into(), "-f".into(), "concat".into(), "-safe".into(), "0".into(),
        "-i".into(), list.display().to_string(), "-c".into(), "copy".into(), out.display().to_string(),
    ])
}

/// Joins segments (and on Windows mixes in the recorded sound) into the final file.
fn finalize(session: Session, output: &Path) -> Result<(), String> {
    let videos: Vec<PathBuf> = session.segments.iter().map(|s| s.video.clone()).filter(|p| p.exists()).collect();
    if videos.is_empty() {
        return Err("Nothing was recorded.".into());
    }
    let joined = session.dir.join("video.mp4");
    concat(&videos, &session.dir.join("video.txt"), &joined)?;

    #[cfg(windows)]
    {
        let mut tracks = Vec::new();
        let sys: Vec<PathBuf> = session.segments.iter().filter_map(|s| s.sys_wav.clone()).filter(|p| p.exists()).collect();
        let mic: Vec<PathBuf> = session.segments.iter().filter_map(|s| s.mic_wav.clone()).filter(|p| p.exists()).collect();
        // Only use a source when every segment has it, so the audio stays in sync.
        if !sys.is_empty() && sys.len() == videos.len() {
            let p = session.dir.join("sound.wav");
            if concat(&sys, &session.dir.join("sound.txt"), &p).is_ok() {
                tracks.push(p);
            }
        }
        if !mic.is_empty() && mic.len() == videos.len() {
            let p = session.dir.join("mic.wav");
            if concat(&mic, &session.dir.join("mic.txt"), &p).is_ok() {
                tracks.push(p);
            }
        }
        if !tracks.is_empty() {
            let mut args: Vec<String> = vec!["-y".into(), "-hide_banner".into(), "-i".into(), joined.display().to_string()];
            for t in &tracks {
                args.extend(["-i".into(), t.display().to_string()]);
            }
            args.extend(["-map".into(), "0:v".into()]);
            if tracks.len() == 2 {
                args.extend([
                    "-filter_complex".into(),
                    "[1:a][2:a]amix=inputs=2:duration=longest:normalize=0[a]".into(),
                    "-map".into(), "[a]".into(),
                ]);
            } else {
                args.extend(["-map".into(), "1:a".into()]);
            }
            args.extend([
                "-c:v".into(), "copy".into(), "-c:a".into(), "aac".into(), "-b:a".into(), "160k".into(),
                "-shortest".into(), "-movflags".into(), "+faststart".into(), output.display().to_string(),
            ]);
            run_ffmpeg(&args)?;
            return Ok(());
        }
    }

    run_ffmpeg(&[
        "-y".into(), "-hide_banner".into(), "-i".into(), joined.display().to_string(),
        "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), output.display().to_string(),
    ])
}

// MARK: - Overlay windows: border, click/keystroke effects, control bar

fn css(v: i32, scale: f64) -> f64 {
    v as f64 / scale
}

fn helper_window(app: &AppHandle, label: &str, page: &str, scale: f64, x: i32, y: i32, w: u32, h: u32) -> Option<WebviewWindow> {
    // Size and place it when it is created: some Linux window managers ignore later
    // size changes on non-resizable windows. Then set the exact physical geometry.
    let win = WebviewWindowBuilder::new(app, label, WebviewUrl::App(page.into()))
        .title("LocalShot")
        .inner_size(w as f64 / scale, h as f64 / scale)
        .min_inner_size(1.0, 1.0)
        .max_inner_size(w as f64 / scale, h as f64 / scale)
        .position(x as f64 / scale, y as f64 / scale)
        .decorations(false)
        .transparent(true)
        .resizable(false)
        .always_on_top(true)
        .skip_taskbar(true)
        .shadow(false)
        .focused(false)
        .visible(false)
        .build()
        .ok()?;
    let _ = win.set_position(PhysicalPosition::new(x, y));
    let _ = win.set_size(PhysicalSize::new(w, h));
    let _ = win.show();
    Some(win)
}

/// Keep a window out of the recording (Windows 10 2004+).
#[cfg(windows)]
fn exclude_from_capture(win: &WebviewWindow) {
    use windows::Win32::Foundation::HWND;
    use windows::Win32::UI::WindowsAndMessaging::{SetWindowDisplayAffinity, WDA_EXCLUDEFROMCAPTURE};
    if let Ok(h) = win.hwnd() {
        unsafe {
            let _ = SetWindowDisplayAffinity(HWND(h.0 as _), WDA_EXCLUDEFROMCAPTURE);
        }
    }
}

#[cfg(not(windows))]
fn exclude_from_capture(_win: &WebviewWindow) {}

/// Transparent windows only look transparent with a compositor. Without one (some bare
/// X11 window managers) they would cover the recording in black, so skip them there.
#[cfg(target_os = "linux")]
fn transparency_works(app: &AppHandle) -> bool {
    use gtk::prelude::*;
    let probe = WebviewWindowBuilder::new(app, "rec-probe", WebviewUrl::App("border.html".into()))
        .visible(false)
        .build();
    let Ok(probe) = probe else { return false };
    let composited = probe
        .gtk_window()
        .ok()
        .and_then(|w| WidgetExt::screen(&w))
        .map(|s| s.is_composited())
        .unwrap_or(false);
    let _ = probe.close();
    composited
}

#[cfg(not(target_os = "linux"))]
fn transparency_works(_app: &AppHandle) -> bool {
    true
}

fn open_helpers(app: &AppHandle, area: &Area) {
    let m = area.monitor;
    if !transparency_works(app) {
        return; // no border/effects/control bar: use the tray menu and hotkeys
    }
    let margin = (8.0 * m.scale).round() as i32;

    // Border: drawn just outside the area so it isn't recorded. On Windows it is also
    // excluded from capture, so full-screen recordings get a border inside the edges.
    let full_inside = area.full && cfg!(windows);
    if !area.full || full_inside {
        let (bx, by, bw, bh) = if full_inside {
            (m.x, m.y, m.w, m.h)
        } else {
            (
                m.x + area.x - margin,
                m.y + area.y - margin,
                area.w + 2 * margin as u32,
                area.h + 2 * margin as u32,
            )
        };
        if let Some(w) = helper_window(app, "rec-border", if full_inside { "border.html#inside" } else { "border.html" }, m.scale, bx, by, bw, bh) {
            let _ = w.set_ignore_cursor_events(true);
            exclude_from_capture(&w);
        }
    }

    // Click ripples, keystroke pill and countdown: these ARE recorded.
    if let Some(w) = helper_window(app, "rec-fx", "fx.html", m.scale, m.x, m.y, m.w, m.h) {
        let _ = w.set_ignore_cursor_events(true);
    }

    // Control bar (timer, pause, stop).
    let bw = (230.0 * m.scale).round() as u32;
    let bh = (48.0 * m.scale).round() as u32;
    let center_x = m.x + area.x + area.w as i32 / 2 - bw as i32 / 2;
    let below = m.y + area.y + area.h as i32 + margin * 2;
    let above = m.y + area.y - margin * 2 - bh as i32;
    let pos = if cfg!(windows) {
        // Excluded from capture, so it can sit inside the area.
        Some((center_x, m.y + m.h as i32 - bh as i32 - (90.0 * m.scale) as i32))
    } else if below + bh as i32 <= m.y + m.h as i32 {
        Some((center_x, below))
    } else if above >= m.y {
        Some((center_x, above))
    } else {
        None // full screen on Linux: use the tray menu or hotkeys instead
    };
    if let Some((x, y)) = pos {
        let x = x.clamp(m.x, m.x + m.w as i32 - bw as i32);
        if let Some(w) = helper_window(app, "rec-bar", "recbar.html", m.scale, x, y, bw, bh) {
            exclude_from_capture(&w);
        }
    }
}

/// Border and control bar for a long screenshot. Both stay outside the captured area
/// (or are excluded from capture on Windows).
pub(crate) fn open_long_helpers(app: &AppHandle, area: &Area) {
    let m = area.monitor;
    if !transparency_works(app) {
        return; // Esc finishes; the end of the page finishes by itself
    }
    let margin = (8.0 * m.scale).round() as i32;
    if let Some(w) = helper_window(
        app,
        "long-border",
        "border.html#long",
        m.scale,
        m.x + area.x - margin,
        m.y + area.y - margin,
        area.w + 2 * margin as u32,
        area.h + 2 * margin as u32,
    ) {
        let _ = w.set_ignore_cursor_events(true);
        exclude_from_capture(&w);
    }
    let bw = (470.0 * m.scale).round() as u32;
    let bh = (48.0 * m.scale).round() as u32;
    let center_x = m.x + area.x + area.w as i32 / 2 - bw as i32 / 2;
    let below = m.y + area.y + area.h as i32 + margin * 2;
    let above = m.y + area.y - margin * 2 - bh as i32;
    let pos = if below + bh as i32 <= m.y + m.h as i32 {
        Some((center_x, below))
    } else if above >= m.y {
        Some((center_x, above))
    } else if cfg!(windows) {
        // Excluded from capture, so it can sit inside the area.
        Some((center_x, m.y + m.h as i32 - bh as i32 - (90.0 * m.scale) as i32))
    } else {
        None // the area fills the screen height: Esc finishes
    };
    if let Some((x, y)) = pos {
        let x = x.clamp(m.x, m.x + m.w as i32 - bw as i32);
        if let Some(w) = helper_window(app, "long-bar", "longbar.html", m.scale, x, y, bw, bh) {
            exclude_from_capture(&w);
        }
    }
}

pub(crate) fn close_long_helpers(app: &AppHandle) {
    for label in ["long-border", "long-bar"] {
        if let Some(w) = app.get_webview_window(label) {
            let _ = w.close();
        }
    }
}

fn close_helpers(app: &AppHandle) {
    for label in ["rec-border", "rec-fx", "rec-bar"] {
        if let Some(w) = app.get_webview_window(label) {
            let _ = w.close();
        }
    }
}

#[derive(Clone, Serialize)]
struct AreaCss {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
}

fn area_css(area: &Area) -> AreaCss {
    let s = area.monitor.scale;
    AreaCss { x: css(area.x, s), y: css(area.y, s), w: area.w as f64 / s, h: area.h as f64 / s }
}

// MARK: - Public API (called from commands / tray / hotkeys)

pub fn start(app: &AppHandle, area: Area) -> Result<(), String> {
    preflight()?;
    let state = app.state::<RecState>();
    if state.session.lock().unwrap().is_some() || state.saving.load(Ordering::SeqCst) {
        return Err("A recording is already running.".into());
    }
    let settings = load_settings(app);
    let area = area.even();
    let dir = std::env::temp_dir().join(format!("localshot-rec-{}", chrono::Local::now().format("%Y%m%d-%H%M%S")));
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;

    let _ = OVERLAY_CONFIG.set(Mutex::new((settings.clone(), area.monitor)));
    if let Some(cfg) = OVERLAY_CONFIG.get() {
        *cfg.lock().unwrap() = (settings.clone(), area.monitor);
    }

    // Windows must be created on the main thread.
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || open_helpers(&handle, &area));

    let app2 = app.clone();
    std::thread::spawn(move || {
        // Let the helper pages load, then count down in the middle of the area.
        std::thread::sleep(Duration::from_millis(400));
        let _ = app2.emit_to("rec-fx", "fx-area", area_css(&area));
        let _ = app2.emit_to("rec-border", "fx-area", area_css(&area));
        if settings.countdown {
            for n in [3, 2, 1] {
                let _ = app2.emit_to("rec-fx", "fx-countdown", n);
                std::thread::sleep(Duration::from_secs(1));
            }
            let _ = app2.emit_to("rec-fx", "fx-countdown", 0);
            std::thread::sleep(Duration::from_millis(150));
        }

        let mut session = Session {
            area,
            settings,
            dir,
            segments: Vec::new(),
            running: None,
            started: Instant::now(),
            paused_total: Duration::ZERO,
            pause_began: None,
            variant: 0,
        };
        if let Err(e) = start_segment(&mut session) {
            close_helpers(&app2);
            crate::show_error(&app2, "Couldn't start recording", &e);
            return;
        }
        session.started = Instant::now();
        *app2.state::<RecState>().session.lock().unwrap() = Some(session);
        RECORDING.store(true, Ordering::SeqCst);
        PAUSED.store(false, Ordering::SeqCst);
        crate::recording_changed(&app2);
        tick(app2);
    });
    Ok(())
}

/// Sends the timer to the control bar and tray twice a second while recording.
fn tick(app: AppHandle) {
    std::thread::spawn(move || loop {
        let info = {
            let state = app.state::<RecState>();
            let guard = state.session.lock().unwrap();
            match guard.as_ref() {
                Some(s) => Some((s.elapsed().as_secs(), s.paused())),
                None => None,
            }
        };
        let Some((secs, paused)) = info else { break };
        let _ = app.emit_to("rec-bar", "rec-state", serde_json::json!({ "secs": secs, "paused": paused }));
        let _ = app.emit_to("rec-border", "rec-state", serde_json::json!({ "secs": secs, "paused": paused }));
        crate::update_tray_timer(&app, secs, paused);
        std::thread::sleep(Duration::from_millis(500));
    });
}

pub fn is_recording(app: &AppHandle) -> bool {
    app.state::<RecState>().session.lock().unwrap().is_some()
}

pub fn is_paused(app: &AppHandle) -> bool {
    app.state::<RecState>().session.lock().unwrap().as_ref().map(|s| s.paused()).unwrap_or(false)
}

pub fn toggle_pause(app: &AppHandle) {
    let state = app.state::<RecState>();
    let mut guard = state.session.lock().unwrap();
    let Some(session) = guard.as_mut() else { return };
    if let Some(began) = session.pause_began.take() {
        session.paused_total += began.elapsed();
        if let Err(e) = start_segment(session) {
            drop(guard);
            crate::show_error(app, "Couldn't resume recording", &e);
            return;
        }
        PAUSED.store(false, Ordering::SeqCst);
    } else {
        // Show "paused" right away; let ffmpeg finish the segment in the background.
        let run = session.running.take();
        session.pause_began = Some(Instant::now());
        PAUSED.store(true, Ordering::SeqCst);
        drop(guard);
        crate::recording_changed(app);
        if let Some(run) = run {
            let pending = state.finishing.clone();
            pending.fetch_add(1, Ordering::SeqCst);
            std::thread::spawn(move || {
                finish_running(run);
                pending.fetch_sub(1, Ordering::SeqCst);
            });
        }
        return;
    }
    drop(guard);
    crate::recording_changed(app);
}

pub fn stop(app: &AppHandle) {
    let state = app.state::<RecState>();
    let Some(mut session) = state.session.lock().unwrap().take() else { return };
    RECORDING.store(false, Ordering::SeqCst);
    PAUSED.store(false, Ordering::SeqCst);
    state.saving.store(true, Ordering::SeqCst);
    close_helpers(app);
    crate::recording_changed(app);

    let app = app.clone();
    let pending = state.finishing.clone();
    std::thread::spawn(move || {
        end_segment(&mut session);
        // A segment ended by a pause may still be closing its file.
        let deadline = Instant::now() + Duration::from_secs(20);
        while pending.load(Ordering::SeqCst) > 0 && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(50));
        }
        let dir = crate::videos_dir();
        let _ = std::fs::create_dir_all(&dir);
        let output = dir.join(chrono::Local::now().format("Recording %Y-%m-%d at %H.%M.%S.mp4").to_string());
        let temp = session.dir.clone();
        let result = finalize(session, &output);
        let _ = std::fs::remove_dir_all(&temp);
        app.state::<RecState>().saving.store(false, Ordering::SeqCst);
        crate::recording_changed(&app);
        match result {
            Ok(()) => crate::recording_saved(&app, &output),
            Err(e) => crate::show_error(&app, "Couldn't save the recording", &e),
        }
    });
}

// MARK: - Global mouse/keyboard listener for click and keystroke effects

pub fn start_input_listener(app: &AppHandle) {
    let _ = APP.set(app.clone());
    #[cfg(target_os = "linux")]
    if std::env::var("XDG_SESSION_TYPE").map(|v| v == "wayland").unwrap_or(false) {
        return; // global input isn't available on Wayland
    }
    let app = app.clone();
    std::thread::spawn(move || {
        let mut mouse = (0.0f64, 0.0f64);
        let mut mods = Mods::default();
        let _ = rdev::listen(move |event| {
            use rdev::EventType::*;
            crate::longshot::on_event(&app, &event.event_type);
            match event.event_type {
                MouseMove { x, y } => mouse = (x, y),
                KeyPress(k) => {
                    if mods.update(k, true) {
                        return;
                    }
                    if RECORDING.load(Ordering::Relaxed) && !PAUSED.load(Ordering::Relaxed) {
                        on_key(k, &mods);
                    }
                }
                KeyRelease(k) => {
                    mods.update(k, false);
                }
                ButtonPress(b) => {
                    if RECORDING.load(Ordering::Relaxed) && !PAUSED.load(Ordering::Relaxed) {
                        let right = matches!(b, rdev::Button::Right);
                        if matches!(b, rdev::Button::Left | rdev::Button::Right) {
                            on_click(mouse, right);
                        }
                    }
                }
                _ => {}
            }
        });
    });
}

#[derive(Default)]
struct Mods {
    ctrl: bool,
    alt: bool,
    shift: bool,
    meta: bool,
}

impl Mods {
    /// Returns true if `k` is a modifier key.
    fn update(&mut self, k: rdev::Key, down: bool) -> bool {
        use rdev::Key::*;
        match k {
            ControlLeft | ControlRight => self.ctrl = down,
            Alt | AltGr => self.alt = down,
            ShiftLeft | ShiftRight => self.shift = down,
            MetaLeft | MetaRight => self.meta = down,
            _ => return false,
        }
        true
    }
}

fn config() -> Option<(Settings, Monitor)> {
    OVERLAY_CONFIG.get().map(|c| c.lock().unwrap().clone())
}

fn on_click(pos: (f64, f64), right: bool) {
    let (Some(app), Some((settings, m))) = (APP.get(), config()) else { return };
    if !settings.clicks {
        return;
    }
    // rdev reports physical pixels; the effects window uses CSS pixels of its monitor.
    let x = (pos.0 - m.x as f64) / m.scale;
    let y = (pos.1 - m.y as f64) / m.scale;
    if x < 0.0 || y < 0.0 || x > m.w as f64 / m.scale || y > m.h as f64 / m.scale {
        return;
    }
    let _ = app.emit_to("rec-fx", "fx-click", serde_json::json!({ "x": x, "y": y, "right": right }));
}

fn key_name(k: rdev::Key) -> (String, bool) {
    use rdev::Key::*;
    // (label, is a "special" key that is shown even without modifiers)
    let special = |s: &str| (s.to_string(), true);
    match k {
        Return | KpReturn => special("↩ Enter"),
        Escape => special("Esc"),
        Tab => special("⇥ Tab"),
        Backspace => ("⌫".into(), false),
        Delete => special("Del"),
        Space => ("Space".into(), false),
        UpArrow => special("↑"),
        DownArrow => special("↓"),
        LeftArrow => special("←"),
        RightArrow => special("→"),
        Home => special("Home"),
        End => special("End"),
        PageUp => special("Page Up"),
        PageDown => special("Page Down"),
        F1 => special("F1"), F2 => special("F2"), F3 => special("F3"), F4 => special("F4"),
        F5 => special("F5"), F6 => special("F6"), F7 => special("F7"), F8 => special("F8"),
        F9 => special("F9"), F10 => special("F10"), F11 => special("F11"), F12 => special("F12"),
        other => {
            let name = format!("{other:?}");
            let label = if let Some(rest) = name.strip_prefix("Key") {
                rest.to_string()
            } else if let Some(rest) = name.strip_prefix("Num") {
                rest.to_string()
            } else if let Some(rest) = name.strip_prefix("Kp") {
                rest.to_string()
            } else {
                match other {
                    Minus => "-".into(), Equal => "=".into(), LeftBracket => "[".into(), RightBracket => "]".into(),
                    SemiColon => ";".into(), Quote => "'".into(), Comma => ",".into(), Dot => ".".into(),
                    Slash => "/".into(), BackSlash => "\\".into(), BackQuote => "`".into(),
                    _ => name,
                }
            };
            (label, false)
        }
    }
}

fn on_key(k: rdev::Key, mods: &Mods) {
    let (Some(app), Some((settings, _))) = (APP.get(), config()) else { return };
    if !settings.keys {
        return;
    }
    // Don't show LocalShot's own hotkeys (Ctrl+Shift+2, Ctrl+Shift+Alt+2 / P).
    if mods.ctrl && mods.shift && !mods.meta && (matches!(k, rdev::Key::Num2) || (mods.alt && matches!(k, rdev::Key::KeyP | rdev::Key::KeyL))) {
        return;
    }
    let (label, special) = key_name(k);
    let shortcut = mods.ctrl || mods.alt || mods.meta;
    if !shortcut && !special && !settings.all_typing {
        return; // plain typing stays private unless "Show all typing" is on
    }
    let mut parts: Vec<&str> = Vec::new();
    if mods.ctrl { parts.push("Ctrl"); }
    if mods.alt { parts.push("Alt"); }
    if mods.shift && (shortcut || special) { parts.push("Shift"); }
    if mods.meta { parts.push(if cfg!(windows) { "Win" } else { "Super" }); }
    let text = if parts.is_empty() { label } else { format!("{} + {}", parts.join(" + "), label) };
    let typing = !shortcut && !special;
    let _ = app.emit_to("rec-fx", "fx-key", serde_json::json!({ "text": text, "typing": typing }));
}

// MARK: - Windows audio (computer sound via WASAPI loopback + microphone)

#[cfg(windows)]
mod winaudio {
    use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
    use std::path::PathBuf;
    use std::sync::{mpsc, Arc, Mutex};

    type Writer = Arc<Mutex<Option<hound::WavWriter<std::io::BufWriter<std::fs::File>>>>>;

    pub struct Capture {
        stop_tx: mpsc::Sender<()>,
        done_rx: mpsc::Receiver<()>,
        pub sys_ok: bool,
        pub mic_ok: bool,
    }

    impl Capture {
        /// Streams are created and owned by a dedicated thread (they aren't Send).
        pub fn start(sys: Option<PathBuf>, mic: Option<PathBuf>) -> Capture {
            let (stop_tx, stop_rx) = mpsc::channel::<()>();
            let (done_tx, done_rx) = mpsc::channel::<()>();
            let (ok_tx, ok_rx) = mpsc::channel::<(bool, bool)>();
            std::thread::spawn(move || {
                let host = cpal::default_host();
                let mut streams = Vec::new();
                let mut writers: Vec<Writer> = Vec::new();
                let mut sys_ok = false;
                let mut mic_ok = false;
                if let (Some(path), Some(dev)) = (sys, host.default_output_device()) {
                    // An input stream on an output device = loopback of what the computer plays.
                    if let Ok(cfg) = dev.default_output_config() {
                        if let Some((s, w)) = record(&dev, cfg, &path) {
                            streams.push(s);
                            writers.push(w);
                            sys_ok = true;
                        }
                    }
                }
                if let (Some(path), Some(dev)) = (mic, host.default_input_device()) {
                    if let Ok(cfg) = dev.default_input_config() {
                        if let Some((s, w)) = record(&dev, cfg, &path) {
                            streams.push(s);
                            writers.push(w);
                            mic_ok = true;
                        }
                    }
                }
                let _ = ok_tx.send((sys_ok, mic_ok));
                let _ = stop_rx.recv();
                drop(streams);
                for w in writers {
                    if let Some(w) = w.lock().unwrap().take() {
                        let _ = w.finalize();
                    }
                }
                let _ = done_tx.send(());
            });
            let (sys_ok, mic_ok) = ok_rx.recv().unwrap_or((false, false));
            Capture { stop_tx, done_rx, sys_ok, mic_ok }
        }

        pub fn stop(self) {
            let _ = self.stop_tx.send(());
            let _ = self.done_rx.recv_timeout(std::time::Duration::from_secs(5));
        }
    }

    fn record(dev: &cpal::Device, cfg: cpal::SupportedStreamConfig, path: &PathBuf) -> Option<(cpal::Stream, Writer)> {
        let float = cfg.sample_format() == cpal::SampleFormat::F32;
        let spec = hound::WavSpec {
            channels: cfg.channels(),
            sample_rate: cfg.sample_rate().0,
            bits_per_sample: if float { 32 } else { 16 },
            sample_format: if float { hound::SampleFormat::Float } else { hound::SampleFormat::Int },
        };
        let writer: Writer = Arc::new(Mutex::new(Some(hound::WavWriter::create(path, spec).ok()?)));
        let w = writer.clone();
        let err = |e| eprintln!("audio stream error: {e}");
        let config: cpal::StreamConfig = cfg.clone().into();
        let stream = match cfg.sample_format() {
            cpal::SampleFormat::F32 => dev.build_input_stream(
                &config,
                move |data: &[f32], _: &cpal::InputCallbackInfo| {
                    if let Ok(mut g) = w.lock() {
                        if let Some(w) = g.as_mut() {
                            for &s in data {
                                let _ = w.write_sample(s);
                            }
                        }
                    }
                },
                err,
                None,
            ),
            cpal::SampleFormat::I16 => dev.build_input_stream(
                &config,
                move |data: &[i16], _: &cpal::InputCallbackInfo| {
                    if let Ok(mut g) = w.lock() {
                        if let Some(w) = g.as_mut() {
                            for &s in data {
                                let _ = w.write_sample(s);
                            }
                        }
                    }
                },
                err,
                None,
            ),
            _ => return None,
        }
        .ok()?;
        stream.play().ok()?;
        Some((stream, writer))
    }
}
