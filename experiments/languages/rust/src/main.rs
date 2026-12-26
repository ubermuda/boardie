//! The core of Boardie's server in Rust: boards, cards, what is on them, and live updates, for the
//! same database, API, and web app as the Go server. An experiment, see ../README.md.
mod boards;
mod error;
mod live;
mod model;
mod rules;
mod store;
mod web;

use axum::body::{Body, Bytes};
use axum::extract::{Request, State};
use axum::http::{HeaderMap, HeaderValue, Method, StatusCode, header};
use axum::response::Response;
use base64::prelude::*;
use boards::{Actor, Boards, Done, Part, Start};
use error::{Error, Result, forbidden, invalid, unauthorized};
use live::Said;
use model::*;
use serde::Serialize;
use serde::de::DeserializeOwned;
use sha2::{Digest, Sha256};
use std::io::Write as _;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{broadcast, watch};
use tokio::time::Instant;

const VERSION: &str = "dev";
const PREFIX: &str = "/api/v1";
const HEARTBEAT: Duration = Duration::from_secs(15);
const MAX_BODY: usize = 1 << 20;

struct App {
    boards: Boards,
    web: web::Web,
    stopping: watch::Receiver<bool>,
}

fn setting(name: &str) -> Option<String> {
    std::env::var(format!("BOARDIE_{name}")).ok()
}

fn main() {
    let url = setting("URL").expect("BOARDIE_URL is required");
    let database = setting("DATABASE_URL").expect("BOARDIE_DATABASE_URL is required");
    let path = database.strip_prefix("sqlite:").expect("only SQLite");
    let listen = setting("LISTEN").unwrap_or(":8080".into());
    let listen = if listen.starts_with(':') { format!("0.0.0.0{listen}") } else { listen };
    let (stop, stopping) = watch::channel(false);
    let app = Arc::new(App { boards: Boards { db: store::Db::open(path).expect("opening the database"), hub: live::Hub::new() }, web: web::Web::new(url.trim_end_matches('/')), stopping });
    // Queries run on their own threads. More than there are connections would only wait.
    tokio::runtime::Builder::new_multi_thread().max_blocking_threads(8).enable_all().build().unwrap().block_on(async {
        let listener = tokio::net::TcpListener::bind(&listen).await.expect("listening");
        let router = axum::Router::new().fallback(handle).with_state(app);
        axum::serve(axum::serve::ListenerExt::tap_io(listener, |s| drop(s.set_nodelay(true))), router)
            .with_graceful_shutdown(async move {
                let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()).unwrap();
                tokio::select! { _ = term.recv() => {}, _ = tokio::signal::ctrl_c() => {} }
                stop.send_replace(true);
            })
            .await
            .unwrap();
    });
}

fn text<'a>(h: &'a HeaderMap, name: &str) -> &'a str {
    h.get(name).and_then(|v| v.to_str().ok()).unwrap_or("")
}

async fn handle(State(app): State<Arc<App>>, r: Request) -> Response {
    let (head, body) = r.into_parts();
    let path = head.uri.path();
    let mut out = if path == "/healthz" {
        Response::new("ok".into())
    } else if path == "/api/v1/events" && head.method == Method::GET {
        events(app, head.headers, head.uri.query().unwrap_or("").to_string()).await
    } else if path.starts_with("/api/") || is_page(path) {
        match axum::body::to_bytes(body, MAX_BODY).await {
            Ok(body) => blocking(move || answer(&app, &head.method, head.uri.path(), head.uri.query().unwrap_or(""), &head.headers, &body)).await,
            Err(_) => failure(&Error::Known(413, "The request is too large.".into())),
        }
    } else {
        file(&app, path, text(&head.headers, "accept-encoding"))
    };
    let h = out.headers_mut();
    h.insert(header::X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    h.insert(header::REFERRER_POLICY, HeaderValue::from_static("same-origin"));
    h.insert(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY"));
    h.insert("cross-origin-opener-policy", HeaderValue::from_static("same-origin"));
    out
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

fn is_page(p: &str) -> bool {
    matches!(p, "/" | "/archive" | "/settings" | "/setup" | "/sign-in" | "/reset" | "/approve") || p.starts_with("/b/") || p.starts_with("/settings/")
}

// Who a request comes from

struct Visitor {
    actor: Option<Actor>,
    signed_in: bool,
    /// Why a key was refused.
    failed: Option<Error>,
}

fn identify(app: &App, h: &HeaderMap) -> Result<Visitor> {
    let authorization = text(h, "authorization");
    if !authorization.is_empty() {
        let key = authorization.split_once(' ').filter(|(s, _)| s.eq_ignore_ascii_case("bearer")).map_or("", |(_, k)| k.trim());
        return match check_key(app, key) {
            Ok(a) => Ok(Visitor { actor: Some(a), signed_in: false, failed: None }),
            Err(e @ Error::Known(..)) => Ok(Visitor { actor: None, signed_in: false, failed: Some(e) }),
            Err(e) => Err(e),
        };
    }
    let token = text(h, "cookie").split(';').find_map(|c| c.trim().strip_prefix("boardie="));
    let Some(token) = token else { return Ok(Visitor { actor: None, signed_in: false, failed: None }) };
    let token = BASE64_URL_SAFE_NO_PAD.encode(Sha256::digest(token));
    let owner = app.boards.db.snapshot(|c| if store::has_session(c, &token)? { store::account(c) } else { Ok(None) })?;
    Ok(Visitor { signed_in: owner.is_some(), actor: owner.map(|(id, _)| Actor::person(id)), failed: None })
}

fn check_key(app: &App, key: &str) -> Result<Actor> {
    if !key.starts_with("kb_") {
        return unauthorized("This access has ended. Connect again.");
    }
    let Some(g) = app.boards.db.snapshot(|c| store::agent_by_key(c, &Sha256::digest(key)))? else {
        return unauthorized("This key doesn’t work. It may have been disconnected.");
    };
    if g.paused {
        return forbidden("The owner has paused your access. Only they can resume it, in Settings, under “Agents and scripts”.");
    }
    let now = Time::now();
    if g.last_active.is_none_or(|t| now.0 - t > 60_000_000) {
        store::touch_agent(&app.boards.db.write.lock().unwrap_or_else(|e| e.into_inner()), &g.id, now)?;
    }
    Ok(Actor { owner: g.owner, agent: Some(g.id), name: g.name, color: g.color, icon: g.icon, read_only: g.read_only })
}

// Answers

struct Reply {
    status: u16,
    kind: &'static str,
    body: Vec<u8>,
    seq: i64,
}

fn json(v: &impl Serialize) -> Result<Reply> {
    Ok(Reply { status: 200, kind: "application/json", body: serde_json::to_vec(v)?, seq: 0 })
}

fn saved<T: Serialize>(d: Done<T>) -> Result<Reply> {
    Ok(Reply { seq: d.seq, ..json(&d.value)? })
}

fn done(d: Done<()>) -> Result<Reply> {
    Ok(Reply { status: 204, kind: "", body: vec![], seq: d.seq })
}

fn take<T: DeserializeOwned>(body: &[u8]) -> Result<T> {
    if body.is_empty() {
        return Err(Error::Known(400, "request body is required".into()));
    }
    serde_json::from_slice(body).map_err(|e| Error::Unfit(if e.is_data() { 422 } else { 400 }, e.to_string()))
}

fn failure(e: &Error) -> Response {
    let (status, detail, wrong) = match e {
        Error::Known(s, m) => (*s, m.as_str(), None),
        Error::Unfit(s, m) => (*s, "validation failed", Some(m)),
        Error::Internal(m) => {
            eprintln!("a request failed: {m}");
            (500, "Something went wrong on the server. Try again.", None)
        }
    };
    #[derive(Serialize)]
    struct Wrong<'a> {
        message: &'a str,
    }
    #[derive(Serialize)]
    struct Problem<'a> {
        title: &'a str,
        status: u16,
        detail: &'a str,
        #[serde(skip_serializing_if = "Option::is_none")]
        errors: Option<[Wrong<'a>; 1]>,
    }
    let title = StatusCode::from_u16(status).unwrap().canonical_reason().unwrap_or("");
    let body = serde_json::to_vec(&Problem { title, status, detail, errors: wrong.map(|m| [Wrong { message: m }]) }).unwrap();
    let mut r = Response::builder().status(status).header("content-type", "application/problem+json");
    if status == 401 {
        r = r.header("www-authenticate", "Bearer");
    }
    r.body(body.into()).unwrap()
}

fn answer(app: &App, method: &Method, path: &str, query: &str, h: &HeaderMap, body: &[u8]) -> Response {
    let r = match path.strip_prefix(PREFIX) {
        Some(rest) => api(app, method, rest, query, h, body),
        None if is_page(path) => page(app, path, h),
        None => error::not_found("There is nothing at this address."),
    };
    let r = match r {
        Ok(r) => r,
        Err(e) => return failure(&e),
    };
    let mut out = Response::builder().status(r.status).header("vary", "Accept-Encoding");
    if !r.kind.is_empty() {
        out = out.header("content-type", r.kind);
    }
    if r.seq > 0 {
        out = out.header("boardie-seq", r.seq);
    }
    if r.kind.starts_with("text/html") {
        out = out.header("cache-control", "no-store").header("content-security-policy", &app.web.policy);
    }
    let mut body = r.body;
    if body.len() >= 1024 && text(h, "accept-encoding").contains("gzip") {
        let mut z = flate2::write::GzEncoder::new(Vec::with_capacity(body.len() / 6), flate2::Compression::new(4));
        z.write_all(&body).unwrap();
        body = z.finish().unwrap();
        out = out.header("content-encoding", "gzip");
    }
    out.body(body.into()).unwrap()
}

struct Query(Vec<(String, String)>);

impl Query {
    fn new(q: &str) -> Query {
        Query(form_urlencoded::parse(q.as_bytes()).into_owned().collect())
    }
    fn get(&self, name: &str) -> &str {
        self.0.iter().find(|p| p.0 == name).map_or("", |p| &p.1)
    }
    fn number(&self, name: &str) -> Result<i64> {
        match self.get(name) {
            "" => Ok(0),
            s => s.parse().map_err(|_| Error::Unfit(422, format!("invalid {name}"))),
        }
    }
}

fn api(app: &App, method: &Method, path: &str, query: &str, h: &HeaderMap, body: &[u8]) -> Result<Reply> {
    let v = identify(app, h)?;
    if path == "/session" && method == Method::GET {
        return json(&session(app, &v)?);
    }
    if let Some(e) = v.failed {
        return Err(e);
    }
    let parts: Vec<&str> = path[1..].split('/').collect();
    let Some(a) = &v.actor else { return unauthorized("Sign in, or use a valid key.") };
    let (b, q) = (&app.boards, Query::new(query));
    if method == Method::GET {
        return match parts[..] {
            ["boards"] => json(&b.boards(a)?),
            ["boards", id] => {
                let include = q.get("include");
                let lists = q.0.iter().filter(|p| p.0 == "list").map(|p| p.1.clone()).collect();
                let has = |what: &str| include.split(',').any(|x| x == what);
                json(&b.board(a, id, &Part { lists, descriptions: has("descriptions"), comments: has("comments") })?)
            }
            ["boards", id, "activity"] => {
                let (unseen, after, before) = (q.get("unseen") == "true", q.number("after")?, q.number("before")?);
                if unseen && (after > 0 || before > 0) {
                    return invalid("Use unseen without after or before.");
                }
                json(&b.activity(a, id, unseen, after, before)?)
            }
            ["cards"] if q.get("text").is_empty() => Err(Error::Unfit(422, "required query parameter is missing".into())),
            ["cards"] => json(&b.find_cards(a, q.get("board"), q.get("text"))?),
            ["cards", id] => json(&b.card(a, id)?),
            ["cards", id, "history"] => json(&b.history(a, id, Some(q.get("before")).filter(|s| !s.is_empty()))?),
            _ => error::not_found("There is nothing at this address."),
        };
    }
    if !matches!(text(h, "sec-fetch-site"), "" | "same-origin" | "none") && v.signed_in {
        return forbidden("This request came from another website.");
    }
    if a.read_only {
        return forbidden("You have read-only access, so you can’t change anything. The owner can change that in Settings, under “Agents and scripts”.");
    }
    let client = Some(text(h, "boardie-client")).filter(|c| c.len() <= 64).unwrap_or("");
    match (method.as_str(), &parts[..]) {
        ("PATCH", ["boards", id]) => saved(b.update_board(a, client, id, take(body)?)?),
        ("POST", ["boards", id, "activity", "seen"]) => {
            let seen = take(body)?;
            if a.automated() {
                return forbidden("Only a person can do this.");
            }
            done(b.see(a, client, id, seen)?)
        }
        ("POST", ["boards", id, "lists"]) => saved(b.create_list(a, client, id, take(body)?)?),
        ("PATCH", ["lists", id]) => saved(b.update_list(a, client, id, take(body)?)?),
        ("POST", ["lists", id, "move"]) => saved(b.move_list(a, client, id, take(body)?)?),
        ("POST", ["lists", id, "archive"]) => done(b.archive_list(a, client, id)?),
        ("POST", ["lists", id, "restore"]) => done(b.restore_list(a, client, id)?),
        ("POST", ["lists", id, "cards"]) => saved(b.create_card(a, client, id, take(body)?)?),
        ("PATCH", ["cards"]) => {
            let all: CardChanges = take(body)?;
            if all.cards.is_empty() || all.cards.len() > 100 {
                return Err(Error::Unfit(422, "expected between 1 and 100 cards".into()));
            }
            saved(b.update_cards(a, client, all.cards)?)
        }
        ("PATCH", ["cards", id]) => saved(b.update_card(a, client, id, take(body)?)?),
        ("POST", ["cards", id, "move"]) => saved(b.move_card(a, client, id, take(body)?)?),
        ("POST", ["cards", id, "archive"]) => done(b.archive_card(a, client, id)?),
        ("POST", ["cards", id, "restore"]) => done(b.restore_card(a, client, id)?),
        ("POST", ["cards", id, "checklists"]) => saved(b.create_checklist(a, client, id, take(body)?)?),
        ("PATCH", ["checklists", id]) => saved(b.rename_checklist(a, client, id, take(body)?)?),
        ("DELETE", ["checklists", id]) => done(b.delete_checklist(a, client, id)?),
        ("POST", ["checklists", id, "items"]) => saved(b.create_item(a, client, id, take(body)?)?),
        ("PATCH", ["items", id]) => saved(b.update_item(a, client, id, take(body)?)?),
        ("DELETE", ["items", id]) => done(b.delete_item(a, client, id)?),
        ("POST", ["cards", id, "comments"]) => saved(b.create_comment(a, client, id, take(body)?)?),
        ("PATCH", ["comments", id]) => saved(b.update_comment(a, client, id, take(body)?)?),
        ("DELETE", ["comments", id]) => done(b.delete_comment(a, client, id)?),
        _ => error::not_found("There is nothing at this address."),
    }
}

// Pages

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Session {
    state: &'static str,
    signed_in: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    read_only: bool,
    version: &'static str,
    released: bool,
    can_email: bool,
    max_upload_mb: u32,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    no_password: bool,
}

fn session(app: &App, v: &Visitor) -> Result<Session> {
    let account = app.boards.db.snapshot(store::account)?;
    let state = match (&account, &v.actor) {
        (None, _) => "setup",
        (_, None) => "signed-out",
        _ => "open",
    };
    let read_only = v.actor.as_ref().is_some_and(|a| a.read_only);
    Ok(Session { state, signed_in: v.signed_in, read_only, version: VERSION, released: false, can_email: false, max_upload_mb: 25, no_password: account.is_some_and(|a| !a.1) })
}

#[derive(Serialize)]
struct Boot {
    session: Session,
    seq: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    boards: Option<Vec<BoardSummary>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    board: Option<Box<BoardView>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    card: Option<Box<CardView>>,
}

fn page(app: &App, path: &str, h: &HeaderMap) -> Result<Reply> {
    let v = identify(app, h)?;
    let mut boot = Boot { session: session(app, &v)?, seq: 0, boards: None, board: None, card: None };
    let (mut status, mut name) = (200, String::new());
    let mut files: &[&str] = &[];
    if boot.session.state != "open" || path == "/reset" || path == "/approve" {
        files = &["gate", "settings"];
    } else if path == "/archive" {
        files = &["rest"];
    } else if path.starts_with("/settings") {
        files = &["settings"];
    }
    if let Some(a) = v.actor.as_ref().filter(|_| boot.session.state == "open") {
        match app.boards.start(a, path) {
            Ok((seq, start)) => {
                boot.seq = seq;
                match start {
                    Start::Boards(all) => boot.boards = Some(all).filter(|b| !b.is_empty()),
                    Start::Board(b) => {
                        name.clone_from(&b.board.name);
                        boot.board = Some(b);
                    }
                    Start::Card(c, b) => {
                        files = &["rest"];
                        name.clone_from(&c.card.title);
                        (boot.card, boot.board) = (Some(c), Some(b));
                    }
                    Start::Nothing => {}
                }
            }
            Err(Error::Known(404 | 422, _)) => {
                status = 404;
                boot.seq = app.boards.db.snapshot(|c| store::last_seq(c, &a.owner))?;
            }
            Err(e) => return Err(e),
        }
    }
    let body = app.web.page(&name, files, &serde_json::to_string(&boot)?).into_bytes();
    Ok(Reply { status, kind: "text/html; charset=utf-8", body, seq: 0 })
}

fn file(app: &App, path: &str, accept: &str) -> Response {
    let asset = path.starts_with("/assets/");
    let found = app.web.file(&path[1..], if asset { accept } else { "" });
    let Some(f) = found else {
        let m = if asset { "404 page not found\n" } else { "There is nothing at this address.\n" };
        return Response::builder().status(404).header("content-type", "text/plain; charset=utf-8").body(m.into()).unwrap();
    };
    let mut r = Response::builder().header("content-type", f.kind);
    if asset {
        r = r.header("cache-control", "public, max-age=31536000, immutable").header("vary", "Accept-Encoding");
    }
    if let Some(e) = f.encoding {
        r = r.header("content-encoding", e);
    }
    r.body(Bytes::from_static(f.bytes).into()).unwrap()
}

// The live stream

struct Stream {
    app: Arc<App>,
    headers: HeaderMap,
    actor: Actor,
    board: String,
    after: i64,
    news: broadcast::Receiver<Arc<Said>>,
    stopping: watch::Receiver<bool>,
    started: bool,
    /// There may be events that only the database has.
    behind: bool,
    said: Instant,
    checked: Instant,
}

async fn events(app: Arc<App>, headers: HeaderMap, query: String) -> Response {
    // Listening starts first, so nothing falls between that and what is read.
    let news = app.boards.hub.follow();
    let stopping = app.stopping.clone();
    let ready = blocking(move || {
        let v = identify(&app, &headers)?;
        if let Some(e) = v.failed {
            return Err(e);
        }
        let Some(actor) = v.actor else { return unauthorized("Sign in, or use a valid key.") };
        let q = Query::new(&query);
        let board = match q.get("board") {
            "" => String::new(),
            r => app.boards.board_id(&actor, r)?,
        };
        let after = match (text(&headers, "last-event-id").parse(), q.get("after")) {
            (Ok(id), _) => id,
            (_, "" | "-1") => app.boards.db.snapshot(|c| store::last_seq(c, &actor.owner))?,
            _ => q.number("after")?,
        };
        Ok((app, headers, actor, board, after))
    });
    match ready.await {
        Err(e) => failure(&e),
        Ok((app, headers, actor, board, after)) => {
            let now = Instant::now();
            let s = Stream { app, headers, actor, board, after, news, stopping, started: false, behind: true, said: now, checked: now };
            let body = futures_util::stream::unfold(s, |mut s| async { s.next().await.map(|b| (Ok::<_, std::convert::Infallible>(b), s)) });
            Response::builder().header("content-type", "text/event-stream").header("cache-control", "no-store").header("x-accel-buffering", "no").body(Body::from_stream(body)).unwrap()
        }
    }
}

impl Stream {
    /// What to send next, or nothing when the stream ends.
    async fn next(&mut self) -> Option<Bytes> {
        let b = self.wait().await?;
        self.said = Instant::now();
        Some(b.into())
    }

    fn wants(&self, s: &Said) -> bool {
        let hidden = self.actor.automated() && (s.agents || s.seen);
        !hidden && (self.board.is_empty() || self.board == s.board)
    }

    async fn wait(&mut self) -> Option<String> {
        if !self.started {
            self.started = true;
            let now = self.read(|c, owner, _| store::last_seq(c, owner)).await?;
            return Some(format!("event: ping\ndata: {{\"seq\":{now},\"version\":\"{VERSION}\"}}\n\n"));
        }
        loop {
            if self.checked.elapsed() >= HEARTBEAT {
                let (app, headers) = (self.app.clone(), self.headers.clone());
                blocking(move || identify(&app, &headers)).await.ok()?.actor?;
                self.checked = Instant::now();
            }
            let mut out = String::new();
            if self.behind {
                let (rows, last) = self.read(|c, owner, after| Ok((store::events_since(c, owner, after, 50)?, store::last_seq(c, owner)?))).await?;
                let lost = match rows.first() {
                    Some((first, _)) => *first != self.after + 1,
                    None => last != self.after,
                };
                if lost {
                    self.after = last;
                    return Some(format!("event: reset\ndata: {{\"seq\":{last}}}\n\n"));
                }
                self.behind = rows.len() == 50;
                for (seq, payload) in rows {
                    self.after = seq;
                    let s = Said::read(seq, payload);
                    if self.wants(&s) {
                        write_event(&mut out, &s);
                    }
                }
            } else {
                let heard = tokio::select! {
                    r = self.news.recv() => r,
                    _ = tokio::time::sleep_until(self.said + HEARTBEAT) => return Some("event: ping\ndata: {}\n\n".into()),
                    _ = self.stopping.wait_for(|s| *s) => return None,
                };
                match heard {
                    Ok(s) if s.seq <= self.after => {}
                    Ok(s) if s.seq == self.after + 1 => {
                        self.after = s.seq;
                        if self.wants(&s) {
                            write_event(&mut out, &s);
                        }
                    }
                    Ok(_) | Err(broadcast::error::RecvError::Lagged(_)) => self.behind = true,
                    Err(broadcast::error::RecvError::Closed) => return None,
                }
            }
            if !out.is_empty() {
                return Some(out);
            }
        }
    }

    async fn read<T: Send + 'static>(&self, f: impl FnOnce(&rusqlite::Connection, &str, i64) -> Result<T> + Send + 'static) -> Option<T> {
        let (app, owner, after) = (self.app.clone(), self.actor.owner.clone(), self.after);
        blocking(move || app.boards.db.snapshot(|c| f(c, &owner, after))).await.ok()
    }
}

fn write_event(out: &mut String, s: &Said) {
    use std::fmt::Write;
    write!(out, "event: change\nid: {}\ndata: {}\n\n", s.seq, s.payload).unwrap();
}
