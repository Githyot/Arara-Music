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
    /// No answer: offline, timeout, rate limit or server error.
    Net,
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
    match a.get(&url).set("Authorization", &format!("Bearer {token}")).call() {
        Ok(r) => Ok(r.into_json::<Value>().ok().map(|v| v["response"].clone())),
        Err(ureq::Error::Status(401 | 403, _)) => Err(Error::Auth),
        Err(ureq::Error::Status(404, _)) => Ok(None),
        Err(_) => Err(Error::Net),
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
    let out = out.split(" - ").next().unwrap_or("").trim().to_owned();
    if out.is_empty() { t.trim().to_owned() } else { out }
}

/// How well a search hit fits the song (0 = not this song).
fn score(hit: &Value, title: &str, artist: &str) -> i32 {
    let ht = norm(hit["title"].as_str().unwrap_or(""));
    let names = norm(hit["artist_names"].as_str().or(hit["primary_artist"]["name"].as_str()).unwrap_or(""));
    let primary = norm(hit["primary_artist"]["name"].as_str().unwrap_or(""));
    let (t, a) = (norm(title), norm(artist));
    if t.is_empty() || a.is_empty() {
        return 0;
    }
    // Translation pages ("Genius Brasil Traduções") carry the original
    // title but another artist: the artist check leaves them out.
    let artist_ok = primary == a || names.contains(&a) || (!primary.is_empty() && a.contains(&primary));
    if !artist_ok {
        return 0;
    }
    let title_score = if ht == t {
        3
    } else if ht.contains(&t) || t.contains(&ht) {
        2
    } else {
        return 0;
    };
    title_score + if primary == a { 2 } else { 1 }
}

/// Find the song on Genius and gather its About text and annotations.
/// `Ok(None)` when Genius doesn't have it.
pub fn fetch(token: &str, title: &str, artist: &str) -> Result<Option<Value>, Error> {
    if token.trim().is_empty() {
        return Err(Error::Auth);
    }
    let token = token.trim();
    let a = ureq::AgentBuilder::new().timeout(Duration::from_secs(12)).user_agent("AraraMusic").build();
    let (main_artist, _) = crate::info::split_artists(artist);
    let title = clean_title(title);
    let q = format!("{main_artist} {title}");
    let Some(found) = get(&a, token, &format!("/search?q={}", enc(&q)))? else { return Ok(None) };
    let hits: Vec<&Value> = found["hits"].as_array().map(|v| v.iter().filter(|h| h["type"] == "song").map(|h| &h["result"]).collect()).unwrap_or_default();
    let Some(best) = hits.iter().map(|h| (score(h, &title, &main_artist), *h)).filter(|(s, _)| *s > 0).max_by_key(|(s, _)| *s).map(|(_, h)| h) else {
        return Ok(None);
    };
    let Some(id) = best["id"].as_i64() else { return Ok(None) };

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

    Ok(Some(json!({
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
    }

    #[test]
    fn picks_the_right_artist() {
        let real = json!({"title": "Céu Azul", "primary_artist": {"name": "Charlie Brown Jr."}, "artist_names": "Charlie Brown Jr."});
        let tr = json!({"title": "Céu Azul (English Translation)", "primary_artist": {"name": "Genius English Translations"}, "artist_names": "Genius English Translations"});
        assert!(score(&real, "Céu Azul", "Charlie Brown Jr.") > 0);
        assert_eq!(score(&tr, "Céu Azul", "Charlie Brown Jr."), 0);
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
