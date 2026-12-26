//! Checks on text, short codes, excerpts, and places in a list.
use crate::error::{Error, Result, invalid};
use crate::model::Id;
use regex::Regex;
use std::sync::LazyLock;

pub const MAX_NAME: usize = 200;
pub const MAX_TITLE: usize = 500;
pub const MAX_ITEM: usize = 1000;
pub const MAX_COMMENT: usize = 50_000;
pub const MAX_DESCRIPTION: usize = 200_000;
pub const MAX_CARD_LIMIT: i64 = 9999;

pub fn new_id() -> Id {
    uuid::Uuid::now_v7().to_string()
}

pub fn parse_id(s: &str) -> Option<Id> {
    uuid::Uuid::parse_str(s).ok().map(|u| u.to_string())
}

/// The ID a client chose, or a new one.
pub fn or_new(id: &Option<Id>) -> Result<Id> {
    match id.as_deref() {
        None | Some("") => Ok(new_id()),
        Some(s) => parse_id(s).ok_or_else(|| Error::Known(422, format!("{s:?} is not a valid ID."))),
    }
}

/// An ID the way it is saved. Anything else stays as it is.
pub fn clean(s: &str) -> Id {
    parse_id(s).unwrap_or_else(|| s.to_string())
}

/// Cleans up text that must be a single, non-empty line.
pub fn line(what: &str, s: &str, max: usize) -> Result<String> {
    let mut out = String::with_capacity(s.len());
    for word in s.split_whitespace() {
        if !out.is_empty() {
            out.push(' ');
        }
        out.push_str(word);
    }
    if out.is_empty() {
        return invalid(format!("{what} can’t be empty."));
    }
    length(what, &out, max)?;
    Ok(out)
}

pub fn length(what: &str, s: &str, max: usize) -> Result<()> {
    if s.chars().count() > max {
        return invalid(format!("{what} can’t be longer than {max} characters."));
    }
    if s.contains('\0') {
        return invalid(format!("{what} contains characters that can’t be saved."));
    }
    Ok(())
}

pub fn comment(text: &str) -> Result<String> {
    let text = text.trim();
    if text.is_empty() {
        return invalid("The comment can’t be empty.");
    }
    length("The comment", text, MAX_COMMENT)?;
    Ok(text.to_string())
}

/// Keeps names readable inside a history line.
pub fn short(s: &str) -> String {
    if s.chars().count() <= 80 {
        return s.to_string();
    }
    s.chars().take(79).chain(['…']).collect()
}

/// Whether a text is the code of a board, in capitals.
pub fn is_board_code(s: &str) -> bool {
    let b = s.as_bytes();
    (2..=10).contains(&b.len()) && b[0].is_ascii_uppercase() && b.iter().all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
}

/// The code of the board and the number, for a card code in capitals.
pub fn card_code(s: &str) -> Option<(&str, i64)> {
    let (board, n) = s.split_once('-')?;
    let ok = is_board_code(board) && (1..=9).contains(&n.len()) && !n.starts_with('0') && n.bytes().all(|c| c.is_ascii_digit());
    ok.then(|| (board, n.parse().unwrap()))
}

pub fn clean_code(s: &str) -> Result<String> {
    let s = s.trim().to_uppercase();
    if !is_board_code(&s) {
        return invalid("The code needs 2 to 10 letters and digits, and starts with a letter.");
    }
    Ok(s)
}

// Excerpts

const MAX_EXCERPT: usize = 140;
const MAX_READ: usize = 2000;

static MARKS: LazyLock<[(Regex, &str); 6]> = LazyLock::new(|| {
    let r = |s: &str| Regex::new(s).unwrap();
    const S: &str = r"\t\n\x0c\r ";
    [
        (r(&format!(r"(?m)^[{S}]*(?:```|~~~).*$")), ""),
        (r(&format!(r"(?m)^[{S}]*(?:[-*_][{S}]*){{3,}}$")), ""),
        (r(r"(?m)^[ \t]*(?:>[ \t]?)*(?:#{1,6}[ \t]+|[-*+][ \t]+(?:\[[ xX]\][ \t]+)?|[0-9]{1,9}[.)][ \t]+)?"), ""),
        (r(&format!(r#"!?\[([^\]\n]*)\]\([^){S}]*(?:[{S}]+"[^"\n]*")?\)"#)), "$1"),
        (r(r"\*\*|__|~~|`"), ""),
        (r(&format!(r#"(^|[{S}(“"'])[*_]([^{S}*_](?:[^*_\n]*[^{S}*_])?)[*_]($|[{S}).,:;!?”"'])"#)), "$1$2$3"),
    ]
});

/// The start of a text on one line, without its Markdown.
pub fn excerpt(text: &str) -> String {
    let mut cut = text.len() > MAX_READ;
    let mut end = text.len().min(MAX_READ);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    let mut t = text[..end].to_string();
    for (mark, with) in MARKS.iter() {
        t = mark.replace_all(&t, *with).into_owned();
    }
    let mut out: String = t.split_whitespace().collect::<Vec<_>>().join(" ");
    if let Some((at, _)) = out.char_indices().nth(MAX_EXCERPT) {
        out.truncate(at);
        cut = true;
    }
    if cut && !out.is_empty() {
        return out.trim_end_matches([' ', ',', '.', ';', ':']).to_string() + "…";
    }
    out
}

/// An excerpt that starts at the first thing that is new in a text.
pub fn changed_part(was: &str, now: &str) -> String {
    let (w, n) = (was.as_bytes(), now.as_bytes());
    let mut start = w.iter().zip(n).take_while(|(a, b)| a == b).count();
    let end = w[start..].iter().rev().zip(n[start..].iter().rev()).take_while(|(a, b)| a == b).count();
    if n[start..n.len() - end].iter().all(|c| c.is_ascii_whitespace()) {
        return String::new();
    }
    while start < n.len() && matches!(n[start], b'\n' | b'\r') {
        start += 1;
    }
    let line = n[..start].iter().rposition(|c| *c == b'\n').map_or(0, |i| i + 1);
    if start - line <= 40 {
        return excerpt(&now[line..]);
    }
    while start > line && !now.is_char_boundary(start) {
        start -= 1;
    }
    if let Some(space) = now[line..start].rfind([' ', '\t']) {
        start = line + space + 1;
    }
    "…".to_string() + &excerpt(&now[start..])
}

// Places in a list: the same as roci.dev/fracdex, for the positions that the app makes.

const DIGITS: &[u8; 62] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
const SMALLEST: &str = "A00000000000000000000000000";

fn digit(c: u8) -> Option<usize> {
    DIGITS.iter().position(|d| *d == c)
}

fn bad<T>(key: &str) -> Result<T> {
    Err(Error::Internal(format!("invalid order key: {key}")))
}

/// The part of a key that counts, before its fraction.
fn whole(key: &str) -> Result<&str> {
    let len = match key.as_bytes()[0] {
        c @ b'a'..=b'z' => (c - b'a') as usize + 2,
        c @ b'A'..=b'Z' => (b'Z' - c) as usize + 2,
        _ => return bad(key),
    };
    if len > key.len() || key == SMALLEST || (key.len() > len && key.ends_with('0')) || !key.bytes().all(|c| c.is_ascii_alphanumeric()) {
        return bad(key);
    }
    Ok(&key[..len])
}

/// A position that sorts after a and before b. Either may be empty.
pub fn between(a: &str, b: &str) -> Result<String> {
    let ia = if a.is_empty() { "" } else { whole(a)? };
    let ib = if b.is_empty() { "" } else { whole(b)? };
    if !a.is_empty() && !b.is_empty() && a >= b {
        return Err(Error::Internal(format!("{a} >= {b}")));
    }
    if a.is_empty() {
        if b.is_empty() {
            return Ok("a0".into());
        }
        if ib == SMALLEST {
            return Ok(ib.to_string() + &midpoint("", &b[ib.len()..]));
        }
        if ib < b {
            return Ok(ib.into());
        }
        return step(ib, false).ok_or_else(|| Error::Internal("range underflow".into()));
    }
    let fa = &a[ia.len()..];
    if b.is_empty() {
        return Ok(step(ia, true).unwrap_or_else(|| ia.to_string() + &midpoint(fa, "")));
    }
    if ia == ib {
        return Ok(ia.to_string() + &midpoint(fa, &b[ib.len()..]));
    }
    match step(ia, true) {
        None => Err(Error::Internal("range overflow".into())),
        Some(i) if i.as_str() < b => Ok(i),
        Some(_) => Ok(ia.to_string() + &midpoint(fa, "")),
    }
}

fn midpoint(a: &str, b: &str) -> String {
    let (x, y) = (a.as_bytes(), b.as_bytes());
    if !b.is_empty() {
        let i = y.iter().enumerate().take_while(|(i, c)| x.get(*i).unwrap_or(&b'0') == *c).count();
        if i > 0 {
            return b[..i].to_string() + &midpoint(a.get(i..).unwrap_or(""), &b[i..]);
        }
    }
    let da = x.first().and_then(|c| digit(*c)).unwrap_or(0);
    let db = y.first().and_then(|c| digit(*c)).unwrap_or(DIGITS.len());
    if db - da > 1 {
        return (DIGITS[(da + db).div_ceil(2)] as char).to_string();
    }
    if b.len() > 1 {
        return b[..1].into();
    }
    (DIGITS[da] as char).to_string() + &midpoint(a.get(1..).unwrap_or(""), "")
}

/// The next whole part up or down, or nothing at the end of the range.
fn step(x: &str, up: bool) -> Option<String> {
    let head = x.as_bytes()[0];
    let mut digits = x.as_bytes()[1..].to_vec();
    let (last, first) = if up { (b'z', b'0') } else { (b'0', b'z') };
    for d in digits.iter_mut().rev() {
        if *d != last {
            let i = digit(*d)?;
            *d = DIGITS[if up { i + 1 } else { i - 1 }];
            return Some(String::from_utf8([&[head], &digits[..]].concat()).unwrap());
        }
        *d = first;
    }
    let head = match (up, head) {
        (true, b'Z') => return Some("a0".into()),
        (false, b'a') => return Some("Zz".into()),
        (true, b'z') | (false, b'A') => return None,
        (true, h) => h + 1,
        (false, h) => h - 1,
    };
    let longer = if up { head > b'a' } else { head < b'Z' };
    if longer {
        digits.push(first);
    } else {
        digits.pop();
    }
    Some(String::from_utf8([&[head], &digits[..]].concat()).unwrap())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn places() {
        for (a, b, want) in [("", "", "a0"), ("a0", "", "a1"), ("", "a0", "Zz"), ("a0", "a1", "a0V"), ("a0V", "a1", "a0l"), ("a0", "a0V", "a0G"), ("az", "", "b00"), ("", "b00", "az"), ("Zz", "a0", "ZzV"), ("a1", "a2", "a1V"), ("a0", "a0G", "a08"), ("a0", "a01", "a00V")] {
            assert_eq!(between(a, b).unwrap(), want, "{a} {b}");
        }
        let (mut low, mut high) = ("a0".to_string(), "a1".to_string());
        for i in 0..500 {
            let m = between(&low, &high).unwrap();
            assert!(low < m && m < high);
            if i % 3 == 0 { low = m } else { high = m }
        }
    }
}
