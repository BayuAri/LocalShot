//! Video editor backend: opens editor windows and exports the edited video with ffmpeg.
//!
//! The editor page sends every annotation as a pre-rendered transparent PNG (shapes,
//! text and spotlight) or as a rectangle to blur, each with its own time range and an
//! optional fade. They are layered onto the trimmed video with ffmpeg `overlay` filters.

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Mutex, OnceLock};

use base64::Engine;
use serde::Deserialize;
use tauri::{AppHandle, WebviewUrl, WebviewWindowBuilder};

static NEXT_EDITOR: AtomicUsize = AtomicUsize::new(0);

// MARK: - Local media server
//
// Web views can't reliably stream video from a custom protocol (WebKitGTK on Linux
// can't at all), so the editor plays the file from a tiny HTTP server bound to
// 127.0.0.1 only. Each file gets an unguessable token; nothing else is served.

struct Media {
    port: u16,
    files: Mutex<HashMap<String, PathBuf>>,
}

static MEDIA: OnceLock<Option<Media>> = OnceLock::new();

fn media() -> Option<&'static Media> {
    MEDIA
        .get_or_init(|| {
            let listener = TcpListener::bind("127.0.0.1:0").ok()?;
            let port = listener.local_addr().ok()?.port();
            std::thread::spawn(move || {
                for stream in listener.incoming().flatten() {
                    std::thread::spawn(move || {
                        let _ = serve(stream);
                    });
                }
            });
            Some(Media { port, files: Mutex::new(HashMap::new()) })
        })
        .as_ref()
}

fn token() -> String {
    use std::hash::{BuildHasher, Hasher};
    let mut out = String::new();
    for _ in 0..2 {
        let mut h = std::collections::hash_map::RandomState::new().build_hasher();
        h.write_u128(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0));
        out.push_str(&format!("{:016x}", h.finish()));
    }
    out
}

/// A loopback URL the editor's <video> can stream `path` from.
fn media_url(path: &Path) -> Option<String> {
    let m = media()?;
    let t = token();
    m.files.lock().unwrap().insert(t.clone(), path.to_path_buf());
    let ext = path.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_else(|| "mp4".into());
    Some(format!("http://127.0.0.1:{}/{t}/video.{ext}", m.port))
}

fn content_type(path: &Path) -> &'static str {
    match path.extension().map(|e| e.to_string_lossy().to_lowercase()).as_deref() {
        Some("mov") => "video/quicktime",
        Some("webm") => "video/webm",
        Some("mkv") => "video/x-matroska",
        _ => "video/mp4",
    }
}

fn serve(mut stream: TcpStream) -> std::io::Result<()> {
    let mut reader = BufReader::new(stream.try_clone()?);
    let mut first = String::new();
    reader.read_line(&mut first)?;
    let mut range: Option<(u64, Option<u64>)> = None;
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line)? == 0 || line == "\r\n" || line == "\n" {
            break;
        }
        let lower = line.to_ascii_lowercase();
        if let Some(v) = lower.strip_prefix("range:") {
            if let Some(spec) = v.trim().strip_prefix("bytes=") {
                let mut parts = spec.splitn(2, '-');
                let a = parts.next().and_then(|s| s.trim().parse::<u64>().ok());
                let b = parts.next().and_then(|s| s.trim().parse::<u64>().ok());
                if let Some(a) = a {
                    range = Some((a, b));
                }
            }
        }
    }
    let mut parts = first.split_whitespace();
    let method = parts.next().unwrap_or("");
    let target = parts.next().unwrap_or("");
    let tok = target.trim_start_matches('/').split('/').next().unwrap_or("");
    let path = media().and_then(|m| m.files.lock().unwrap().get(tok).cloned());
    let Some(path) = path else {
        return stream.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    };
    let mut file = std::fs::File::open(&path)?;
    let len = file.metadata()?.len();
    let (status, start, end) = match range {
        Some((a, b)) if a < len => ("206 Partial Content", a, b.unwrap_or(len - 1).min(len - 1)),
        Some(_) => {
            return stream.write_all(format!("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{len}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").as_bytes());
        }
        None => ("200 OK", 0, len.saturating_sub(1)),
    };
    let count = if len == 0 { 0 } else { end - start + 1 };
    let mut head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {}\r\nAccept-Ranges: bytes\r\nContent-Length: {count}\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\nConnection: close\r\n",
        content_type(&path)
    );
    if status.starts_with("206") {
        head.push_str(&format!("Content-Range: bytes {start}-{end}/{len}\r\n"));
    }
    head.push_str("\r\n");
    stream.write_all(head.as_bytes())?;
    if method == "HEAD" || count == 0 {
        return Ok(());
    }
    file.seek(SeekFrom::Start(start))?;
    std::io::copy(&mut file.take(count), &mut stream)?;
    Ok(())
}

// MARK: - Windows

/// Opens a new editor window for `path`. `fresh`: a recording that was just made, which
/// the editor offers to discard.
pub fn open(app: &AppHandle, path: &Path, fresh: bool) {
    let n = NEXT_EDITOR.fetch_add(1, Ordering::SeqCst);
    let url = media_url(path).unwrap_or_default();
    let encoded = format!(
        "path={}&url={}{}",
        url_encode(&path.display().to_string()),
        url_encode(&url),
        if fresh { "&fresh=1" } else { "" }
    );
    let name = path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    let app = app.clone();
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || {
        let built = WebviewWindowBuilder::new(&handle, format!("editor-{n}"), WebviewUrl::App(format!("editor.html#{encoded}").into()))
            .title(format!("Edit — {name}"))
            .inner_size(1180.0, 820.0)
            .min_inner_size(860.0, 600.0)
            .resizable(true)
            .center()
            .build();
        if let Ok(w) = built {
            let _ = w.set_focus();
        }
    });
}

fn url_encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'/' => out.push(b as char),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

#[derive(Deserialize)]
pub struct ExportItem {
    /// "image" (pre-rendered PNG) or "blur"
    kind: String,
    x: i64,
    y: i64,
    w: i64,
    h: i64,
    start: f64,
    end: f64,
    fade: bool,
    /// base64 PNG for "image" items
    png: Option<String>,
}

fn output_path(source: &Path) -> PathBuf {
    let mut dir = source.parent().map(Path::to_path_buf).unwrap_or_else(crate::videos_dir);
    let writable = std::fs::metadata(&dir).map(|m| !m.permissions().readonly()).unwrap_or(false);
    if !writable {
        dir = crate::videos_dir();
        let _ = std::fs::create_dir_all(&dir);
    }
    let stem = source.file_stem().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "Video".into());
    let mut out = dir.join(format!("{stem} (edited).mp4"));
    let mut n = 2;
    while out.exists() {
        out = dir.join(format!("{stem} (edited {n}).mp4"));
        n += 1;
    }
    out
}

fn fade_filter(fade: bool, s: f64, e: f64) -> String {
    if !fade {
        return String::new();
    }
    let d = (0.35f64).min((e - s) / 3.0).max(0.01);
    format!(",fade=t=in:st={s:.3}:d={d:.3}:alpha=1,fade=t=out:st={:.3}:d={d:.3}:alpha=1", e - d)
}

fn even(v: i64) -> i64 {
    v & !1
}

/// Encoders to try, best first.
fn encoders() -> Vec<Vec<String>> {
    let v = |a: &[&str]| a.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    if cfg!(windows) {
        vec![
            v(&["-c:v", "libopenh264", "-b:v", "10M", "-pix_fmt", "yuv420p"]),
            v(&["-c:v", "h264_mf", "-b:v", "10M", "-pix_fmt", "nv12"]),
            v(&["-c:v", "mpeg4", "-q:v", "3", "-pix_fmt", "yuv420p"]),
        ]
    } else {
        vec![
            v(&["-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-pix_fmt", "yuv420p"]),
            v(&["-c:v", "libopenh264", "-b:v", "10M", "-pix_fmt", "yuv420p"]),
            v(&["-c:v", "mpeg4", "-q:v", "3", "-pix_fmt", "yuv420p"]),
        ]
    }
}

/// Renders the trimmed video with every annotation and returns the new file's path.
pub fn export(source: &Path, start: f64, end: f64, items: Vec<ExportItem>) -> Result<PathBuf, String> {
    crate::recorder::preflight_ffmpeg()?;
    let duration = (end - start).max(0.1);
    let tmp = std::env::temp_dir().join(format!("localshot-edit-{}", chrono::Local::now().format("%Y%m%d-%H%M%S%3f")));
    std::fs::create_dir_all(&tmp).map_err(|e| e.to_string())?;
    let out = output_path(source);

    let mut inputs: Vec<String> = vec![
        "-y".into(), "-hide_banner".into(),
        "-ss".into(), format!("{start:.3}"), "-to".into(), format!("{end:.3}"),
        "-i".into(), source.display().to_string(),
    ];
    let mut chains: Vec<String> = Vec::new();
    let mut cur = "[0:v]".to_string();
    let mut next_input = 1;

    for (i, it) in items.iter().enumerate() {
        // Times relative to the trimmed video.
        let s = (it.start - start).max(0.0);
        let e = (it.end - start).min(duration);
        if e - s < 0.05 || it.w < 2 || it.h < 2 {
            continue;
        }
        let enable = format!("enable='between(t,{s:.3},{e:.3})'");
        match it.kind.as_str() {
            "blur" => {
                let (x, y, w, h) = (even(it.x.max(0)), even(it.y.max(0)), even(it.w), even(it.h));
                if w < 4 || h < 4 {
                    continue;
                }
                let r = (w.min(h) / 4 - 1).clamp(1, 24);
                chains.push(format!("{cur}split[b{i}a][b{i}b]"));
                chains.push(format!(
                    "[b{i}b]crop={w}:{h}:{x}:{y},boxblur={r}:3,format=yuva420p{}[b{i}c]",
                    fade_filter(it.fade, s, e)
                ));
                chains.push(format!("[b{i}a][b{i}c]overlay={x}:{y}:{enable}[v{i}]"));
            }
            _ => {
                let Some(png) = it.png.as_ref() else { continue };
                let bytes = base64::engine::general_purpose::STANDARD.decode(png).map_err(|e| e.to_string())?;
                let file = tmp.join(format!("a{i}.png"));
                std::fs::write(&file, bytes).map_err(|e| e.to_string())?;
                inputs.extend([
                    "-loop".into(), "1".into(), "-framerate".into(), "30".into(),
                    "-t".into(), format!("{duration:.3}"), "-i".into(), file.display().to_string(),
                ]);
                chains.push(format!("[{next_input}:v]format=rgba{}[o{i}]", fade_filter(it.fade, s, e)));
                chains.push(format!("{cur}[o{i}]overlay={}:{}:{enable}[v{i}]", it.x, it.y));
                next_input += 1;
            }
        }
        cur = format!("[v{i}]");
    }

    let mut last_err = String::new();
    for enc in encoders() {
        let mut args = inputs.clone();
        if chains.is_empty() {
            args.extend(["-map".into(), "0:v".into()]);
        } else {
            args.extend(["-filter_complex".into(), chains.join(";"), "-map".into(), cur.clone()]);
        }
        args.extend(["-map".into(), "0:a?".into()]);
        args.extend(enc);
        args.extend([
            "-c:a".into(), "aac".into(), "-b:a".into(), "160k".into(),
            "-shortest".into(), "-movflags".into(), "+faststart".into(), out.display().to_string(),
        ]);
        match crate::recorder::run_ffmpeg(&args) {
            Ok(()) => {
                let _ = std::fs::remove_dir_all(&tmp);
                return Ok(out);
            }
            Err(e) => last_err = e,
        }
    }
    let _ = std::fs::remove_dir_all(&tmp);
    let _ = std::fs::remove_file(&out);
    Err(last_err)
}
