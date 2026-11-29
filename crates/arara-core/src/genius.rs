//! What a song's lyrics mean, from Genius: the song's "About" text and the
//! annotations people wrote on parts of the lyrics.
//!
//! Uses the official API (https://docs.genius.com), which needs a free
//! access token made at https://genius.com/api-clients. Answers are cached in
//! `kv` like the MusicBrainz info (`info:genius:<artist, title>`), so a song is
//! asked once; nothing is kept in memory besides the song playing now.
//!
//! The base URL can be overridden with `ARARA_GENIUS_URL` (used by
//! `tools/mock_info_server.py` in tests).

use serde_json::{json, Value};
use std::time::Duration;

use crate::import::norm;

/// Most annotations a song keeps (a few songs have hundreds).
const MAX_NOTES: usize = 120;
/// Longest text kept per annotation / for the About text.
const MAX_TEXT: usize = 6000;

#[derive(Debug, PartialEq)]
pub enum Error {
    /// The token was refused (missing, mistyped or revoked).
    Auth,
    /// No usable answer: offline, timeout, rate limit, server error or a
    /// page that isn't JSON (a block page). Carries a short reason.
    Net(String),
}

/// What a lookup found.
#[derive(Debug)]
pub enum Found {
    Song(Value),
    /// Genius answered, but no result is this song: the searches tried and
    /// the first results seen ("Title — Artist"), to show why.
    Missing { tried: Vec<String>, seen: Vec<String> },
}

fn base() -> String {
    std::env::var("ARARA_GENIUS_URL").unwrap_or_else(|_| "https://api.genius.com".to_owned()).trim_end_matches('/').to_owned()
}

fn enc(s: &str) -> String {
    let mut o = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => o.push(b as char),
            _ => o.push_str(&format!("%{b:02X}")),
        }
    }
    o
}

fn get(a: &ureq::Agent, token: &str, path: &str) -> Result<Option<Value>, Error> {
    let url = format!("{}{path}", base());
    let res = a
        .get(&url)
        .set("Authorization", &format!("Bearer {token}"))
        .set("Accept", "application/json")
        .call();
    match res {
        Ok(r) => {
            let body = r.into_string().map_err(|e| Error::Net(format!("resposta cortada ({e})")))?;
            let v: Value = serde_json::from_str(&body).map_err(|_| {
                let head: String = body.chars().take(80).collect();
                log::warn!("genius: {path}: not JSON: {head:?}");
                Error::Net("resposta que não é do Genius (bloqueio ou página de erro)".into())
            })?;
            log::debug!("genius: {path} -> {} bytes", body.len());
            Ok(Some(v["response"].clone()))
        }
        Err(ureq::Error::Status(401, _)) => Err(Error::Auth),
        Err(ureq::Error::Status(404, _)) => Ok(None),
        Err(ureq::Error::Status(code, r)) => {
            let body = r.into_string().unwrap_or_default();
            log::warn!("genius: {path}: HTTP {code}: {:?}", body.chars().take(200).collect::<String>());
            // 403 with the API's own JSON error is a refused token; any other
            // 403 is a block in the way (proxy, Cloudflare).
            if code == 403 && body.contains("\"meta\"") {
                return Err(Error::Auth);
            }
            Err(Error::Net(format!("HTTP {code}")))
        }
        Err(e) => {
            log::warn!("genius: {path}: {e}");
            Err(Error::Net("sem conexão".into()))
        }
    }
}

fn text(v: &Value) -> String {
    let s = v.as_str().unwrap_or("").trim();
    // Genius writes "?" when a song has no description.
    if s == "?" {
        return String::new();
    }
    if s.chars().count() > MAX_TEXT {
        let mut t: String = s.chars().take(MAX_TEXT).collect();
        t.push('…');
        return t;
    }
    s.to_owned()
}

/// Title without "(feat. …)", "[Remaster]" and the like, for the search box.
fn clean_title(t: &str) -> String {
    let mut out = String::new();
    let mut depth = 0i32;
    for c in t.chars() {
        match c {
            '(' | '[' => depth += 1,
            ')' | ']' => depth = (depth - 1).max(0),
            _ if depth == 0 => out.push(c),
            _ => {}
        }
    }
    let lower = out.to_lowercase();
    let mut end = out.len();
    for cut in [" feat. ", " feat ", " ft. ", " featuring "] {
        if let Some(i) = lower.find(cut) {
            end = end.min(i);
        }
    }
    let out = out[..end].split(" - ").next().unwrap_or("").trim().to_owned();
    if out.is_empty() { t.trim().to_owned() } else { out }
}

/// Names credited in an artist tag: "A, B & C", "A; B", "A feat. B".
fn artist_parts(s: &str) -> Vec<String> {
    let (main, guests) = crate::info::split_artists(s);
    std::iter::once(main)
        .chain(guests)
        .flat_map(|p| p.split([',', ';', '/', '&']).map(str::to_owned).collect::<Vec<_>>())
        .map(|p| norm(&p))
        .filter(|p| p.len() >= 2)
        .collect()
}

/// Translation and other pages that carry a song's title but aren't it.
fn is_side_page(hit: &Value) -> bool {
    let t = hit["title"].as_str().unwrap_or("").to_lowercase();
    let a = hit["primary_artist"]["name"].as_str().unwrap_or("").to_lowercase();
    a.starts_with("genius ") || a.contains("translation") || a.contains("traduç") || a.contains("traducci")
        || ["translation", "tradução", "traducción", "traduction", "übersetzung", "перевод", "çeviri"].iter().any(|w| t.contains(w))
}

/// How well a search hit fits the song (0 = not this song).
fn score(hit: &Value, title: &str, artist: &str) -> i32 {
    if is_side_page(hit) {
        return 0;
    }
    let ht = norm(hit["title"].as_str().unwrap_or(""));
    let full = hit["full_title"].as_str().unwrap_or("").to_owned();
    let primary = norm(hit["primary_artist"]["name"].as_str().unwrap_or(""));
    let names = norm(&format!("{} {}", hit["artist_names"].as_str().unwrap_or(""), full));
    let t = norm(title);
    if t.is_empty() || ht.is_empty() {
        return 0;
    }
    let title_score = if ht == t {
        4
    } else if ht.contains(&t) || t.contains(&ht) {
        2
    } else {
        return 0;
    };
    let parts = artist_parts(artist);
    let artist_score = if parts.iter().any(|p| *p == primary) {
        3
    } else if parts.iter().any(|p| !primary.is_empty() && (p.contains(&primary) || primary.contains(p.as_str()))) {
        2
    } else if parts.iter().any(|p| names.contains(p.as_str())) {
        1
    } else {
        return 0;
    };
    title_score + artist_score
}

/// Find the song on Genius and gather its About text and annotations.
pub fn fetch(token: &str, title: &str, artist: &str) -> Result<Found, Error> {
    let token = token.trim();
    if token.is_empty() {
        return Err(Error::Auth);
    }
    let a = ureq::AgentBuilder::new()
        .timeout(Duration::from_secs(15))
        .user_agent("AraraMusic/0.7 (+https://github.com/Githyot/Arara-Music)")
        .build();
    let main_artist = artist_parts(artist).into_iter().next().map(|_| crate::info::split_artists(artist).0).unwrap_or_default();
    let main_artist = main_artist.split([',', ';', '&']).next().unwrap_or("").trim().to_owned();
    let title = clean_title(title);

    // Artist + title first; then the title alone (the artist may be written
    // differently on Genius); then title + artist.
    let mut tried: Vec<String> = vec![];
    for q in [format!("{title} {main_artist}"), title.clone(), format!("{main_artist} {title}")] {
        let q = q.trim().to_owned();
        if !q.is_empty() && !tried.contains(&q) {
            tried.push(q);
        }
    }
    let mut seen: Vec<String> = vec![];
    let mut best: Option<(i32, Value)> = None;
    for q in &tried {
        let Some(found) = get(&a, token, &format!("/search?q={}&per_page=20", enc(q)))? else { continue };
        let hits: Vec<Value> = found["hits"].as_array().map(|v| v.iter().filter(|h| h["type"] == "song").map(|h| h["result"].clone()).collect()).unwrap_or_default();
        log::info!("genius: search {q:?}: {} hits", hits.len());
        for h in &hits {
            let sc = score(h, &title, artist);
            log::debug!("genius:   {:?} by {:?} -> {sc}", h["title"], h["primary_artist"]["name"]);
            if seen.len() < 5 {
                let line = format!("{} — {}", h["title"].as_str().unwrap_or("?"), h["primary_artist"]["name"].as_str().unwrap_or("?"));
                if !seen.contains(&line) {
                    seen.push(line);
                }
            }
            if sc > 0 && best.as_ref().map_or(true, |(b, _)| sc > *b) {
                best = Some((sc, h.clone()));
            }
        }
        if best.as_ref().is_some_and(|(b, _)| *b >= 6) {
            break;
        }
    }
    let Some((_, best)) = best else { return Ok(Found::Missing { tried, seen }) };
    let Some(id) = best["id"].as_i64() else { return Ok(Found::Missing { tried, seen }) };
    log::info!("genius: picked {:?} by {:?} (id {id})", best["title"], best["primary_artist"]["name"]);

    let song = get(&a, token, &format!("/songs/{id}?text_format=plain"))?.map(|v| v["song"].clone()).unwrap_or(Value::Null);
    let about = text(&song["description"]["plain"]);

    let mut notes = vec![];
    for page in 1..=3 {
        let Some(r) = get(&a, token, &format!("/referents?song_id={id}&text_format=plain&per_page=50&page={page}"))? else { break };
        let refs = r["referents"].as_array().cloned().unwrap_or_default();
        for rf in &refs {
            let fragment = rf["fragment"].as_str().unwrap_or("").trim().to_owned();
            if fragment.is_empty() {
                continue;
            }
            let anns = rf["annotations"].as_array().cloned().unwrap_or_default();
            // Best annotation: verified (by the artist) first, then most voted.
            let Some(ann) = anns.iter().max_by_key(|n| (n["verified"].as_bool().unwrap_or(false), n["votes_total"].as_i64().unwrap_or(0))) else { continue };
            let body = text(&ann["body"]["plain"]);
            if body.is_empty() {
                continue;
            }
            notes.push(json!({
                "fragment": fragment,
                "text": body,
                "verified": ann["verified"].as_bool().unwrap_or(false),
                "reviewed": rf["classification"].as_str().map_or(true, |c| c != "unreviewed"),
                "votes": ann["votes_total"].as_i64().unwrap_or(0),
            }));
            if notes.len() >= MAX_NOTES {
                break;
            }
        }
        if refs.len() < 50 || notes.len() >= MAX_NOTES {
            break;
        }
    }
    log::info!("genius: {} notes, about {} chars", notes.len(), about.len());

    Ok(Found::Song(json!({
        "id": id,
        "url": song["url"].as_str().or(best["url"].as_str()).unwrap_or(""),
        "title": song["title"].as_str().or(best["title"].as_str()).unwrap_or(""),
        "artist": song["primary_artist"]["name"].as_str().or(best["primary_artist"]["name"].as_str()).unwrap_or(""),
        "about": about,
        "notes": notes,
    })))
}

/// Words of a line for matching: no accents, punctuation or case.
fn words(s: &str) -> String {
    let n: String = crate::import::norm(s).chars().map(|c| if c.is_alphanumeric() { c } else { ' ' }).collect();
    n.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// For each note, the lyric lines (by index) it talks about. A note covers a
/// line when its fragment holds the whole line, or the line holds the whole
/// fragment. A chorus annotated once lights up every time it comes back.
pub fn match_lines(notes: &[Value], lines: &[String]) -> Vec<Vec<usize>> {
    let lw: Vec<String> = lines.iter().map(|l| words(l)).collect();
    let mut taken = vec![false; lines.len()];
    let mut out = vec![vec![]; notes.len()];
    // Longer fragments first: a short one ("yeah") must not steal a line
    // that a whole-verse note explains.
    let mut order: Vec<usize> = (0..notes.len()).collect();
    let fw: Vec<String> = notes.iter().map(|n| words(n["fragment"].as_str().unwrap_or(""))).collect();
    order.sort_by_key(|&i| std::cmp::Reverse(fw[i].len()));
    for i in order {
        let f = &fw[i];
        if f.len() < 3 {
            continue;
        }
        let padded = format!(" {f} ");
        for (j, l) in lw.iter().enumerate() {
            if taken[j] || l.is_empty() {
                continue;
            }
            let line_in_fragment = (l.len() >= 6 || l.contains(' ')) && padded.contains(&format!(" {l} "));
            let fragment_in_line = f.len() >= 8 && format!(" {l} ").contains(&padded);
            if line_in_fragment || fragment_in_line {
                taken[j] = true;
                out[i].push(j);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cleans_titles() {
        assert_eq!(clean_title("Só os Loucos Sabem (feat. Alguém) [Remaster]"), "Só os Loucos Sabem");
        assert_eq!(clean_title("Song - 2011 Remaster"), "Song");
        assert_eq!(clean_title("Drive Slow feat. Paul Wall & GLC"), "Drive Slow");
    }

    #[test]
    fn picks_the_right_artist() {
        let real = json!({"title": "Céu Azul", "primary_artist": {"name": "Charlie Brown Jr."}, "artist_names": "Charlie Brown Jr."});
        let tr = json!({"title": "Céu Azul (English Translation)", "primary_artist": {"name": "Genius English Translations"}, "artist_names": "Genius English Translations"});
        assert!(score(&real, "Céu Azul", "Charlie Brown Jr.") > 0);
        assert_eq!(score(&tr, "Céu Azul", "Charlie Brown Jr."), 0);
        // Featured artists in the tags, in any of the usual spellings.
        let ds = json!({"title": "Drive Slow", "full_title": "Drive Slow by Kanye West (Ft. GLC & Paul Wall)",
            "primary_artist": {"name": "Kanye West"}, "artist_names": "Kanye West (Ft. GLC & Paul Wall)"});
        for artist in ["Kanye West", "Kanye West feat. Paul Wall & GLC", "Kanye West, Paul Wall, GLC", "Kanye West; Paul Wall; GLC", "Paul Wall & Kanye West"] {
            assert!(score(&ds, "Drive Slow (feat. Paul Wall & GLC)", artist) > 0, "{artist}");
        }
        let es = json!({"title": "Drive Slow (Traducción al Español)", "primary_artist": {"name": "Genius Traducciones al Español"}});
        assert_eq!(score(&es, "Drive Slow", "Kanye West"), 0);
    }

    #[test]
    fn matches_fragments_to_lines() {
        let notes = vec![
            json!({"fragment": "Tão natural quanto a luz do dia\nMas que preguiça boa"}),
            json!({"fragment": "céu azul"}),
            json!({"fragment": "oh"}),
        ];
        let lines: Vec<String> = ["Tão natural quanto a luz do dia", "Mas que preguiça boa!", "Olha o céu azul lá fora", "Oh", "Tão natural quanto a luz do dia"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        let m = match_lines(&notes, &lines);
        assert_eq!(m[0], vec![0, 1, 4]);
        assert_eq!(m[1], vec![2]);
        assert!(m[2].is_empty());
    }
}
