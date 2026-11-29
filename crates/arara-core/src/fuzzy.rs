//! Search that forgives typos: "quickl to export" still finds "Quick to Export",
//! "beatls" finds "The Beatles", "coracao" finds "Coração", and a half-remembered
//! line of lyrics ("eu sei que vou te querer") finds the song whose words are
//! closest ("eu sei que vou te amar").
//!
//! Only used when the normal search finds nothing. Each word typed is compared
//! with the words the library really has (the FTS vocabulary of title/artist/album
//! and of the saved lyrics): a word that doesn't exist is swapped for the closest
//! ones (letters missing, extra, swapped or wrong). Songs having all the words
//! come first; if none has all, the songs having most of them.
//!
//! The vocabulary is read from SQLite (fts5vocab), kept for two minutes and
//! scanned in memory: a few ms for 100k distinct words.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use rusqlite::types::Value;

use crate::db::{map_track, Db, TrackRow, TRACK_COLS};
use crate::lyricsearch::{fold, query_words};
use crate::query::{parse, Field};
use crate::Result;

/// What the forgiving search found.
#[derive(Debug, Default, Clone)]
pub struct Fuzzy {
    pub rows: Vec<TrackRow>,
    /// The search as it probably should have been typed ("Quick to Export"),
    /// taken from the best result. Empty when it adds nothing.
    pub suggestion: String,
    /// Words to bold in the lyric line of songs found by their lyrics.
    pub lyric_words: Vec<String>,
    /// Songs found by title/artist/album (no lyric line needed).
    pub meta_ids: std::collections::HashSet<i64>,
}

/// A word the library has, standing in for a word typed.
#[derive(Debug, Clone, PartialEq)]
struct Alt {
    term: String,
    /// Match words starting with `term` (the word as typed); otherwise the whole word.
    prefix: bool,
    dist: usize,
}

type Vocab = Arc<Vec<(String, u32)>>;

const VOCAB_TTL: Duration = Duration::from_secs(120);
const MAX_WORDS: usize = 10;
const CANDIDATES: i64 = 1500;

fn cache() -> &'static Mutex<HashMap<String, (Instant, Vocab)>> {
    static C: OnceLock<Mutex<HashMap<String, (Instant, Vocab)>>> = OnceLock::new();
    C.get_or_init(Default::default)
}

/// Typos allowed for a word of this length.
fn max_edits(len: usize) -> usize {
    match len {
        0..=2 => 0,
        3..=4 => 1,
        _ => 2,
    }
}

/// Optimal string alignment distance (insert, delete, replace, swap two
/// neighbours), or None when it is over `k`.
fn osa(a: &[char], b: &[char], k: usize) -> Option<usize> {
    let (n, m) = (a.len(), b.len());
    if n.abs_diff(m) > k {
        return None;
    }
    let mut prev2 = vec![0usize; m + 1];
    let mut prev: Vec<usize> = (0..=m).collect();
    let mut cur = vec![0usize; m + 1];
    for i in 1..=n {
        cur[0] = i;
        let mut row_min = cur[0];
        for j in 1..=m {
            let cost = usize::from(a[i - 1] != b[j - 1]);
            let mut v = (prev[j] + 1).min(cur[j - 1] + 1).min(prev[j - 1] + cost);
            if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                v = v.min(prev2[j - 2] + 1);
            }
            cur[j] = v;
            row_min = row_min.min(v);
        }
        if row_min > k {
            return None;
        }
        std::mem::swap(&mut prev2, &mut prev);
        std::mem::swap(&mut prev, &mut cur);
    }
    Some(prev[m]).filter(|d| *d <= k)
}

/// Closest words of `vocab` to `w`: the word itself as a prefix when the
/// library has it, plus words a typo or two away. A word still being typed
/// ("beatls" → "beatles") also counts when the start of a longer word is close.
fn alternatives(w: &str, vocab: &[(String, u32)]) -> Vec<Alt> {
    let mut out = Vec::new();
    let start = vocab.partition_point(|(t, _)| t.as_str() < w);
    let has_prefix = vocab.get(start).map(|(t, _)| t.starts_with(w)).unwrap_or(false);
    if has_prefix {
        out.push(Alt { term: w.to_owned(), prefix: true, dist: 0 });
    }
    let q: Vec<char> = w.chars().collect();
    let k = max_edits(q.len());
    if k == 0 {
        return out;
    }
    let first = q[0];
    let mut found: Vec<(usize, bool, u32, &str)> = Vec::new();
    let mut buf: Vec<char> = Vec::with_capacity(32);
    for (t, n) in vocab {
        if has_prefix && t.starts_with(w) {
            continue;
        }
        let tl = t.chars().count();
        // Whole word, or (for words of 4+ letters) the start of a longer word.
        let whole_ok = tl.abs_diff(q.len()) <= k;
        let prefix_ok = q.len() >= 4 && tl > q.len();
        if !whole_ok && !prefix_ok {
            continue;
        }
        buf.clear();
        buf.extend(t.chars());
        // Three-letter words: only with the same first letter ("teh" → "the", "tda" → "toda").
        if q.len() == 3 && (buf[0] != first || tl > 4) {
            continue;
        }
        let mut best: Option<(usize, bool)> = None;
        if whole_ok {
            if let Some(d) = osa(&q, &buf, k) {
                best = Some((d, true));
            }
        }
        if prefix_ok && best.map(|b| b.0 > 0).unwrap_or(true) {
            // Typing in progress: compare with the start of the word, one typo less.
            let kp = if q.len() >= 7 { 2 } else { 1 };
            for l in [q.len(), q.len() + 1, q.len().saturating_sub(1)] {
                if l == 0 || l >= tl {
                    continue;
                }
                if let Some(d) = osa(&q, &buf[..l], kp) {
                    if best.map(|b| d < b.0).unwrap_or(true) {
                        best = Some((d, false));
                    }
                }
            }
        }
        if let Some((d, whole)) = best {
            if d > 0 {
                found.push((d, whole, *n, t.as_str()));
            }
        }
    }
    // Closest first, then whole words, then the most common.
    found.sort_by(|a, b| a.0.cmp(&b.0).then(b.1.cmp(&a.1)).then(b.2.cmp(&a.2)));
    let best_d = found.first().map(|f| f.0).unwrap_or(0);
    for (d, whole, _, t) in found.into_iter().filter(|f| f.0 <= best_d + 1).take(8) {
        out.push(Alt { term: t.to_owned(), prefix: false, dist: d + usize::from(!whole) });
    }
    out
}

fn fts_group(alts: &[Alt]) -> String {
    let parts: Vec<String> = alts
        .iter()
        .map(|a| format!("\"{}\"{}", a.term.replace('"', ""), if a.prefix { "*" } else { "" }))
        .collect();
    format!("({})", parts.join(" OR "))
}

/// Words of `text` with their byte ranges, folded.
fn tokens(text: &str) -> Vec<(usize, usize, String)> {
    let mut out = Vec::new();
    let mut start: Option<usize> = None;
    for (i, c) in text.char_indices().chain(std::iter::once((text.len(), ' '))) {
        if c.is_alphanumeric() {
            start.get_or_insert(i);
        } else if let Some(s) = start.take() {
            out.push((s, i, fold(&text[s..i])));
        }
    }
    out
}

/// How well `text` matches the groups: groups found anywhere, letters of the
/// words found close together (one line or two in a row, for lyrics), total typo
/// cost, and for each group the word of `text` (original spelling) that matched it.
fn score(text: &str, groups: &[(String, Vec<Alt>)]) -> (usize, usize, usize, Vec<Option<String>>) {
    let mut best: Vec<Option<(usize, String)>> = vec![None; groups.len()];
    let mut masks: Vec<u32> = Vec::new();
    for line in text.lines() {
        let mut mask = 0u32;
        for (s, e, f) in tokens(line) {
            for (gi, (_, alts)) in groups.iter().enumerate() {
                for a in alts {
                    let ok = if a.prefix { f.starts_with(&a.term) } else { f == a.term };
                    if ok {
                        mask |= 1 << gi;
                        if best[gi].as_ref().map(|b| a.dist < b.0).unwrap_or(true) {
                            best[gi] = Some((a.dist, line[s..e].to_owned()));
                        }
                    }
                }
            }
        }
        masks.push(mask);
    }
    // Letters of the words found together (longer words count more).
    let weight = |m: u32| -> usize { groups.iter().enumerate().filter(|(gi, _)| m & (1 << gi) != 0).map(|(_, (w, _))| w.chars().count()).sum() };
    let near = (0..masks.len()).map(|i| weight(masks[i] | masks.get(i + 1).copied().unwrap_or(0))).max().unwrap_or(0);
    let found = best.iter().filter(|b| b.is_some()).count();
    let cost = best.iter().flatten().map(|b| b.0).sum();
    (found, near, cost, best.into_iter().map(|b| b.map(|b| b.1)).collect())
}

struct Hit {
    id: i64,
    /// Letters of the words typed that were found.
    letters: usize,
    near: usize,
    cost: usize,
    order: usize,
    words: Vec<Option<String>>,
}

/// Best first: words close together (a line of lyrics), then words found,
/// then fewer typos, then title/artist/album before lyrics, then FTS rank.
fn hit_key(h: &Hit, meta: bool) -> (std::cmp::Reverse<usize>, std::cmp::Reverse<usize>, usize, bool, usize) {
    (std::cmp::Reverse(h.near), std::cmp::Reverse(h.letters), h.cost, !meta, h.order)
}

impl Db {
    /// Distinct words of one FTS table (`tracks_fts` or `lyrics_fts`), sorted,
    /// with the number of songs having each one.
    fn vocab(&self, table: &str) -> Result<Vocab> {
        let path = self.conn.path().unwrap_or("");
        let key = format!("{path}#{table}");
        if let Some((at, v)) = cache().lock().unwrap().get(&key).filter(|_| !path.is_empty()) {
            if at.elapsed() < VOCAB_TTL {
                return Ok(v.clone());
            }
        }
        let vt = format!("arara_vocab_{table}");
        self.conn.execute_batch(&format!("CREATE VIRTUAL TABLE IF NOT EXISTS temp.{vt} USING fts5vocab(main, '{table}', 'row');"))?;
        let mut st = self.conn.prepare(&format!("SELECT term, doc FROM temp.{vt}"))?;
        let rows = st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as u32)))?;
        let mut v: Vec<(String, u32)> = rows.flatten().filter(|(t, _)| t.len() <= 40).collect();
        v.shrink_to_fit();
        let v = Arc::new(v);
        let mut c = cache().lock().unwrap();
        c.retain(|_, (at, _)| at.elapsed() < VOCAB_TTL);
        c.insert(key, (Instant::now(), v.clone()));
        Ok(v)
    }

    /// Forget the cached word lists (after the library changes).
    pub fn forget_fuzzy_vocab() {
        cache().lock().unwrap().clear();
    }

    /// Songs close to what was typed, for a search that found nothing.
    /// Understands free text, `letra:` and the `titulo:`/`artista:`/`album:`
    /// scopes; other filters (year, genre…) return None.
    pub fn fuzzy_search(&self, q: &str, with_lyrics: bool) -> Result<Option<Fuzzy>> {
        let p = parse(q);
        if p.years.is_some() || p.starred {
            return Ok(None);
        }
        let (words, column, lyrics_only) = if !p.lyrics.is_empty() && p.text.is_empty() && p.fields.is_empty() {
            (p.lyrics.clone(), None, true)
        } else if p.lyrics.is_empty() && !p.text.is_empty() && p.fields.is_empty() {
            (query_words(&p.text.join(" ")), None, false)
        } else if p.lyrics.is_empty() && p.text.is_empty() && p.fields.len() == 1 {
            let (f, v, _) = &p.fields[0];
            let col = match f {
                Field::Title => "title",
                Field::Artist => "artist",
                Field::Album => "album",
                _ => return Ok(None),
            };
            (query_words(v), Some(col), false)
        } else {
            return Ok(None);
        };
        let mut words: Vec<String> = words.into_iter().filter(|w| !w.is_empty()).collect();
        words.truncate(MAX_WORDS);
        if words.iter().map(|w| w.chars().count()).sum::<usize>() < 3 {
            return Ok(None);
        }

        let mut hits: Vec<(Hit, bool)> = Vec::new();
        let mut lyric_words: Vec<String> = Vec::new();
        if !lyrics_only {
            let vocab = self.vocab("tracks_fts")?;
            let groups: Vec<(String, Vec<Alt>)> = words.iter().map(|w| (w.clone(), alternatives(w, &vocab))).collect();
            for h in self.fuzzy_hits("tracks_fts", column, &groups)? {
                hits.push((h, true));
            }
        }
        // Enough of what was typed, counted in letters so that "no" or "a"
        // alone doesn't make a song similar.
        let total: usize = words.iter().map(|w| w.chars().count()).sum::<usize>().max(1);
        let close = |h: &Hit| h.letters * 100 / total >= 60;
        hits.retain(|(h, _)| close(h));
        let lyric_search = lyrics_only || (with_lyrics && column.is_none());
        if lyric_search && hits.iter().filter(|(h, _)| h.letters == total).count() < 200 {
            let vocab = self.vocab("lyrics_fts")?;
            let groups: Vec<(String, Vec<Alt>)> = words.iter().map(|w| (w.clone(), alternatives(w, &vocab))).collect();
            lyric_words = groups.iter().flat_map(|(_, a)| a.iter().map(|a| a.term.clone())).collect();
            for h in self.fuzzy_hits("lyrics_fts", None, &groups)? {
                // A song found both ways keeps the better of the two.
                match hits.iter().position(|(x, _)| x.id == h.id) {
                    Some(i) if hit_key(&h, false) < hit_key(&hits[i].0, true) => hits[i] = (h, false),
                    Some(_) => {}
                    None => hits.push((h, false)),
                }
            }
        }
        hits.retain(|(h, _)| close(h));
        // Closest first; on a tie, title/artist/album before lyrics.
        hits.sort_by_key(|(h, meta)| hit_key(h, *meta));
        if hits.is_empty() {
            return Ok(Some(Fuzzy::default()));
        }

        // Suggestion from the best hit: the words as the library spells them.
        let (best, _) = &hits[0];
        let suggestion: Vec<String> = words
            .iter()
            .zip(&best.words)
            .map(|(typed, got)| match got {
                Some(g) => g.clone(),
                None => typed.clone(),
            })
            .collect();
        let suggestion = suggestion.join(" ");
        // Only when the best song has every word (a lyric remembered with a
        // different word is shown, but isn't a spelling to suggest).
        let complete = best.words.iter().all(|w| w.is_some());
        let suggestion = if !complete || fold(&suggestion) == words.join(" ") { String::new() } else { suggestion };

        let ids: Vec<i64> = hits.iter().map(|(h, _)| h.id).collect();
        let meta_ids = hits.iter().filter(|(_, m)| *m).map(|(h, _)| h.id).collect();
        let rows = self.rows_by_id(&ids)?;
        Ok(Some(Fuzzy { rows, suggestion, lyric_words, meta_ids }))
    }

    /// Songs having the groups in one FTS table: all the words if any song has
    /// them all, otherwise any of them (fuzzy_search keeps the closest).
    fn fuzzy_hits(&self, table: &str, column: Option<&str>, groups: &[(String, Vec<Alt>)]) -> Result<Vec<Hit>> {
        let usable: Vec<(String, Vec<Alt>)> = groups.iter().filter(|(_, a)| !a.is_empty()).cloned().collect();
        if usable.is_empty() {
            return Ok(vec![]);
        }
        let col = |e: String| match column {
            Some(c) => format!("{{{c}}} : {e}"),
            None => e,
        };
        let strict = usable.len() == groups.len();
        let all = col(usable.iter().map(|(_, a)| fts_group(a)).collect::<Vec<_>>().join(" AND "));
        let any = col(usable.iter().map(|(_, a)| fts_group(a)).collect::<Vec<_>>().join(" OR "));
        let mut ids: Vec<i64> = Vec::new();
        if strict {
            ids = self.fts_ids(table, &all)?;
        }
        if ids.is_empty() {
            ids = self.fts_ids(table, &any)?;
        }
        if ids.is_empty() {
            return Ok(vec![]);
        }
        // Score each candidate on its real text.
        let texts = self.texts(table, column, &ids)?;
        let mut out: Vec<Hit> = Vec::new();
        for (order, id) in ids.into_iter().enumerate() {
            let Some(text) = texts.get(&id) else { continue };
            let (found, near, cost, words) = score(text, groups);
            if found > 0 {
                let letters = groups.iter().zip(&words).filter(|(_, w)| w.is_some()).map(|((g, _), _)| g.chars().count()).sum();
                out.push(Hit { id, letters, near, cost, order, words });
            }
        }
        Ok(out)
    }

    fn fts_ids(&self, table: &str, expr: &str) -> Result<Vec<i64>> {
        let mut st = self.conn.prepare(&format!(
            "SELECT f.rowid FROM {table} f JOIN tracks t ON t.id = f.rowid WHERE {table} MATCH ?1 AND t.dup_of IS NULL ORDER BY rank LIMIT {CANDIDATES}"
        ))?;
        let rows = st.query_map([expr], |r| r.get(0))?;
        Ok(rows.flatten().collect())
    }

    /// The text each candidate was found by: its title/artist/album (or one of
    /// them) for `tracks_fts`, its lyrics for `lyrics_fts`.
    fn texts(&self, table: &str, column: Option<&str>, ids: &[i64]) -> Result<HashMap<i64, String>> {
        let mut out = HashMap::new();
        for chunk in ids.chunks(500) {
            let marks = vec!["?"; chunk.len()].join(",");
            let sql = if table == "lyrics_fts" {
                format!("SELECT rowid, words FROM lyrics_fts WHERE rowid IN ({marks})")
            } else {
                let expr = match column {
                    Some("title") => "t.title",
                    Some("artist") => "t.artist",
                    Some("album") => "COALESCE(a.title, '')",
                    _ => "t.title || ' · ' || t.artist || ' · ' || COALESCE(a.title, '')",
                };
                format!("SELECT t.id, {expr} FROM tracks t LEFT JOIN albums a ON a.id = t.album_id WHERE t.id IN ({marks})")
            };
            let mut st = self.conn.prepare(&sql)?;
            let rows = st.query_map(rusqlite::params_from_iter(chunk.iter()), |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?;
            out.extend(rows.flatten());
        }
        Ok(out)
    }

    /// Tracks in the order of `ids`.
    fn rows_by_id(&self, ids: &[i64]) -> Result<Vec<TrackRow>> {
        let mut by_id: HashMap<i64, TrackRow> = HashMap::new();
        for chunk in ids.chunks(500) {
            let marks = vec!["?"; chunk.len()].join(",");
            let mut st = self.conn.prepare(&format!(
                "SELECT {TRACK_COLS} FROM tracks t LEFT JOIN albums a ON a.id = t.album_id WHERE t.id IN ({marks})"
            ))?;
            let args: Vec<Value> = chunk.iter().map(|i| Value::Integer(*i)).collect();
            let rows = st.query_map(rusqlite::params_from_iter(args), map_track)?;
            for r in rows.flatten() {
                by_id.insert(r.id, r);
            }
        }
        Ok(ids.iter().filter_map(|i| by_id.remove(i)).collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(s: &str) -> Vec<char> {
        s.chars().collect()
    }

    #[test]
    fn distance() {
        assert_eq!(osa(&c("quickl"), &c("quick"), 2), Some(1));
        assert_eq!(osa(&c("teh"), &c("the"), 1), Some(1));
        assert_eq!(osa(&c("beatls"), &c("beatles"), 2), Some(1));
        assert_eq!(osa(&c("abc"), &c("xyz"), 1), None);
    }

    fn vocab(words: &[&str]) -> Vec<(String, u32)> {
        let mut v: Vec<(String, u32)> = words.iter().map(|w| (w.to_string(), 1)).collect();
        v.sort();
        v
    }

    #[test]
    fn typo_alternatives() {
        let v = vocab(&["export", "quick", "quickly", "the", "to", "beatles", "coracao"]);
        let a = alternatives("quickl", &v);
        // "quickly" starts with what was typed, "quick" is one letter off.
        assert!(a.iter().any(|a| a.term == "quickl" && a.prefix));
        assert!(a.iter().any(|a| a.term == "quick" && !a.prefix));
        let a = alternatives("beatls", &v);
        assert_eq!(a[0].term, "beatles");
        let a = alternatives("teh", &v);
        assert_eq!(a[0].term, "the");
        assert!(alternatives("xpto", &v).is_empty());
        // Typing in progress.
        assert!(alternatives("expirt", &v).iter().any(|a| a.term == "export"));
        assert!(alternatives("exprt", &v).iter().any(|a| a.term == "export"));
    }

    fn lib() -> Db {
        let db = Db::open_in_memory().unwrap();
        let add = |id: i64, title: &str, artist: &str, lyric: Option<&str>| {
            db.conn
                .execute(
                    "INSERT INTO tracks(id, path, title, artist, duration_ms, mtime, size, added_at) VALUES (?1, ?2, ?3, ?4, 1000, 0, 0, 0)",
                    rusqlite::params![id, format!("/m/{id}.mp3"), title, artist],
                )
                .unwrap();
            db.conn
                .execute("INSERT INTO tracks_fts(rowid, title, artist, album) VALUES (?1, ?2, ?3, '')", rusqlite::params![id, title, artist])
                .unwrap();
            if let Some(l) = lyric {
                db.conn.execute("INSERT INTO lyrics_fts(rowid, words) VALUES (?1, ?2)", rusqlite::params![id, l]).unwrap();
            }
        };
        add(1, "Quick to Export", "The Coders", None);
        add(2, "Yellow Submarine", "The Beatles", None);
        add(3, "Eu Sei Que Vou Te Amar", "Tom Jobim", Some("Eu sei que vou te amar\nPor toda a minha vida"));
        add(4, "Outra", "Alguém", Some("Meu coração não se cansa"));
        add(5, "Quicksand", "Someone", None);
        Db::forget_fuzzy_vocab();
        db
    }

    fn titles(f: &Fuzzy) -> Vec<&str> {
        f.rows.iter().map(|r| r.title.as_str()).collect()
    }

    #[test]
    fn finds_with_typos() {
        let db = lib();
        assert_eq!(db.query_tracks_ext("quickl to export", "", 0, true).unwrap().len(), 0);
        let f = db.fuzzy_search("quickl to export", true).unwrap().unwrap();
        assert_eq!(titles(&f)[0], "Quick to Export");
        assert_eq!(f.suggestion, "Quick to Export");
        let f = db.fuzzy_search("yelow submarin beatls", true).unwrap().unwrap();
        assert_eq!(titles(&f), vec!["Yellow Submarine"]);
        // A word remembered wrong: most of the words is enough.
        let f = db.fuzzy_search("eu sei que vou te querer", true).unwrap().unwrap();
        assert_eq!(titles(&f)[0], "Eu Sei Que Vou Te Amar");
        // Lyrics with a typo, inside the Letra scope.
        let f = db.fuzzy_search("letra:\"meu coracao nao se canssa\"", true).unwrap().unwrap();
        assert_eq!(titles(&f), vec!["Outra"]);
        assert!(f.lyric_words.iter().any(|w| w == "cansa"));
        // Title scope.
        let f = db.fuzzy_search("titulo:\"yelow\"", true).unwrap().unwrap();
        assert_eq!(titles(&f), vec!["Yellow Submarine"]);
        // Matching only a short word isn't similar.
        let f = db.fuzzy_search("beatris no jardin", true).unwrap().unwrap();
        assert!(titles(&f).is_empty(), "{:?}", titles(&f));
        // A lyric line remembered with a different word shows its line.
        let f = db.fuzzy_search("meu coracao nao se esquece", true).unwrap().unwrap();
        assert_eq!(titles(&f), vec!["Outra"]);
        assert!(!f.meta_ids.contains(&4));
        assert_eq!(f.suggestion, "");
        let f = db.fuzzy_search("meu coracao nao se cansou", true).unwrap().unwrap();
        assert_eq!(f.suggestion, "Meu coração não se cansa");
        // Nothing close at all.
        assert!(db.fuzzy_search("zzzzqqq", true).unwrap().unwrap().rows.is_empty());
    }
}
