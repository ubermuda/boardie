//! All SQL, on the tables that the Go server made. The settings of the connections are the same.
use crate::error::{Result, about};
use crate::model::*;
use rusqlite::functions::FunctionFlags;
use rusqlite::{Connection, OptionalExtension, Row, params};
use std::sync::{Condvar, Mutex};

const READERS: usize = 4;

pub struct Db {
    pub write: Mutex<Connection>,
    path: String,
    read: Mutex<(Vec<Connection>, usize)>,
    free: Condvar,
}

fn connect(path: &str, write: bool) -> rusqlite::Result<Connection> {
    let c = Connection::open(path)?;
    c.set_prepared_statement_cache_capacity(64);
    c.execute_batch(
        "PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;
         PRAGMA cache_size=-1000; PRAGMA journal_size_limit=4194304;",
    )?;
    if !write {
        c.execute_batch("PRAGMA query_only=ON")?;
    }
    c.create_scalar_function("fold", 1, FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC, |x| {
        Ok(x.get_raw(0).as_str().unwrap_or("").to_lowercase())
    })?;
    Ok(c)
}

impl Db {
    pub fn open(path: &str) -> rusqlite::Result<Db> {
        Ok(Db { write: Mutex::new(connect(path, true)?), path: path.into(), read: Mutex::new((vec![], 0)), free: Condvar::new() })
    }

    /// Runs reads that all see the same moment.
    pub fn snapshot<T>(&self, f: impl FnOnce(&Connection) -> Result<T>) -> Result<T> {
        let mut pool = self.read.lock().unwrap();
        let c = loop {
            if let Some(c) = pool.0.pop() {
                break c;
            }
            if pool.1 < READERS {
                pool.1 += 1;
                break connect(&self.path, false)?;
            }
            pool = self.free.wait(pool).unwrap();
        };
        drop(pool);
        let r = (|| {
            c.prepare_cached("BEGIN")?.execute([])?;
            let r = f(&c);
            c.prepare_cached("COMMIT")?.execute([])?;
            r
        })();
        self.read.lock().unwrap().0.push(c);
        self.free.notify_one();
        r
    }
}

fn all<T>(c: &Connection, sql: &str, p: impl rusqlite::Params, f: impl FnMut(&Row) -> rusqlite::Result<T>) -> Result<Vec<T>> {
    let mut s = c.prepare_cached(sql)?;
    let rows = s.query_map(p, f)?.collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}

fn one<T>(c: &Connection, sql: &str, p: impl rusqlite::Params, f: impl FnOnce(&Row) -> rusqlite::Result<T>) -> rusqlite::Result<T> {
    c.prepare_cached(sql)?.query_row(p, f)
}

fn run(c: &Connection, sql: &str, p: impl rusqlite::Params) -> rusqlite::Result<usize> {
    c.prepare_cached(sql)?.execute(p)
}

fn time(r: &Row, i: usize) -> rusqlite::Result<Time> {
    r.get(i).map(Time)
}
fn maybe_time(r: &Row, i: usize) -> rusqlite::Result<Option<Time>> {
    Ok(r.get::<_, Option<i64>>(i)?.map(Time))
}
fn at(t: &Option<Time>) -> Option<i64> {
    t.map(|t| t.0)
}

// Events

pub fn last_seq(c: &Connection, owner: &str) -> Result<i64> {
    Ok(one(c, "SELECT coalesce(max(seq), 0) FROM streams WHERE owner_id = ?1", [owner], |r| r.get(0))?)
}

pub fn next_seq(c: &Connection, owner: &str) -> Result<i64> {
    Ok(one(c, "INSERT INTO streams (owner_id, seq) VALUES (?1, 1) ON CONFLICT (owner_id) DO UPDATE SET seq = streams.seq + 1 RETURNING seq", [owner], |r| r.get(0))?)
}

pub fn insert_event(c: &Connection, owner: &str, seq: i64, payload: &str, when: Time, seen: bool) -> Result<()> {
    run(c, "INSERT INTO events (owner_id, seq, payload, created_at, seen) VALUES (?1, ?2, ?3, ?4, ?5)", params![owner, seq, payload, when.0, seen])?;
    Ok(())
}

pub fn events_since(c: &Connection, owner: &str, seq: i64, limit: i64) -> Result<Vec<(i64, String)>> {
    all(c, "SELECT seq, payload FROM events WHERE owner_id = ?1 AND seq > ?2 ORDER BY seq LIMIT ?3", params![owner, seq, limit], |r| Ok((r.get(0)?, r.get(1)?)))
}

pub fn events_told(c: &Connection, owner: &str, board: &str, after: i64, before: i64, limit: i64) -> Result<Vec<String>> {
    all(
        c,
        "SELECT json_remove(payload, '$.changes') FROM events
         WHERE owner_id = ?1 AND seq > ?2 AND seq < ?3 AND payload ->> 'boardId' = ?4 AND payload ->> 'did' IS NOT NULL ORDER BY seq DESC LIMIT ?5",
        params![owner, after, before, board, limit],
        |r| r.get(0),
    )
}

pub fn events_unseen(c: &Connection, owner: &str, board: &str, limit: i64) -> Result<Vec<String>> {
    all(
        c,
        "SELECT json_remove(payload, '$.changes') FROM events WHERE owner_id = ?1 AND NOT seen AND payload ->> 'boardId' = ?2 ORDER BY seq DESC LIMIT ?3",
        params![owner, board, limit],
        |r| r.get(0),
    )
}

pub fn see_events(c: &Connection, owner: &str, board: &str, s: Seen) -> Result<usize> {
    Ok(run(
        c,
        "UPDATE events SET seen = 1 WHERE owner_id = ?1 AND NOT seen AND seq > ?2 AND seq <= ?3 AND payload ->> 'boardId' = ?4",
        params![owner, s.after, s.through, board],
    )?)
}

// Boards

pub fn boards(c: &Connection, owner: &str) -> Result<Vec<BoardSummary>> {
    all(
        c,
        "SELECT b.id, b.code, b.name, b.color, b.created_at, b.archived_at,
                (SELECT json_group_array(n.cards) FROM (
                    SELECT (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL) AS cards
                    FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL ORDER BY l.position) n)
         FROM boards b WHERE b.owner_id = ?1 AND b.archived_at IS NULL ORDER BY b.created_at, b.id",
        [owner],
        |r| Ok(BoardSummary { board: to_board(r)?, cards_per_list: serde_json::value::RawValue::from_string(r.get(6)?).unwrap() }),
    )
}

fn to_board(r: &Row) -> rusqlite::Result<Board> {
    Ok(Board { id: r.get(0)?, code: r.get(1)?, name: r.get(2)?, color: r.get(3)?, created_at: time(r, 4)?, archived_at: maybe_time(r, 5)? })
}

pub fn board(c: &Connection, owner: &str, id: &str) -> Result<Board> {
    about("board", one(c, "SELECT id, code, name, color, created_at, archived_at FROM boards WHERE owner_id = ?1 AND id = ?2", [owner, id], to_board))
}

pub fn board_by_code(c: &Connection, owner: &str, code: &str) -> Result<Id> {
    about("board", one(c, "SELECT board_id FROM board_codes WHERE owner_id = ?1 AND code = ?2", [owner, code], |r| r.get(0)))
}

pub fn claim_code(c: &Connection, owner: &str, board: &str, code: &str) -> Result<Id> {
    Ok(one(
        c,
        "INSERT INTO board_codes (owner_id, code, board_id) VALUES (?1, ?2, ?3) ON CONFLICT (owner_id, code) DO UPDATE SET board_id = board_codes.board_id RETURNING board_id",
        [owner, code, board],
        |r| r.get(0),
    )?)
}

pub fn update_board(c: &Connection, b: &Board) -> Result<()> {
    run(c, "UPDATE boards SET code = ?2, name = ?3, color = ?4, archived_at = ?5 WHERE id = ?1", params![b.id, b.code, b.name, b.color, at(&b.archived_at)])?;
    Ok(())
}

// Lists

fn to_list(r: &Row) -> rusqlite::Result<List> {
    Ok(List { id: r.get(0)?, board_id: r.get(1)?, name: r.get(2)?, color: r.get(3)?, card_limit: r.get(4)?, collapsed: r.get(5)?, position: r.get(6)?, archived_at: maybe_time(r, 7)? })
}

pub fn lists(c: &Connection, board: &str) -> Result<Vec<List>> {
    all(c, "SELECT id, board_id, name, color, card_limit, collapsed, position, archived_at FROM lists WHERE board_id = ?1 AND archived_at IS NULL ORDER BY position, id", [board], to_list)
}

pub fn list(c: &Connection, owner: &str, id: &str) -> Result<List> {
    about(
        "list",
        one(
            c,
            "SELECT l.id, l.board_id, l.name, l.color, l.card_limit, l.collapsed, l.position, l.archived_at FROM lists l JOIN boards b ON b.id = l.board_id WHERE b.owner_id = ?1 AND l.id = ?2",
            [owner, id],
            to_list,
        ),
    )
}

pub fn insert_list(c: &Connection, l: &List) -> Result<()> {
    about(
        "list",
        run(c, "INSERT INTO lists (id, board_id, name, color, card_limit, collapsed, position) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)", params![l.id, l.board_id, l.name, l.color, l.card_limit, l.collapsed, l.position]),
    )?;
    Ok(())
}

pub fn update_list(c: &Connection, l: &List) -> Result<()> {
    run(
        c,
        "UPDATE lists SET name = ?2, color = ?3, card_limit = ?4, collapsed = ?5, position = ?6, archived_at = ?7 WHERE id = ?1",
        params![l.id, l.name, l.color, l.card_limit, l.collapsed, l.position, at(&l.archived_at)],
    )?;
    Ok(())
}

// Cards

macro_rules! card_columns {
    () => {
        "c.id, b.code || '-' || c.number, c.board_id, c.list_id, c.title, c.description <> '', c.position, c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.archived_at"
    };
}

fn to_card(r: &Row) -> rusqlite::Result<Card> {
    Ok(Card {
        id: r.get(0)?,
        code: r.get(1)?,
        board_id: r.get(2)?,
        list_id: r.get(3)?,
        title: r.get(4)?,
        has_description: r.get(5)?,
        position: r.get(6)?,
        items_done: r.get(7)?,
        items_total: r.get(8)?,
        comments: r.get(9)?,
        attachments: r.get(10)?,
        created_at: time(r, 11)?,
        archived_at: maybe_time(r, 12)?,
    })
}

pub fn cards(c: &Connection, board: &str) -> Result<Vec<Card>> {
    all(
        c,
        concat!(
            "SELECT ",
            card_columns!(),
            " FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
              WHERE c.board_id = ?1 AND c.archived_at IS NULL AND l.archived_at IS NULL ORDER BY c.position, c.id"
        ),
        [board],
        to_card,
    )
}

pub fn card(c: &Connection, owner: &str, id: &str) -> Result<Card> {
    about("card", one(c, concat!("SELECT ", card_columns!(), " FROM cards c JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1 AND c.id = ?2"), [owner, id], to_card))
}

pub fn card_by_code(c: &Connection, owner: &str, code: &str, number: i64) -> Result<Id> {
    about(
        "card",
        one(c, "SELECT c.id FROM board_codes k JOIN cards c ON c.board_id = k.board_id WHERE k.owner_id = ?1 AND k.code = ?2 AND c.number = ?3", params![owner, code, number], |r| r.get(0)),
    )
}

/// Gives the card the next number of its board, and returns its code.
pub fn insert_card(c: &Connection, x: &Card, description: &str) -> Result<String> {
    let (code, n): (String, i64) = one(c, "UPDATE boards SET last_card = last_card + 1 WHERE id = ?1 RETURNING code, last_card", [&x.board_id], |r| Ok((r.get(0)?, r.get(1)?)))?;
    about(
        "card",
        run(
            c,
            "INSERT INTO cards (id, board_id, list_id, title, description, position, created_at, number) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            params![x.id, x.board_id, x.list_id, x.title, description, x.position, x.created_at.0, n],
        ),
    )?;
    Ok(format!("{code}-{n}"))
}

pub fn update_card(c: &Connection, x: &Card) -> Result<()> {
    run(
        c,
        "UPDATE cards SET list_id = ?2, title = ?3, position = ?4, items_done = ?5, items_total = ?6, comment_count = ?7, attachment_count = ?8, archived_at = ?9 WHERE id = ?1",
        params![x.id, x.list_id, x.title, x.position, x.items_done, x.items_total, x.comments, x.attachments, at(&x.archived_at)],
    )?;
    Ok(())
}

pub fn description(c: &Connection, card: &str) -> Result<String> {
    about("card", one(c, "SELECT description FROM cards WHERE id = ?1", [card], |r| r.get(0)))
}

pub fn set_description(c: &Connection, card: &str, text: &str) -> Result<()> {
    run(c, "UPDATE cards SET description = ?2 WHERE id = ?1", [card, text])?;
    Ok(())
}

/// The lowest position above another in a list, or "".
pub fn position_after(c: &Connection, list: &str, pos: &str, except: &str) -> Result<String> {
    Ok(one(c, "SELECT coalesce(min(position), '') FROM cards WHERE list_id = ?1 AND position > ?2 AND id <> ?3 AND archived_at IS NULL", [list, pos, except], |r| r.get(0))?)
}

pub fn last_position(c: &Connection, list: &str, except: &str) -> Result<String> {
    Ok(one(c, "SELECT coalesce(max(position), '') FROM cards WHERE list_id = ?1 AND id <> ?2 AND archived_at IS NULL", [list, except], |r| r.get(0))?)
}

pub fn descriptions(c: &Connection, list: &str) -> Result<Vec<Description>> {
    all(c, "SELECT id, description FROM cards WHERE list_id = ?1 AND archived_at IS NULL AND description <> ''", [list], |r| Ok(Description { card_id: r.get(0)?, text: r.get(1)? }))
}

pub fn find_cards(c: &Connection, owner: &str, board: Option<&str>, words: &str, limit: i64) -> Result<Vec<FoundCard>> {
    all(
        c,
        concat!(
            "SELECT ",
            card_columns!(),
            ", l.name, b.name FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
              WHERE b.owner_id = ?1 AND (?2 IS NULL OR c.board_id = ?2) AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL
                AND NOT EXISTS (SELECT 1 FROM json_each(?3) w
                  WHERE instr(fold(c.title), w.value) = 0 AND instr(fold(c.description), w.value) = 0
                    AND NOT EXISTS (SELECT 1 FROM comments m WHERE m.card_id = c.id AND instr(fold(m.text), w.value) > 0)
                    AND NOT EXISTS (SELECT 1 FROM checklist_items i WHERE i.card_id = c.id AND instr(fold(i.text), w.value) > 0))
              ORDER BY EXISTS (SELECT 1 FROM json_each(?3) w WHERE instr(fold(c.title), w.value) = 0), c.created_at DESC, c.id LIMIT ?4"
        ),
        params![owner, board, words, limit],
        |r| Ok(FoundCard { card: to_card(r)?, list_name: r.get(13)?, board_name: r.get(14)? }),
    )
}

// What is on a card

fn to_checklist(r: &Row) -> rusqlite::Result<Checklist> {
    Ok(Checklist { id: r.get(0)?, card_id: r.get(1)?, name: r.get(2)?, position: r.get(3)? })
}

pub fn checklists(c: &Connection, card: &str) -> Result<Vec<Checklist>> {
    all(c, "SELECT id, card_id, name, position FROM checklists WHERE card_id = ?1 ORDER BY position, id", [card], to_checklist)
}

pub fn checklist(c: &Connection, owner: &str, id: &str) -> Result<Checklist> {
    about(
        "checklist",
        one(c, "SELECT k.id, k.card_id, k.name, k.position FROM checklists k JOIN cards c ON c.id = k.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1 AND k.id = ?2", [owner, id], to_checklist),
    )
}

pub fn insert_checklist(c: &Connection, k: &Checklist) -> Result<()> {
    about("checklist", run(c, "INSERT INTO checklists (id, card_id, name, position) VALUES (?1, ?2, ?3, ?4)", [&k.id, &k.card_id, &k.name, &k.position]))?;
    Ok(())
}

pub fn update_checklist(c: &Connection, k: &Checklist) -> Result<()> {
    run(c, "UPDATE checklists SET name = ?2 WHERE id = ?1", [&k.id, &k.name])?;
    Ok(())
}

pub fn delete_checklist(c: &Connection, id: &str) -> Result<()> {
    run(c, "DELETE FROM checklists WHERE id = ?1", [id])?;
    Ok(())
}

fn to_item(r: &Row) -> rusqlite::Result<Item> {
    Ok(Item { id: r.get(0)?, checklist_id: r.get(1)?, card_id: r.get(2)?, text: r.get(3)?, done: r.get(4)?, position: r.get(5)? })
}

pub fn items(c: &Connection, card: &str) -> Result<Vec<Item>> {
    all(c, "SELECT id, checklist_id, card_id, text, done, position FROM checklist_items WHERE card_id = ?1 ORDER BY position, id", [card], to_item)
}

pub fn item(c: &Connection, owner: &str, id: &str) -> Result<Item> {
    about(
        "checklist item",
        one(
            c,
            "SELECT i.id, i.checklist_id, i.card_id, i.text, i.done, i.position FROM checklist_items i JOIN cards c ON c.id = i.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1 AND i.id = ?2",
            [owner, id],
            to_item,
        ),
    )
}

pub fn insert_item(c: &Connection, i: &Item) -> Result<()> {
    about("checklist item", run(c, "INSERT INTO checklist_items (id, checklist_id, card_id, text, done, position) VALUES (?1, ?2, ?3, ?4, ?5, ?6)", params![i.id, i.checklist_id, i.card_id, i.text, i.done, i.position]))?;
    Ok(())
}

pub fn update_item(c: &Connection, i: &Item) -> Result<()> {
    run(c, "UPDATE checklist_items SET text = ?2, done = ?3 WHERE id = ?1", params![i.id, i.text, i.done])?;
    Ok(())
}

pub fn delete_item(c: &Connection, id: &str) -> Result<()> {
    run(c, "DELETE FROM checklist_items WHERE id = ?1", [id])?;
    Ok(())
}

macro_rules! comment_columns {
    () => {
        "m.id, m.card_id, m.author_name, m.author_automated, m.author_agent, m.author_color, m.author_icon, m.text, m.created_at, m.edited_at"
    };
}

fn to_comment(r: &Row) -> rusqlite::Result<Comment> {
    Ok(Comment {
        id: r.get(0)?,
        card_id: r.get(1)?,
        author: ActorRef { name: r.get(2)?, automated: r.get(3)?, agent_id: r.get(4)?, color: r.get(5)?, icon: r.get(6)? },
        text: r.get(7)?,
        created_at: time(r, 8)?,
        edited_at: maybe_time(r, 9)?,
    })
}

pub fn comments(c: &Connection, card: &str) -> Result<Vec<Comment>> {
    all(c, concat!("SELECT ", comment_columns!(), " FROM comments m WHERE card_id = ?1 ORDER BY created_at, id"), [card], to_comment)
}

pub fn list_comments(c: &Connection, list: &str) -> Result<Vec<Comment>> {
    all(c, concat!("SELECT ", comment_columns!(), " FROM comments m JOIN cards c ON c.id = m.card_id WHERE c.list_id = ?1 AND c.archived_at IS NULL ORDER BY m.created_at, m.id"), [list], to_comment)
}

pub fn comment(c: &Connection, owner: &str, id: &str) -> Result<Comment> {
    about(
        "comment",
        one(c, concat!("SELECT ", comment_columns!(), " FROM comments m JOIN cards c ON c.id = m.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1 AND m.id = ?2"), [owner, id], to_comment),
    )
}

pub fn insert_comment(c: &Connection, m: &Comment) -> Result<()> {
    let a = &m.author;
    about(
        "comment",
        run(
            c,
            "INSERT INTO comments (id, card_id, author_name, author_automated, author_agent, author_color, author_icon, text, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![m.id, m.card_id, a.name, a.automated, a.agent_id, a.color, a.icon, m.text, m.created_at.0],
        ),
    )?;
    Ok(())
}

pub fn update_comment(c: &Connection, m: &Comment) -> Result<()> {
    run(c, "UPDATE comments SET text = ?2, edited_at = ?3 WHERE id = ?1", params![m.id, m.text, at(&m.edited_at)])?;
    Ok(())
}

pub fn delete_comment(c: &Connection, id: &str) -> Result<()> {
    run(c, "DELETE FROM comments WHERE id = ?1", [id])?;
    Ok(())
}

pub fn history(c: &Connection, card: &str, before: Option<&str>) -> Result<Vec<HistoryEntry>> {
    all(
        c,
        "SELECT id, card_id, actor_name, actor_automated, text, at, previous_description IS NOT NULL FROM card_history
         WHERE card_id = ?1 AND (?2 IS NULL OR id < ?2) ORDER BY id DESC LIMIT 50",
        params![card, before],
        |r| {
            Ok(HistoryEntry {
                id: r.get(0)?,
                card_id: r.get(1)?,
                actor: ActorRef { name: r.get(2)?, automated: r.get(3)?, agent_id: None, color: String::new(), icon: String::new() },
                text: r.get(4)?,
                at: time(r, 5)?,
                has_previous: r.get(6)?,
            })
        },
    )
}

pub fn insert_history(c: &Connection, h: &HistoryEntry, previous: Option<&str>) -> Result<()> {
    run(
        c,
        "INSERT INTO card_history (id, card_id, actor_name, actor_automated, text, at, previous_description) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![h.id, h.card_id, h.actor.name, h.actor.automated, h.text, h.at.0, previous],
    )?;
    Ok(())
}

/// Removes all but the newest 100 descriptions kept with the history of a card.
pub fn forget_descriptions(c: &Connection, card: &str) -> Result<()> {
    run(
        c,
        "UPDATE card_history SET previous_description = NULL WHERE card_history.card_id = ?1 AND previous_description IS NOT NULL AND id <= (
             SELECT h.id FROM card_history h WHERE h.card_id = ?1 AND h.previous_description IS NOT NULL ORDER BY h.id DESC LIMIT 1 OFFSET 100)",
        [card],
    )?;
    Ok(())
}

pub fn attachments(c: &Connection, card: &str) -> Result<Vec<Attachment>> {
    all(c, "SELECT id, card_id, name, size, type, has_preview, created_at FROM attachments WHERE card_id = ?1 ORDER BY created_at, id", [card], |r| {
        Ok(Attachment { id: r.get(0)?, card_id: r.get(1)?, name: r.get(2)?, size: r.get(3)?, r#type: r.get(4)?, has_preview: r.get(5)?, created_at: time(r, 6)? })
    })
}

// Who a request comes from

pub struct Agent {
    pub owner: Id,
    pub id: Id,
    pub name: String,
    pub color: String,
    pub icon: String,
    pub last_active: Option<i64>,
    pub read_only: bool,
    pub paused: bool,
}

pub fn agent_by_key(c: &Connection, hash: &[u8]) -> Result<Option<Agent>> {
    Ok(one(c, "SELECT owner_id, id, name, color, icon, last_active_at, read_only, paused FROM agents WHERE key_hash = ?1", [hash], |r| {
        Ok(Agent { owner: r.get(0)?, id: r.get(1)?, name: r.get(2)?, color: r.get(3)?, icon: r.get(4)?, last_active: r.get(5)?, read_only: r.get(6)?, paused: r.get(7)? })
    })
    .optional()?)
}

pub fn touch_agent(c: &Connection, id: &str, now: Time) -> Result<()> {
    run(c, "UPDATE agents SET last_active_at = ?2 WHERE id = ?1", params![id, now.0])?;
    Ok(())
}

pub fn has_session(c: &Connection, token: &str) -> Result<bool> {
    Ok(one(c, "SELECT data FROM sessions WHERE token = ?1 AND expires > ?2", params![token, Time::now().0], |_| Ok(())).optional()?.is_some())
}

/// The one person of this install, and whether they have a password.
pub fn account(c: &Connection) -> Result<Option<(Id, bool)>> {
    Ok(one(c, "SELECT owner_id, password_hash <> '' FROM account", [], |r| Ok((r.get(0)?, r.get(1)?))).optional()?)
}
