//! The phone's Music app library (iPhone/iPad), read by
//! packaging/ios/musiclibrary.mm. On other systems there is none and every
//! call says so. The songs are kept by arara_core::devicelib.

/// Permission to read the Music app library.
#[allow(dead_code)] // only Unsupported off iOS
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Access {
    /// Not an iPhone/iPad.
    Unsupported,
    /// iOS hasn't asked the user yet.
    NotAsked,
    Denied,
    /// Parental controls (Screen Time) don't allow it.
    Restricted,
    Granted,
}

impl Access {
    pub fn as_str(self) -> &'static str {
        match self {
            Access::Unsupported => "unsupported",
            Access::NotAsked => "ask",
            Access::Denied => "denied",
            Access::Restricted => "restricted",
            Access::Granted => "ok",
        }
    }
}

#[cfg(target_os = "ios")]
mod imp {
    use super::Access;
    use std::ffi::{c_char, c_void, CStr, CString};
    use std::sync::{Mutex, OnceLock};

    extern "C" {
        fn arara_ios_music_auth() -> i32;
        fn arara_ios_music_request(done: extern "C" fn(i32));
        fn arara_ios_music_listing() -> *mut c_char;
        fn arara_ios_music_modified() -> f64;
        fn arara_ios_music_artwork(album_id: *const c_char, len: *mut usize) -> *mut u8;
        fn arara_ios_music_watch(changed: extern "C" fn());
        fn arara_ios_free(p: *mut c_void);
    }

    fn access_of(code: i32) -> Access {
        match code {
            3 => Access::Granted,
            2 => Access::Restricted,
            1 => Access::Denied,
            _ => Access::NotAsked,
        }
    }

    pub fn access() -> Access {
        access_of(unsafe { arara_ios_music_auth() })
    }

    type Done = Box<dyn FnOnce(Access) + Send>;
    static PENDING: Mutex<Vec<Done>> = Mutex::new(Vec::new());

    extern "C" fn on_answer(code: i32) {
        let waiting: Vec<Done> = std::mem::take(&mut *PENDING.lock().unwrap_or_else(|e| e.into_inner()));
        for f in waiting {
            f(access_of(code));
        }
    }

    pub fn request(done: impl FnOnce(Access) + Send + 'static) {
        PENDING.lock().unwrap_or_else(|e| e.into_inner()).push(Box::new(done));
        unsafe { arara_ios_music_request(on_answer) };
    }

    pub fn listing() -> Option<String> {
        unsafe {
            let p = arara_ios_music_listing();
            if p.is_null() {
                return None;
            }
            let s = CStr::from_ptr(p).to_string_lossy().into_owned();
            arara_ios_free(p as *mut c_void);
            Some(s)
        }
    }

    pub fn modified() -> f64 {
        unsafe { arara_ios_music_modified() }
    }

    pub fn artwork(album_id: &str) -> Option<Vec<u8>> {
        let id = CString::new(album_id).ok()?;
        unsafe {
            let mut len = 0usize;
            let p = arara_ios_music_artwork(id.as_ptr(), &mut len);
            if p.is_null() {
                return None;
            }
            let v = std::slice::from_raw_parts(p, len).to_vec();
            arara_ios_free(p as *mut c_void);
            Some(v)
        }
    }

    static CHANGED: OnceLock<Box<dyn Fn() + Send + Sync>> = OnceLock::new();

    extern "C" fn on_changed() {
        if let Some(f) = CHANGED.get() {
            f();
        }
    }

    pub fn watch(changed: impl Fn() + Send + Sync + 'static) {
        if CHANGED.set(Box::new(changed)).is_ok() {
            unsafe { arara_ios_music_watch(on_changed) };
        }
    }
}

#[cfg(not(target_os = "ios"))]
mod imp {
    use super::Access;

    pub fn access() -> Access {
        Access::Unsupported
    }
    pub fn request(done: impl FnOnce(Access) + Send + 'static) {
        done(Access::Unsupported)
    }
    pub fn listing() -> Option<String> {
        None
    }
    pub fn modified() -> f64 {
        0.0
    }
    pub fn artwork(_album_id: &str) -> Option<Vec<u8>> {
        None
    }
    pub fn watch(_changed: impl Fn() + Send + Sync + 'static) {}
}

pub use imp::{access, artwork, listing, modified, request, watch};
