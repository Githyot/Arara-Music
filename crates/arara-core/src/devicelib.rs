//! The phone's own music library (iPhone/iPad: the Music app, filled by
//! iTunes on Windows or Finder on the Mac).
//!
//! The platform code lists the songs (see packaging/ios/musiclibrary.mm) and
//! this module keeps them in `tracks` like remote songs: the path is the
//! song's `ipod-library://item/item.m4a?id=<persistent id>` URL, which the
//! system player (AVFoundation) opens directly. Nothing is copied: the audio
//! stays where the Music app keeps it.
//!
//! Songs bought or downloaded from Apple Music are protected (DRM) and songs
//! that only live in iCloud have no file on the phone: Apple gives other apps
//! no URL for either, so they are counted and left out.

use crate::covers::CoverCache;
use crate::db::{self, Db, NewTrack};
use serde::Deserialize;
use std::collections::{HashMap, HashSet};
use std::time::Instant;

/// Paths of songs from the device library.
pub const PREFIX: &str = "ipod-library://";

pub fn is_device(path: &str) -> bool {
    path.starts_with(PREFIX)
}

/// One playable song, as the platform code describes it.
#[derive(Debug, Clone, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Item {
    /// `ipod-library://item/item.<ext>?id=<persistent id>`
    pub url: String,
    pub title: String,
    pub artist: String,
    #[serde(rename = "albumArtist")]
    pub album_artist: String,
    pub album: String,
    /// Persistent id of the album, to ask for its artwork.
    #[serde(rename = "albumId")]
    pub album_id: String,
    pub track: Option<u32>,
    pub disc: Option<u32>,
    pub year: Option<u32>,
    #[serde(rename = "durationMs")]
    pub duration_ms: i64,
    pub genre: String,
    pub composer: String,
    pub explicit: Option<bool>,
    /// Unix time the song was added to the phone (0 = unknown).
    pub added: i64,
}

impl Item {
    fn signature(&self) -> i64 {
        let s = format!(
            "{}\u{1}{}\u{1}{}\u{1}{}\u{1}{:?}\u{1}{:?}\u{1}{:?}\u{1}{}\u{1}{}\u{1}{}\u{1}{:?}",
            self.title, self.artist, self.album_artist, self.album, self.track, self.disc, self.year,
            self.duration_ms, self.genre, self.composer, self.explicit
        );
        let h = blake3::hash(s.as_bytes());
        i64::from_le_bytes(h.as_bytes()[..8].try_into().unwrap())
    }

    /// "AAC" for item.m4a, "MP3" for item.mp3… (the Music app may also hold
    /// Apple Lossless in .m4a; the URL can't tell, so .m4a stays unnamed).
    fn format(&self) -> Option<&'static str> {
        let ext = self.url.split('?').next()?.rsplit('.').next()?.to_ascii_lowercase();
        match ext.as_str() {
            "mp3" => Some("MP3"),
            "wav" => Some("WAV"),
            "aif" | "aiff" => Some("AIFF"),
            _ => None,
        }
    }
}

/// What the platform code found in the Music app.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Listing {
    pub items: Vec<Item>,
    /// Apple Music songs (protected): only the Music app can play them.
    pub protected: usize,
    /// Songs in iCloud that were never downloaded to the phone.
    pub cloud: usize,
    /// Changes whenever the Music library changes (sync, purchase, delete).
    pub modified: f64,
}

#[derive(Debug, Clone, Default)]
pub struct SyncStats {
    pub tracks: usize,
    pub written: usize,
    pub removed: usize,
    pub covers: usize,
    pub protected: usize,
    pub cloud: usize,
    pub elapsed_ms: u128,
}

impl SyncStats {
    /// Kept in kv("devicelib:last") for Preferences.
    pub fn to_json(&self) -> serde_json::Value {
        serde_json::json!({
            "tracks": self.tracks, "protected": self.protected, "cloud": self.cloud,
            "at": std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0),
        })
    }
}

/// Puts the listed songs in the library, updates the changed ones, removes
/// the ones no longer on the phone, and asks `artwork(album id)` for the
/// cover of albums that have none yet.
pub fn sync(
    db: &mut Db,
    covers: &CoverCache,
    listing: &Listing,
    artwork: impl Fn(&str) -> Option<Vec<u8>>,
) -> crate::Result<SyncStats> {
    let t0 = Instant::now();
    let mut stats = SyncStats {
        tracks: listing.items.len(),
        protected: listing.protected,
        cloud: listing.cloud,
        ..Default::default()
    };
    let album_artist = |t: &Item| -> String {
        let aa = if t.album_artist.trim().is_empty() { t.artist.trim() } else { t.album_artist.trim() };
        if aa.is_empty() { "Artista desconhecido".to_string() } else { aa.to_string() }
    };
    let key = |t: &Item| (t.album.trim().to_lowercase(), album_artist(t).to_lowercase());

    // Albums that still need a cover.
    let have: HashSet<(String, String)> = {
        let mut st = db
            .conn
            .prepare("SELECT a.title, ar.name FROM albums a JOIN artists ar ON ar.id=a.artist_id WHERE a.cover_hash IS NOT NULL")?;
        let rows = st.query_map([], |r| Ok((r.get::<_, String>(0)?.to_lowercase(), r.get::<_, String>(1)?.to_lowercase())))?;
        rows.flatten().collect()
    };
    let mut want: HashMap<(String, String), &str> = HashMap::new();
    for t in listing.items.iter().filter(|t| !t.album.trim().is_empty() && !t.album_id.is_empty()) {
        let k = key(t);
        if !have.contains(&k) {
            want.entry(k).or_insert(t.album_id.as_str());
        }
    }
    let mut got: HashMap<(String, String), String> = HashMap::new();
    for (k, id) in want {
        if let Some(h) = artwork(id).and_then(|b| covers.store(&b).ok()) {
            got.insert(k, h);
        }
    }
    stats.covers = got.len();

    let known = db.known_files()?;
    let _w = db::WRITER.lock().unwrap_or_else(|x| x.into_inner());
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64;
    let txn = db.conn.transaction()?;
    let mut seen = HashSet::with_capacity(listing.items.len());
    for t in &listing.items {
        if !is_device(&t.url) || !seen.insert(t.url.clone()) {
            continue;
        }
        let sig = t.signature();
        let k = key(t);
        let cover = got.remove(&k);
        if known.get(&t.url) == Some(&(t.added.max(0), sig)) && cover.is_none() {
            continue;
        }
        let title = if t.title.trim().is_empty() { "Sem título" } else { t.title.trim() };
        let aa = album_artist(t);
        let artist = if t.artist.trim().is_empty() { aa.as_str() } else { t.artist.trim() };
        let album = Some(t.album.trim()).filter(|a| !a.is_empty());
        let opt = |s: &str| Some(s.trim().to_string()).filter(|s| !s.is_empty());
        let (genre, composer) = (opt(&t.genre), opt(&t.composer));
        db::upsert_track(
            &txn,
            &NewTrack {
                path: &t.url,
                // When it was added, so "Adicionadas recentemente" follows the phone.
                mtime: t.added.max(0),
                size: sig,
                title,
                artist,
                album_artist: &aa,
                album,
                track_no: t.track.filter(|n| *n > 0),
                disc_no: t.disc.filter(|n| *n > 0),
                year: t.year.filter(|y| *y > 0),
                duration_ms: t.duration_ms,
                track_gain: None,
                album_gain: None,
                cover_hash: cover.as_deref(),
                genre: genre.as_deref(),
                composer: composer.as_deref(),
                format: t.format(),
                sample_rate: None,
                bit_depth: None,
                bitrate: None,
                explicit: t.explicit,
                art_hash: None,
                folder_art: None,
            },
            now,
        )?;
        stats.written += 1;
    }
    stats.removed = db::delete_tracks_where(&txn, |p| is_device(p) && !seen.contains(p))?;
    crate::dupes::mark(&txn)?;
    txn.commit()?;
    stats.elapsed_ms = t0.elapsed().as_millis();
    Ok(stats)
}

/// Takes every song of the device library out of Arara (the Music app keeps them).
pub fn forget(db: &mut Db) -> crate::Result<usize> {
    let _w = db::WRITER.lock().unwrap_or_else(|x| x.into_inner());
    let txn = db.conn.transaction()?;
    let n = db::delete_tracks_where(&txn, is_device)?;
    crate::dupes::mark(&txn)?;
    txn.commit()?;
    Ok(n)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(id: u32, title: &str, album: &str) -> Item {
        Item {
            url: format!("ipod-library://item/item.m4a?id={id}"),
            title: title.into(),
            artist: "Tom Jobim".into(),
            album: album.into(),
            album_id: format!("al{album}"),
            track: Some(id),
            duration_ms: 180_000,
            added: 1_700_000_000,
            ..Default::default()
        }
    }

    #[test]
    fn parses_listing() {
        let l: Listing = serde_json::from_str(
            r#"{"items":[{"url":"ipod-library://item/item.mp3?id=42","title":"Wave","artist":"Tom","albumArtist":"",
                "album":"Wave","albumId":"7","track":1,"disc":1,"year":1967,"durationMs":171000,"genre":"Bossa",
                "composer":"","explicit":false,"added":1700000000}],"protected":3,"cloud":2,"modified":12.5}"#,
        )
        .unwrap();
        assert_eq!(l.items.len(), 1);
        assert_eq!(l.items[0].format(), Some("MP3"));
        assert_eq!((l.protected, l.cloud), (3, 2));
    }

    #[test]
    fn syncs_updates_and_removes() {
        let dir = tempfile::tempdir().unwrap();
        let mut db = Db::open(&dir.path().join("a.db")).unwrap();
        let covers = CoverCache::new(dir.path().join("covers")).unwrap();
        let png = {
            let img = image::RgbImage::from_pixel(8, 8, image::Rgb([200, 30, 30]));
            let mut b = std::io::Cursor::new(Vec::new());
            img.write_to(&mut b, image::ImageFormat::Png).unwrap();
            b.into_inner()
        };
        let asked = std::cell::Cell::new(0);
        let art = |_: &str| {
            asked.set(asked.get() + 1);
            Some(png.clone())
        };
        let mut l = Listing { items: vec![item(1, "Wave", "Wave"), item(2, "Lígia", "Wave")], protected: 4, ..Default::default() };
        let s = sync(&mut db, &covers, &l, &art).unwrap();
        assert_eq!((s.tracks, s.written, s.removed, s.covers), (2, 2, 0, 1));
        assert_eq!(asked.get(), 1, "one artwork per album");
        let cover: Option<String> = db.conn.query_row("SELECT cover_hash FROM albums WHERE title='Wave'", [], |r| r.get(0)).unwrap();
        assert!(cover.is_some());

        // Nothing changed: nothing written, no artwork asked again.
        let s = sync(&mut db, &covers, &l, &art).unwrap();
        assert_eq!((s.written, s.covers), (0, 0));
        assert_eq!(asked.get(), 1);

        // One song renamed, one deleted from the phone.
        l.items.truncate(1);
        l.items[0].title = "Wave (ao vivo)".into();
        let s = sync(&mut db, &covers, &l, &art).unwrap();
        assert_eq!((s.written, s.removed), (1, 1));
        let titles: Vec<String> = {
            let mut st = db.conn.prepare("SELECT title FROM tracks").unwrap();
            let r = st.query_map([], |r| r.get(0)).unwrap();
            r.flatten().collect()
        };
        assert_eq!(titles, vec!["Wave (ao vivo)".to_string()]);

        assert_eq!(forget(&mut db).unwrap(), 1);
        let n: i64 = db.conn.query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
    }

    #[test]
    fn local_scan_keeps_device_songs() {
        // The folder scanner removes tracks whose files are gone; songs from
        // the Music app have no file and must survive it.
        let dir = tempfile::tempdir().unwrap();
        let mut db = Db::open(&dir.path().join("a.db")).unwrap();
        let covers = CoverCache::new(dir.path().join("covers")).unwrap();
        let l = Listing { items: vec![item(1, "Wave", "Wave")], ..Default::default() };
        sync(&mut db, &covers, &l, |_| None).unwrap();
        let music = dir.path().join("music");
        std::fs::create_dir_all(&music).unwrap();
        crate::scanner::scan(&mut db, &covers, &[music], |_| {}).unwrap();
        let n: i64 = db.conn.query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 1);
    }
}
