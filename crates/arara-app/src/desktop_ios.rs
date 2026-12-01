//! iOS stand-ins for the Linux desktop integration in `desktop.rs`.
//! Same API, so the bridge doesn't need to know.
//!
//! - "MPRIS" becomes the iOS lock screen / Control Center player
//!   (MPNowPlayingInfoCenter + MPRemoteCommandCenter), implemented in
//!   Objective-C++ in packaging/ios/nowplaying.mm.
//! - Light/dark comes from UIKit (UITraitCollection).
//! - No portals: QML falls back to Qt's own (native) file dialogs.

use std::ffi::{c_char, CString};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Mutex, OnceLock};

#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Command {
    Play,
    Pause,
    PlayPause,
    Stop,
    Next,
    Previous,
    Seek(i64),
    SetPosition(i64),
    SetRate(i64),
    Raise,
    Quit,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct TrackMeta {
    pub id: i64,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub art_url: String,
    pub length_us: i64,
}

extern "C" {
    fn arara_ios_nowplaying_start(cb: extern "C" fn(cmd: i32, arg: i64));
    fn arara_ios_nowplaying_update(
        status: i32,
        title: *const c_char,
        artist: *const c_char,
        album: *const c_char,
        art_path: *const c_char,
        length_us: i64,
        position_us: i64,
        rate: f64,
        can_next: i32,
        can_prev: i32,
    );
    fn arara_ios_nowplaying_position(position_us: i64, rate: f64);
    fn arara_ios_prefers_dark() -> i32;
}

/// Nothing to hold on iOS: with background audio (UIBackgroundModes) music
/// keeps playing with the screen locked, and keeping the screen on would
/// only drain the battery.
pub struct Inhibitor;

impl Inhibitor {
    pub fn start(_reason: &str) -> Option<Self> {
        Some(Inhibitor)
    }
}

type Handler = Box<dyn Fn(Command) + Send + Sync>;
static HANDLER: OnceLock<Handler> = OnceLock::new();

extern "C" fn on_remote_command(cmd: i32, arg: i64) {
    let c = match cmd {
        0 => Command::Play,
        1 => Command::Pause,
        2 => Command::PlayPause,
        3 => Command::Stop,
        4 => Command::Next,
        5 => Command::Previous,
        6 => Command::Seek(arg),
        7 => Command::SetPosition(arg),
        _ => return,
    };
    if let Some(h) = HANDLER.get() {
        h(c);
    }
}

fn cstr(s: &str) -> CString {
    CString::new(s.replace('\0', "")).unwrap_or_default()
}

/// The lock screen player. Keeps the last state so position/rate updates can
/// be sent without the whole track again.
pub struct Mpris {
    position: AtomicI64,
    state: Mutex<(i32, f64)>,
}

impl Mpris {
    pub fn start(handler: impl Fn(Command) + Send + Sync + 'static) -> Result<Self, String> {
        if HANDLER.set(Box::new(handler)).is_err() {
            return Err("já iniciado".into());
        }
        unsafe { arara_ios_nowplaying_start(on_remote_command) };
        Ok(Mpris { position: AtomicI64::new(0), state: Mutex::new((0, 1.0)) })
    }

    pub fn update(&self, status: &str, meta: Option<TrackMeta>, can_next: bool, can_prev: bool, _volume: f64) {
        let code = match status {
            "Playing" => 1,
            "Paused" => 2,
            _ => 0,
        };
        let rate = {
            let mut st = self.state.lock().unwrap();
            st.0 = code;
            st.1
        };
        let m = meta.unwrap_or_default();
        // Only local cover files (the cover cache); http covers are skipped.
        let art = if m.art_url.starts_with("http") { String::new() } else { arara_core::remote::url_to_path(&m.art_url) };
        let (t, a, al, p) = (cstr(&m.title), cstr(&m.artist), cstr(&m.album), cstr(&art));
        unsafe {
            arara_ios_nowplaying_update(
                code,
                t.as_ptr(),
                a.as_ptr(),
                al.as_ptr(),
                p.as_ptr(),
                m.length_us,
                self.position.load(Ordering::Relaxed),
                if code == 1 { rate } else { 0.0 },
                can_next as i32,
                can_prev as i32,
            )
        };
    }

    pub fn lyric_line(&self, _line: &str, _next: &str, _title: &str, _artist: &str) {}

    pub fn set_position(&self, us: i64) {
        self.position.store(us, Ordering::Relaxed);
    }

    pub fn set_rate(&self, rate: f64) {
        let playing = {
            let mut st = self.state.lock().unwrap();
            st.1 = rate;
            st.0 == 1
        };
        if playing {
            unsafe { arara_ios_nowplaying_position(self.position.load(Ordering::Relaxed), rate) };
        }
    }

    /// A jump: the lock screen extrapolates the position by itself while
    /// playing, so it only needs to hear about seeks.
    pub fn seeked(&self, us: i64) {
        self.set_position(us);
        let (code, rate) = *self.state.lock().unwrap();
        unsafe { arara_ios_nowplaying_position(us, if code == 1 { rate } else { 0.0 }) };
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct Appearance {
    pub dark: Option<bool>,
    pub accent: Option<(f64, f64, f64)>,
}

impl Appearance {
    pub fn accent_hex(&self) -> Option<String> {
        self.accent.map(|(r, g, b)| {
            let c = |x: f64| (x.clamp(0.0, 1.0) * 255.0).round() as u8;
            format!("#{:02x}{:02x}{:02x}", c(r), c(g), c(b))
        })
    }
}

/// Light/dark from iOS (Settings › Display & Brightness).
pub fn ios_prefers_dark() -> bool {
    unsafe { arara_ios_prefers_dark() == 1 }
}

#[allow(dead_code)]
pub fn read_appearance() -> Appearance {
    Appearance { dark: Some(ios_prefers_dark()), accent: None }
}

pub fn watch_appearance(_on_change: impl Fn(Appearance) + Send + 'static) {}

/// No portal on iOS: the QML side falls back to Qt's own (native) dialog.
pub fn portal_pick(_title: &str, _directory: bool, _filters: &[(&str, &[&str])]) -> Result<Option<String>, String> {
    Err("sem portal no iOS".into())
}

/// iOS has no file manager to open from an app; the Files app shows the
/// Arara Music folder by itself.
pub fn show_in_folder(_path: &str) -> bool {
    false
}
