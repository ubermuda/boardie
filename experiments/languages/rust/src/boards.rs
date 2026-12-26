//! What can be done to boards, and what follows from it. Every change, its history and its event
//! are saved together.
use crate::error::{Error, Result, conflict, invalid, not_found};
use crate::live::{Hub, Said};
use crate::model::*;
use crate::rules::*;
use crate::store::{self, Db};
use rusqlite::Connection;
use serde::Serialize;
use std::sync::Arc;

#[derive(Clone)]
pub struct Actor {
    pub owner: Id,
    pub agent: Option<Id>,
    pub name: String,
    pub color: String,
    pub icon: String,
    pub read_only: bool,
}

impl Actor {
    pub fn person(owner: Id) -> Actor {
        Actor { owner, agent: None, name: "Owner".into(), color: String::new(), icon: String::new(), read_only: false }
    }
    pub fn automated(&self) -> bool {
        self.agent.is_some()
    }
    fn reference(&self) -> ActorRef {
        ActorRef { name: self.name.clone(), automated: self.automated(), agent_id: self.agent.clone(), color: self.color.clone(), icon: self.icon.clone() }
    }
}

pub struct Boards {
    pub db: Db,
    pub hub: Hub,
}

/// A transaction that changes things, for one actor.
struct Tx<'a> {
    c: &'a Connection,
    actor: &'a Actor,
    client: &'a str,
    said: Vec<Arc<Said>>,
}

/// One change being made: what it is about, and what it does.
#[derive(Default)]
struct Write {
    board: Id,
    card: Id,
    title: String,
    code: String,
    list: Id,
    from: Option<ListRef>,
    comment: Id,
    excerpt: String,
    did: Vec<String>,
    changes: Vec<Change>,
    seen: Option<Seen>,
}

impl Write {
    fn tell(&mut self, text: impl Into<String>) {
        self.did.push(text.into());
    }
    fn set(&mut self, kind: &'static str, id: &str, v: &impl Serialize) -> Result<()> {
        self.changes.push(Change { kind, id: id.into(), value: Some(serde_json::value::to_raw_value(v)?) });
        Ok(())
    }
    fn gone(&mut self, kind: &'static str, id: &str) {
        self.changes.push(Change { kind, id: id.into(), value: None });
    }
    fn set_list(&mut self, l: &List) -> Result<()> {
        self.list = l.id.clone();
        self.set("list", &l.id, l)
    }
    fn about(&mut self, c: &Card) {
        (self.title, self.code, self.list) = (c.title.clone(), c.code.clone(), c.list_id.clone());
    }
    fn set_card(&mut self, c: &Card) -> Result<()> {
        self.about(c);
        self.set("card", &c.id, c)
    }
}

const ARCHIVED_CARD: &str = "This card is archived. Restore it first.";

fn board_id(c: &Connection, owner: &str, r: &str) -> Result<Id> {
    if let Some(id) = parse_id(r) {
        return Ok(id);
    }
    let code = r.to_uppercase();
    if !is_board_code(&code) {
        return invalid(format!("{r:?} is not a valid ID or code."));
    }
    store::board_by_code(c, owner, &code)
}

fn find_board(c: &Connection, owner: &str, r: &str) -> Result<Board> {
    store::board(c, owner, &board_id(c, owner, r)?)
}

fn card_id(c: &Connection, owner: &str, r: &str) -> Result<Id> {
    if let Some(id) = parse_id(r) {
        return Ok(id);
    }
    match card_code(&r.to_uppercase()) {
        Some((board, n)) => store::card_by_code(c, owner, board, n),
        None => invalid(format!("{r:?} is not a valid ID or code.")),
    }
}

fn find_card(c: &Connection, owner: &str, r: &str) -> Result<Card> {
    store::card(c, owner, &card_id(c, owner, r)?)
}

/// Finds a list of a board by its ID or name, and never guesses.
fn pick_list<'a>(all: &'a [List], r: &str) -> Result<&'a List> {
    if let Some(id) = parse_id(r) {
        return all.iter().find(|l| l.id == id).map_or_else(|| not_found("That list isn’t on this board."), Ok);
    }
    let name = r.split_whitespace().collect::<Vec<_>>().join(" ");
    let small = name.to_lowercase();
    let same: Vec<&List> = all.iter().filter(|l| l.name.to_lowercase() == small).collect();
    match same[..] {
        [one] => Ok(one),
        [] => {
            let names: Vec<_> = all.iter().map(|l| format!("“{}”", short(&l.name))).collect();
            not_found(format!("There is no list called “{}” on this board. It has: {}.", short(&name), names.join(", ")))
        }
        _ => {
            let ids: Vec<_> = same.iter().map(|l| l.id.as_str()).collect();
            conflict(format!("More than one list is called “{}”. Use the ID of the one you mean: {}.", short(&name), ids.join(", ")))
        }
    }
}

fn check(p: &Placement) -> Result<()> {
    if p.after.is_some() && p.first {
        return invalid("Say after or first, not both.");
    }
    Ok(())
}

/// The position for a list placed among its siblings, which don't include it.
fn place(siblings: &[List], p: &Placement) -> Result<String> {
    check(p)?;
    let i = match &p.after {
        Some(after) => {
            let after = clean(after);
            match siblings.iter().position(|l| l.id == after) {
                Some(i) => i + 1,
                None => return invalid("The list to place it after isn’t on this board."),
            }
        }
        None if p.first => 0,
        None => siblings.len(),
    };
    between(if i > 0 { &siblings[i - 1].position } else { "" }, siblings.get(i).map_or("", |l| &l.position))
}

fn by(a: &ActorRef) -> String {
    if a.automated { format!(" by {}", a.name) } else { String::new() }
}

impl Tx<'_> {
    /// Makes one change and publishes its event. One that changes nothing publishes nothing.
    fn write<T>(&mut self, event: &str, f: impl FnOnce(&Self, &mut Write) -> Result<T>) -> Result<T> {
        let mut w = Write::default();
        let v = f(self, &mut w)?;
        if w.changes.is_empty() && w.seen.is_none() {
            return Ok(v);
        }
        let seq = store::next_seq(self.c, &self.actor.owner)?;
        let when = Time::now();
        if w.card.is_empty() {
            (w.title, w.code) = Default::default();
        }
        let unseen = self.actor.automated() && !w.board.is_empty() && !w.did.is_empty();
        let e = Event {
            seq,
            r#type: event,
            at: when,
            actor: self.actor.reference(),
            board_id: &w.board,
            card_id: &w.card,
            title: &w.title,
            code: &w.code,
            list_id: &w.list,
            from: w.from,
            did: w.did,
            comment_id: &w.comment,
            excerpt: &w.excerpt,
            client: self.client,
            seen: w.seen,
            changes: w.changes,
        };
        let payload = serde_json::to_string(&e)?;
        store::insert_event(self.c, &self.actor.owner, seq, &payload, when, !unseen)?;
        self.said.push(Arc::new(Said { seq, agents: false, seen: e.seen.is_some(), board: w.board, payload }));
        Ok(v)
    }

    fn owner(&self) -> &str {
        &self.actor.owner
    }

    fn history(&self, w: &mut Write, card: &str, text: String, previous: Option<&str>) -> Result<()> {
        let h = HistoryEntry { id: new_id(), card_id: card.into(), actor: self.actor.reference(), text, at: Time::now(), has_previous: previous.is_some() };
        store::insert_history(self.c, &h, previous)?;
        w.set("history", &h.id, &h)?;
        w.tell(h.text);
        Ok(())
    }

    fn active_board(&self, w: &mut Write, r: &str) -> Result<Board> {
        let b = find_board(self.c, self.owner(), r)?;
        w.board.clone_from(&b.id);
        if b.archived_at.is_some() {
            return conflict("This board is archived. Restore it first.");
        }
        Ok(b)
    }

    fn home_board(&self, w: &mut Write, id: &str) -> Result<()> {
        let b = find_board(self.c, self.owner(), id)?;
        w.board = b.id;
        if b.archived_at.is_some() {
            return conflict("Restore its board first.");
        }
        Ok(())
    }

    fn active_list(&self, w: &mut Write, id: &str) -> Result<List> {
        let l = store::list(self.c, self.owner(), id)?;
        if l.archived_at.is_some() {
            return conflict("This list is archived. Restore it first.");
        }
        self.active_board(w, &l.board_id)?;
        Ok(l)
    }

    fn active_card(&self, w: &mut Write, r: &str) -> Result<Card> {
        let c = find_card(self.c, self.owner(), r)?;
        w.card.clone_from(&c.id);
        w.about(&c);
        if c.archived_at.is_some() {
            return conflict(ARCHIVED_CARD);
        }
        self.active_list(w, &c.list_id)?;
        Ok(c)
    }

    /// The position for a card placed in a list. The card itself is ignored when it is there.
    fn card_position(&self, list: &str, card: &str, p: &Placement) -> Result<String> {
        check(p)?;
        if let Some(after) = &p.after {
            let prev = match find_card(self.c, self.owner(), after) {
                Ok(prev) if prev.list_id == list && prev.archived_at.is_none() && prev.id != card => prev,
                Ok(_) | Err(Error::Known(404, _)) => return invalid("The card to place it after isn’t in that list."),
                Err(e) => return Err(e),
            };
            return between(&prev.position, &store::position_after(self.c, list, &prev.position, card)?);
        }
        if p.first {
            return between("", &store::position_after(self.c, list, "", card)?);
        }
        between(&store::last_position(self.c, list, card)?, "")
    }

    // Boards

    fn update_board(&mut self, id: &str, p: BoardPatch) -> Result<Board> {
        self.write("board.updated", |t, w| {
            let mut b = t.active_board(w, id)?;
            let was = b.clone();
            if let Some(name) = &p.name {
                b.name = line("The board name", name, MAX_NAME)?;
            }
            if let Some(code) = &p.code {
                b.code = clean_code(code)?;
                t.claim(&b.id, &b.code)?;
            }
            if let Some(color) = &p.color {
                b.color = color.name().into();
            }
            if b == was {
                return Ok(b);
            }
            if b.name != was.name {
                w.tell(format!("renamed this board from “{}”", short(&was.name)));
            }
            if b.code != was.code {
                w.tell(format!("changed the code of this board from {} to {}", was.code, b.code));
            }
            if b.color != was.color {
                w.tell("changed the color of this board");
            }
            w.set("board", &b.id, &b)?;
            store::update_board(t.c, &b)?;
            Ok(b)
        })
    }

    /// Gives a board a code. One it had before is still its own.
    fn claim(&self, board: &str, code: &str) -> Result<()> {
        let has = store::claim_code(self.c, self.owner(), board, code)?;
        if has == board {
            return Ok(());
        }
        let b = store::board(self.c, self.owner(), &has)?;
        if b.code == code {
            return conflict(format!("The board “{}” has the code {code}. Choose another one.", short(&b.name)));
        }
        conflict(format!("{code} was the code of the board “{}”, and still leads there. Choose another one.", short(&b.name)))
    }

    fn see(&mut self, id: &str, seen: Seen) -> Result<()> {
        self.write("activity.seen", |t, w| {
            let b = find_board(t.c, t.owner(), id)?;
            if store::see_events(t.c, t.owner(), &b.id, seen)? > 0 {
                (w.board, w.seen) = (b.id, Some(seen));
            }
            Ok(())
        })
    }

    // Lists

    fn create_list(&mut self, board: &str, n: NewList) -> Result<List> {
        let id = or_new(&n.id)?;
        self.write("list.created", |t, w| {
            let b = t.active_board(w, board)?;
            let mut l = List { id, board_id: b.id, name: String::new(), color: String::new(), card_limit: 0, collapsed: false, position: String::new(), archived_at: None };
            apply(&mut l, &ListPatch { name: Some(n.name), color: Some(n.color), card_limit: Some(n.card_limit), collapsed: None })?;
            l.position = place(&store::lists(t.c, &l.board_id)?, &Placement { after: n.after, first: n.first })?;
            w.set_list(&l)?;
            w.tell(format!("added the list {}", short(&l.name)));
            store::insert_list(t.c, &l)?;
            Ok(l)
        })
    }

    fn update_list(&mut self, id: &str, p: ListPatch) -> Result<List> {
        self.write("list.updated", |t, w| {
            let mut l = t.active_list(w, id)?;
            let was = l.clone();
            apply(&mut l, &p)?;
            if l == was {
                return Ok(l);
            }
            if l.name != was.name {
                w.tell(format!("renamed the list {} to {}", short(&was.name), short(&l.name)));
            }
            if l.color != was.color {
                w.tell(format!("changed the color of the list {}", short(&l.name)));
            }
            if l.card_limit != was.card_limit {
                w.tell(format!("changed the card limit of the list {}", short(&l.name)));
            }
            w.set_list(&l)?;
            store::update_list(t.c, &l)?;
            Ok(l)
        })
    }

    fn move_list(&mut self, id: &str, to: Placement) -> Result<List> {
        self.write("list.moved", |t, w| {
            let mut l = t.active_list(w, id)?;
            if to.after.as_deref().is_some_and(|a| clean(a) == l.id) {
                return Ok(l);
            }
            let mut siblings = store::lists(t.c, &l.board_id)?;
            siblings.retain(|x| x.id != l.id);
            l.position = place(&siblings, &to)?;
            w.tell(format!("moved the list {}", short(&l.name)));
            w.set_list(&l)?;
            store::update_list(t.c, &l)?;
            Ok(l)
        })
    }

    fn archive_list(&mut self, id: &str) -> Result<()> {
        self.write("list.archived", |t, w| {
            let mut l = t.active_list(w, id)?;
            l.archived_at = Some(Time::now());
            w.tell(format!("archived the list {}", short(&l.name)));
            w.set_list(&l)?;
            store::update_list(t.c, &l)
        })
    }

    fn restore_list(&mut self, id: &str) -> Result<()> {
        self.write("list.restored", |t, w| {
            let mut l = store::list(t.c, t.owner(), id)?;
            if l.archived_at.is_none() {
                return Ok(());
            }
            t.home_board(w, &l.board_id)?;
            l.position = place(&store::lists(t.c, &l.board_id)?, &Placement::default())?;
            l.archived_at = None;
            w.tell(format!("restored the list {}", short(&l.name)));
            store::update_list(t.c, &l)?;
            w.set_list(&l)?;
            for c in store::cards(t.c, &l.board_id)?.iter().filter(|c| c.list_id == l.id) {
                w.set_card(c)?;
            }
            Ok(())
        })
    }

    // Cards

    fn create_card(&mut self, list: &str, n: NewCard) -> Result<Card> {
        let id = or_new(&n.id)?;
        let title = line("The title", &n.title, MAX_TITLE)?;
        length("The description", &n.description, MAX_DESCRIPTION)?;
        self.write("card.created", |t, w| {
            let l = t.active_list(w, list)?;
            let position = t.card_position(&l.id, &id, &Placement { after: n.after, first: n.first })?;
            let mut c = Card {
                id,
                code: String::new(),
                board_id: l.board_id,
                list_id: l.id,
                title,
                position,
                has_description: !n.description.is_empty(),
                items_done: 0,
                items_total: 0,
                comments: 0,
                attachments: 0,
                created_at: Time::now(),
                archived_at: None,
            };
            w.card.clone_from(&c.id);
            c.code = store::insert_card(t.c, &c, &n.description)?;
            w.set_card(&c)?;
            t.history(w, &c.id, "added this card".into(), None)?;
            Ok(c)
        })
    }

    fn update_card(&mut self, id: &str, p: CardPatch) -> Result<Card> {
        self.write("card.updated", |t, w| {
            let mut c = t.active_card(w, id)?;
            if let Some(title) = &p.title {
                let title = line("The title", title, MAX_TITLE)?;
                if title != c.title {
                    let was = std::mem::replace(&mut c.title, title);
                    store::update_card(t.c, &c)?;
                    t.history(w, &c.id, format!("renamed this card from “{}”", short(&was)), None)?;
                }
            }
            let mut description = p.description;
            if !p.replace.is_empty() {
                if description.is_some() {
                    return invalid("Give a new description or what to replace in it, not both.");
                }
                let mut text = store::description(t.c, &c.id)?;
                for r in &p.replace {
                    text = replaced(&text, r)?;
                }
                description = Some(text);
            }
            if let Some(text) = description {
                t.describe(w, &mut c, &text)?;
            }
            if !w.changes.is_empty() {
                w.set_card(&c)?;
            }
            Ok(c)
        })
    }

    /// Changes a card's description and keeps the earlier one.
    fn describe(&self, w: &mut Write, c: &mut Card, text: &str) -> Result<()> {
        length("The description", text, MAX_DESCRIPTION)?;
        let was = store::description(self.c, &c.id)?;
        if was == text {
            return Ok(());
        }
        store::set_description(self.c, &c.id, text)?;
        c.has_description = !text.is_empty();
        w.set("description", &c.id, &Description { card_id: c.id.clone(), text: text.into() })?;
        w.excerpt = changed_part(&was, text);
        if was.is_empty() {
            return self.history(w, &c.id, "added a description".into(), None);
        }
        let verb = if text.is_empty() { "removed the description" } else { "changed the description" };
        self.history(w, &c.id, verb.into(), Some(&was))?;
        store::forget_descriptions(self.c, &c.id)
    }

    /// Moves a card to another list of the same board, or within its own when none is given.
    fn move_card(&mut self, id: &str, list: &str, mut to: Placement) -> Result<Card> {
        self.write("card.moved", |t, w| {
            let mut c = t.active_card(w, id)?;
            let l = match (list, parse_id(list)) {
                ("", _) => t.active_list(w, &c.list_id)?,
                (_, Some(id)) => t.active_list(w, &id)?,
                (name, None) => {
                    let id = pick_list(&store::lists(t.c, &c.board_id)?, name)?.id.clone();
                    t.active_list(w, &id)?
                }
            };
            if l.board_id != c.board_id {
                return invalid("Cards can only move to a list on the same board.");
            }
            if let Some(after) = &mut to.after {
                *after = card_id(t.c, t.owner(), after)?;
                if *after == c.id {
                    return Ok(c);
                }
            }
            c.position = t.card_position(&l.id, &c.id, &to)?;
            let moved = c.list_id != l.id;
            if moved {
                let was = store::list(t.c, t.owner(), &c.list_id)?;
                w.from = Some(ListRef { id: was.id, name: was.name });
            }
            c.list_id = l.id;
            store::update_card(t.c, &c)?;
            w.set_card(&c)?;
            if moved {
                t.history(w, &c.id, format!("moved this card to {}", l.name), None)?;
            }
            Ok(c)
        })
    }

    fn archive_card(&mut self, id: &str) -> Result<()> {
        self.write("card.archived", |t, w| {
            let mut c = t.active_card(w, id)?;
            c.archived_at = Some(Time::now());
            w.set_card(&c)?;
            store::update_card(t.c, &c)?;
            t.history(w, &c.id, "archived this card".into(), None)
        })
    }

    /// Puts a card back at the end of its list, or of the first one when that is gone.
    fn restore_card(&mut self, id: &str) -> Result<()> {
        self.write("card.restored", |t, w| {
            let mut c = find_card(t.c, t.owner(), id)?;
            if c.archived_at.is_none() {
                return Ok(());
            }
            w.card.clone_from(&c.id);
            w.about(&c);
            t.home_board(w, &c.board_id)?;
            let lists = store::lists(t.c, &c.board_id)?;
            if !lists.iter().any(|l| l.id == c.list_id) {
                c.list_id = match lists.first() {
                    Some(l) => l.id.clone(),
                    None => {
                        let l = List { id: new_id(), board_id: c.board_id.clone(), name: "To do".into(), color: "none".into(), card_limit: 0, collapsed: false, position: between("", "")?, archived_at: None };
                        store::insert_list(t.c, &l)?;
                        w.set("list", &l.id, &l)?;
                        l.id
                    }
                };
            }
            c.position = t.card_position(&c.list_id, &c.id, &Placement::default())?;
            c.archived_at = None;
            w.set_card(&c)?;
            store::update_card(t.c, &c)?;
            t.history(w, &c.id, "restored this card".into(), None)
        })
    }

    fn change_one(&mut self, ch: CardChange) -> Result<(Id, Option<Comment>)> {
        let mut id = None;
        let to = Placement { after: ch.after, first: ch.first };
        if ch.title.is_some() || ch.description.is_some() || !ch.replace.is_empty() {
            id = Some(self.update_card(&ch.card_id, CardPatch { title: ch.title, description: ch.description, replace: ch.replace })?.id);
        }
        if !ch.list_id.is_empty() || to != Placement::default() {
            id = Some(self.move_card(&ch.card_id, &ch.list_id, to)?.id);
        }
        let mut said = None;
        if let Some(text) = &ch.comment {
            let m = self.create_comment(&ch.card_id, &None, text)?;
            id = Some(m.card_id.clone());
            said = Some(m);
        }
        match id {
            Some(id) => Ok((id, said)),
            None => invalid("Say what to change."),
        }
    }

    fn update_cards(&mut self, all: Vec<CardChange>) -> Result<Vec<ChangedCard>> {
        let several = all.len() > 1;
        let mut changed: Vec<(Id, Vec<Comment>)> = vec![];
        for ch in all {
            let named = ch.card_id.clone();
            let (id, said) = self.change_one(ch).map_err(|e| match e {
                Error::Known(status, m) if several => Error::Known(status, format!("{named}: {m} No card was changed.")),
                e => e,
            })?;
            let at = changed.iter().position(|c| c.0 == id).unwrap_or_else(|| {
                changed.push((id, vec![]));
                changed.len() - 1
            });
            changed[at].1.extend(said);
        }
        // A later change can be about the same card, so they are read at the end.
        let read = |(id, comments): (Id, _)| {
            let card = store::card(self.c, self.owner(), &id)?;
            let list_name = store::list(self.c, self.owner(), &card.list_id)?.name;
            Ok(ChangedCard { card, list_name, comments })
        };
        changed.into_iter().map(read).collect()
    }

    // Checklists

    /// Updates the checklist numbers on the front of a card.
    fn recount(&self, w: &mut Write, mut c: Card) -> Result<()> {
        let items = store::items(self.c, &c.id)?;
        let (done, total) = (items.iter().filter(|i| i.done).count() as i64, items.len() as i64);
        if (c.items_done, c.items_total) == (done, total) {
            return Ok(());
        }
        (c.items_done, c.items_total) = (done, total);
        w.set_card(&c)?;
        store::update_card(self.c, &c)
    }

    fn create_checklist(&mut self, card: &str, n: NewChecklist) -> Result<Checklist> {
        let id = or_new(&n.id)?;
        let name = line("The checklist name", &n.name, MAX_NAME)?;
        self.write("checklist.created", |t, w| {
            let c = t.active_card(w, card)?;
            let position = between(store::checklists(t.c, &c.id)?.last().map_or("", |k| &k.position), "")?;
            let k = Checklist { id, card_id: c.id, name, position };
            store::insert_checklist(t.c, &k)?;
            w.set("checklist", &k.id, &k)?;
            t.history(w, &k.card_id, format!("added the checklist {}", short(&k.name)), None)?;
            Ok(k)
        })
    }

    fn rename_checklist(&mut self, id: &str, name: &str) -> Result<Checklist> {
        let name = line("The checklist name", name, MAX_NAME)?;
        self.write("checklist.updated", |t, w| {
            let mut k = store::checklist(t.c, t.owner(), id)?;
            t.active_card(w, &k.card_id)?;
            if k.name == name {
                return Ok(k);
            }
            let was = std::mem::replace(&mut k.name, name);
            w.set("checklist", &k.id, &k)?;
            store::update_checklist(t.c, &k)?;
            t.history(w, &k.card_id, format!("renamed the checklist {} to {}", short(&was), short(&k.name)), None)?;
            Ok(k)
        })
    }

    fn delete_checklist(&mut self, id: &str) -> Result<()> {
        self.write("checklist.deleted", |t, w| {
            let k = store::checklist(t.c, t.owner(), id)?;
            let c = t.active_card(w, &k.card_id)?;
            store::delete_checklist(t.c, &k.id)?;
            w.gone("checklist", &k.id);
            t.recount(w, c)?;
            t.history(w, &k.card_id, format!("removed the checklist {}", short(&k.name)), None)
        })
    }

    fn create_item(&mut self, checklist: &str, n: NewText) -> Result<Item> {
        let id = or_new(&n.id)?;
        let text = line("The item", &n.text, MAX_ITEM)?;
        self.write("item.created", |t, w| {
            let k = store::checklist(t.c, t.owner(), checklist)?;
            let c = t.active_card(w, &k.card_id)?;
            let items = store::items(t.c, &c.id)?;
            let last = items.iter().filter(|i| i.checklist_id == k.id).map(|i| i.position.as_str()).max().unwrap_or("");
            let i = Item { id, checklist_id: k.id, card_id: c.id.clone(), text, done: false, position: between(last, "")? };
            store::insert_item(t.c, &i)?;
            w.set("item", &i.id, &i)?;
            t.recount(w, c)?;
            t.history(w, &i.card_id, format!("added “{}” to {}", short(&i.text), short(&k.name)), None)?;
            Ok(i)
        })
    }

    fn update_item(&mut self, id: &str, p: ItemPatch) -> Result<Item> {
        self.write("item.updated", |t, w| {
            let mut i = store::item(t.c, t.owner(), id)?;
            let c = t.active_card(w, &i.card_id)?;
            let text = match &p.text {
                Some(text) => line("The item", text, MAX_ITEM)?,
                None => i.text.clone(),
            };
            let was = std::mem::replace(&mut i.text, text);
            let was_done = i.done;
            i.done = p.done.unwrap_or(was_done);
            if i.text == was && i.done == was_done {
                return Ok(i);
            }
            store::update_item(t.c, &i)?;
            w.set("item", &i.id, &i)?;
            t.recount(w, c)?;
            if i.text != was {
                t.history(w, &i.card_id, format!("changed the item “{}” to “{}”", short(&was), short(&i.text)), None)?;
            }
            if i.done != was_done {
                t.history(w, &i.card_id, format!("{} “{}”", if i.done { "ticked" } else { "unticked" }, short(&i.text)), None)?;
            }
            Ok(i)
        })
    }

    fn delete_item(&mut self, id: &str) -> Result<()> {
        self.write("item.deleted", |t, w| {
            let i = store::item(t.c, t.owner(), id)?;
            let c = t.active_card(w, &i.card_id)?;
            store::delete_item(t.c, &i.id)?;
            w.gone("item", &i.id);
            t.recount(w, c)?;
            t.history(w, &i.card_id, format!("removed the item “{}”", short(&i.text)), None)
        })
    }

    // Comments

    fn create_comment(&mut self, card: &str, chosen: &Option<Id>, text: &str) -> Result<Comment> {
        let id = or_new(chosen)?;
        let text = comment(text)?;
        self.write("comment.created", |t, w| {
            let mut c = t.active_card(w, card)?;
            let m = Comment { id, card_id: c.id.clone(), author: t.actor.reference(), text, created_at: Time::now(), edited_at: None };
            store::insert_comment(t.c, &m)?;
            c.comments += 1;
            (w.comment, w.excerpt) = (m.id.clone(), excerpt(&m.text));
            w.set("comment", &m.id, &m)?;
            w.set_card(&c)?;
            store::update_card(t.c, &c)?;
            t.history(w, &c.id, "commented".into(), None)?;
            Ok(m)
        })
    }

    fn update_comment(&mut self, id: &str, text: &str) -> Result<Comment> {
        let text = comment(text)?;
        self.write("comment.updated", |t, w| {
            let mut m = store::comment(t.c, t.owner(), id)?;
            t.active_card(w, &m.card_id)?;
            if m.text == text {
                return Ok(m);
            }
            (m.text, m.edited_at) = (text, Some(Time::now()));
            (w.comment, w.excerpt) = (m.id.clone(), excerpt(&m.text));
            w.set("comment", &m.id, &m)?;
            store::update_comment(t.c, &m)?;
            t.history(w, &m.card_id, format!("edited a comment{}", by(&m.author)), None)?;
            Ok(m)
        })
    }

    fn delete_comment(&mut self, id: &str) -> Result<()> {
        self.write("comment.deleted", |t, w| {
            let m = store::comment(t.c, t.owner(), id)?;
            let mut c = t.active_card(w, &m.card_id)?;
            store::delete_comment(t.c, &m.id)?;
            c.comments -= 1;
            w.comment.clone_from(&m.id);
            w.gone("comment", &m.id);
            w.set_card(&c)?;
            store::update_card(t.c, &c)?;
            t.history(w, &c.id, format!("deleted a comment{}", by(&m.author)), None)
        })
    }
}

fn apply(l: &mut List, p: &ListPatch) -> Result<()> {
    if let Some(name) = &p.name {
        l.name = line("The list name", name, MAX_NAME)?;
    }
    if let Some(color) = &p.color {
        l.color = color.name().into();
    }
    if let Some(limit) = p.card_limit {
        if !(0..=MAX_CARD_LIMIT).contains(&limit) {
            return invalid(format!("The card limit must be between 0 and {MAX_CARD_LIMIT}. 0 means no limit."));
        }
        l.card_limit = limit;
    }
    if let Some(collapsed) = p.collapsed {
        l.collapsed = collapsed;
    }
    Ok(())
}

fn replaced(text: &str, r: &Replacement) -> Result<String> {
    if r.old.is_empty() {
        return invalid("Say which text to replace.");
    }
    match text.matches(&r.old).count() {
        0 => conflict(format!("The description doesn’t have the text “{}”. It may have changed, so read the card again.", short(&r.old))),
        1 => Ok(text.replacen(&r.old, &r.new, 1)),
        n => conflict(format!("The description has the text “{}” {n} times. Give more of the text around it.", short(&r.old))),
    }
}

/// What to read of a board besides the front of its cards.
#[derive(Default)]
pub struct Part {
    pub lists: Vec<String>,
    pub descriptions: bool,
    pub comments: bool,
}

fn read_board(c: &Connection, owner: &str, id: &str, p: &Part) -> Result<BoardView> {
    let board = find_board(c, owner, id)?;
    let seq = store::last_seq(c, owner)?;
    let lists = store::lists(c, &board.id)?;
    let cards = store::cards(c, &board.id)?;
    let mut v = BoardView { seq, board, lists, cards, descriptions: vec![], comments: vec![] };
    if !p.lists.is_empty() {
        let mut chosen: Vec<List> = vec![];
        for r in &p.lists {
            let l = pick_list(&v.lists, r)?;
            if !chosen.contains(l) {
                chosen.push(l.clone());
            }
        }
        v.cards.retain(|c| chosen.iter().any(|l| l.id == c.list_id));
        v.lists = chosen;
    }
    for l in &v.lists {
        if p.descriptions {
            v.descriptions.append(&mut store::descriptions(c, &l.id)?);
        }
        if p.comments {
            v.comments.append(&mut store::list_comments(c, &l.id)?);
        }
    }
    Ok(v)
}

fn read_card(c: &Connection, owner: &str, id: &str) -> Result<CardView> {
    let card = find_card(c, owner, id)?;
    Ok(CardView {
        seq: store::last_seq(c, owner)?,
        list_name: store::list(c, owner, &card.list_id)?.name,
        description: store::description(c, &card.id)?,
        checklists: store::checklists(c, &card.id)?,
        items: store::items(c, &card.id)?,
        comments: store::comments(c, &card.id)?,
        history: store::history(c, &card.id, None)?,
        attachments: store::attachments(c, &card.id)?,
        card,
    })
}

/// What a page starts with, besides who is looking.
pub enum Start {
    Boards(Vec<BoardSummary>),
    Board(Box<BoardView>),
    Card(Box<CardView>, Box<BoardView>),
    Nothing,
}

/// A change as somebody asked for it, and the last event that came of it.
pub struct Done<T> {
    pub value: T,
    pub seq: i64,
}

impl Boards {
    fn change<T>(&self, actor: &Actor, client: &str, f: impl FnOnce(&mut Tx) -> Result<T>) -> Result<Done<T>> {
        let c = self.db.write.lock().unwrap_or_else(|e| e.into_inner());
        c.prepare_cached("BEGIN IMMEDIATE")?.execute([])?;
        let mut t = Tx { c: &c, actor, client, said: vec![] };
        match f(&mut t) {
            Ok(value) => {
                let said = t.said;
                if let Err(e) = c.prepare_cached("COMMIT")?.execute([]) {
                    c.execute_batch("ROLLBACK")?;
                    return Err(e.into());
                }
                let seq = said.last().map_or(0, |s| s.seq);
                // Still under the lock, so events are told in order.
                said.into_iter().for_each(|s| self.hub.tell(s));
                Ok(Done { value, seq })
            }
            Err(e) => {
                c.prepare_cached("ROLLBACK")?.execute([])?;
                Err(e)
            }
        }
    }

    pub fn boards(&self, a: &Actor) -> Result<Vec<BoardSummary>> {
        self.db.snapshot(|c| store::boards(c, &a.owner))
    }
    pub fn board_id(&self, a: &Actor, r: &str) -> Result<Id> {
        self.db.snapshot(|c| board_id(c, &a.owner, r))
    }
    pub fn board(&self, a: &Actor, id: &str, p: &Part) -> Result<BoardView> {
        self.db.snapshot(|c| read_board(c, &a.owner, id, p))
    }
    pub fn card(&self, a: &Actor, id: &str) -> Result<CardView> {
        self.db.snapshot(|c| read_card(c, &a.owner, id))
    }
    pub fn history(&self, a: &Actor, card: &str, before: Option<&str>) -> Result<Vec<HistoryEntry>> {
        self.db.snapshot(|c| store::history(c, &find_card(c, &a.owner, card)?.id, before))
    }

    /// The newest 500 events of a board, in order.
    pub fn activity(&self, a: &Actor, id: &str, unseen: bool, after: i64, before: i64) -> Result<Activity> {
        self.db.snapshot(|c| {
            let b = find_board(c, &a.owner, id)?;
            let seq = store::last_seq(c, &a.owner)?;
            let rows = if unseen { store::events_unseen(c, &a.owner, &b.id, 500)? } else { store::events_told(c, &a.owner, &b.id, after, if before == 0 { i64::MAX } else { before }, 500)? };
            let mut events = Vec::with_capacity(rows.len());
            for r in rows.iter().rev() {
                let mut e: serde_json::Value = serde_json::from_str(r)?;
                e["changes"] = serde_json::Value::Array(vec![]);
                events.push(e);
            }
            Ok(Activity { seq, events })
        })
    }

    pub fn find_cards(&self, a: &Actor, board: &str, text: &str) -> Result<Found> {
        let text = line("The text to find", text, MAX_NAME)?.to_lowercase();
        let words: Vec<&str> = text.split(' ').collect();
        if words.len() > 10 {
            return invalid("Use at most 10 words.");
        }
        self.db.snapshot(|c| {
            let on = if board.is_empty() { None } else { Some(find_board(c, &a.owner, board)?.id) };
            let mut cards = store::find_cards(c, &a.owner, on.as_deref(), &serde_json::to_string(&words)?, 26)?;
            let more = cards.len() > 25;
            cards.truncate(25);
            Ok(Found { cards, more })
        })
    }

    /// What a page shows: the start, a board or a card, by the code in its address.
    pub fn start(&self, a: &Actor, path: &str) -> Result<(i64, Start)> {
        self.db.snapshot(|c| {
            let seq = store::last_seq(c, &a.owner)?;
            let code = path.strip_prefix("/b/").unwrap_or("");
            let upper = code.to_uppercase();
            let start = if path == "/" {
                Start::Boards(store::boards(c, &a.owner)?)
            } else if is_board_code(&upper) {
                Start::Board(Box::new(read_board(c, &a.owner, code, &Part::default())?))
            } else if card_code(&upper).is_some() {
                let card = read_card(c, &a.owner, code)?;
                let board = read_board(c, &a.owner, &card.card.board_id, &Part::default())?;
                Start::Card(Box::new(card), Box::new(board))
            } else if path.starts_with("/b/") {
                return not_found("There is nothing at this address.");
            } else {
                Start::Nothing
            };
            Ok((seq, start))
        })
    }

    pub fn update_board(&self, a: &Actor, client: &str, id: &str, p: BoardPatch) -> Result<Done<Board>> {
        self.change(a, client, |t| t.update_board(id, p))
    }
    pub fn see(&self, a: &Actor, client: &str, id: &str, s: Seen) -> Result<Done<()>> {
        self.change(a, client, |t| t.see(id, s))
    }
    pub fn create_list(&self, a: &Actor, client: &str, board: &str, n: NewList) -> Result<Done<List>> {
        self.change(a, client, |t| t.create_list(board, n))
    }
    pub fn update_list(&self, a: &Actor, client: &str, id: &str, p: ListPatch) -> Result<Done<List>> {
        self.change(a, client, |t| t.update_list(id, p))
    }
    pub fn move_list(&self, a: &Actor, client: &str, id: &str, to: Placement) -> Result<Done<List>> {
        self.change(a, client, |t| t.move_list(id, to))
    }
    pub fn archive_list(&self, a: &Actor, client: &str, id: &str) -> Result<Done<()>> {
        self.change(a, client, |t| t.archive_list(id))
    }
    pub fn restore_list(&self, a: &Actor, client: &str, id: &str) -> Result<Done<()>> {
        self.change(a, client, |t| t.restore_list(id))
    }
    pub fn create_card(&self, a: &Actor, client: &str, list: &str, n: NewCard) -> Result<Done<Card>> {
        self.change(a, client, |t| t.create_card(list, n))
    }
    pub fn update_card(&self, a: &Actor, client: &str, id: &str, p: CardPatch) -> Result<Done<Card>> {
        self.change(a, client, |t| t.update_card(id, p))
    }
    pub fn update_cards(&self, a: &Actor, client: &str, all: Vec<CardChange>) -> Result<Done<Vec<ChangedCard>>> {
        self.change(a, client, |t| t.update_cards(all))
    }
    pub fn move_card(&self, a: &Actor, client: &str, id: &str, m: MoveCard) -> Result<Done<Card>> {
        self.change(a, client, |t| t.move_card(id, &m.list_id, Placement { after: m.after, first: m.first }))
    }
    pub fn archive_card(&self, a: &Actor, client: &str, id: &str) -> Result<Done<()>> {
        self.change(a, client, |t| t.archive_card(id))
    }
    pub fn restore_card(&self, a: &Actor, client: &str, id: &str) -> Result<Done<()>> {
        self.change(a, client, |t| t.restore_card(id))
    }
    pub fn create_checklist(&self, a: &Actor, client: &str, card: &str, n: NewChecklist) -> Result<Done<Checklist>> {
        self.change(a, client, |t| t.create_checklist(card, n))
    }
    pub fn rename_checklist(&self, a: &Actor, client: &str, id: &str, n: Name) -> Result<Done<Checklist>> {
        self.change(a, client, |t| t.rename_checklist(id, &n.name))
    }
    pub fn delete_checklist(&self, a: &Actor, client: &str, id: &str) -> Result<Done<()>> {
        self.change(a, client, |t| t.delete_checklist(id))
    }
    pub fn create_item(&self, a: &Actor, client: &str, checklist: &str, n: NewText) -> Result<Done<Item>> {
        self.change(a, client, |t| t.create_item(checklist, n))
    }
    pub fn update_item(&self, a: &Actor, client: &str, id: &str, p: ItemPatch) -> Result<Done<Item>> {
        self.change(a, client, |t| t.update_item(id, p))
    }
    pub fn delete_item(&self, a: &Actor, client: &str, id: &str) -> Result<Done<()>> {
        self.change(a, client, |t| t.delete_item(id))
    }
    pub fn create_comment(&self, a: &Actor, client: &str, card: &str, n: NewText) -> Result<Done<Comment>> {
        self.change(a, client, |t| t.create_comment(card, &n.id, &n.text))
    }
    pub fn update_comment(&self, a: &Actor, client: &str, id: &str, n: Text) -> Result<Done<Comment>> {
        self.change(a, client, |t| t.update_comment(id, &n.text))
    }
    pub fn delete_comment(&self, a: &Actor, client: &str, id: &str) -> Result<Done<()>> {
        self.change(a, client, |t| t.delete_comment(id))
    }
}
