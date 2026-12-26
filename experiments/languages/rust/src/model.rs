//! What the API sends and takes. The names and their order are those of the Go server.
use serde::{Deserialize, Serialize, Serializer};

pub type Id = String;

/// Microseconds since 1970, as in the database.
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Time(pub i64);

impl Time {
    pub fn now() -> Time {
        Time(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_micros() as i64)
    }
}

impl Serialize for Time {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        let (secs, micros) = (self.0.div_euclid(1_000_000), self.0.rem_euclid(1_000_000));
        let (days, rest) = (secs.div_euclid(86_400), secs.rem_euclid(86_400));
        // Days to a date, from Howard Hinnant's chrono-compatible algorithms.
        let z = days + 719_468;
        let era = z.div_euclid(146_097);
        let doe = z.rem_euclid(146_097);
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let day = doy - (153 * mp + 2) / 5 + 1;
        let month = if mp < 10 { mp + 3 } else { mp - 9 };
        let year = yoe + era * 400 + i64::from(month <= 2);
        let mut b = *b"0000-00-00T00:00:00.000000Z";
        let mut put = |at: usize, len: usize, mut v: i64| {
            for i in (at..at + len).rev() {
                b[i] = b'0' + (v % 10) as u8;
                v /= 10;
            }
        };
        put(0, 4, year);
        put(5, 2, month);
        put(8, 2, day);
        put(11, 2, rest / 3600);
        put(14, 2, rest / 60 % 60);
        put(17, 2, rest % 60);
        put(20, 6, micros);
        // Zeros at the end of the fraction are left out.
        let mut end = 26;
        while b[end - 1] == b'0' && end > 20 {
            end -= 1;
        }
        if end == 20 {
            end = 19;
        }
        b[end] = b'Z';
        s.serialize_str(std::str::from_utf8(&b[..=end]).unwrap())
    }
}

fn no(b: &bool) -> bool {
    !b
}
fn empty(s: &str) -> bool {
    s.is_empty()
}

#[derive(Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Board {
    pub id: Id,
    pub code: String,
    pub name: String,
    pub color: String,
    pub created_at: Time,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub archived_at: Option<Time>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BoardSummary {
    #[serde(flatten)]
    pub board: Board,
    pub cards_per_list: Box<serde_json::value::RawValue>,
}

#[derive(Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct List {
    pub id: Id,
    pub board_id: Id,
    pub name: String,
    pub color: String,
    pub card_limit: i64,
    pub collapsed: bool,
    pub position: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub archived_at: Option<Time>,
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct Card {
    pub id: Id,
    pub code: String,
    pub board_id: Id,
    pub list_id: Id,
    pub title: String,
    pub position: String,
    pub has_description: bool,
    pub items_done: i64,
    pub items_total: i64,
    pub comments: i64,
    pub attachments: i64,
    pub created_at: Time,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub archived_at: Option<Time>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Description {
    pub card_id: Id,
    pub text: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Checklist {
    pub id: Id,
    pub card_id: Id,
    pub name: String,
    pub position: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Item {
    pub id: Id,
    pub checklist_id: Id,
    pub card_id: Id,
    pub text: String,
    pub done: bool,
    pub position: String,
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct ActorRef {
    pub name: String,
    pub automated: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent_id: Option<Id>,
    #[serde(skip_serializing_if = "empty")]
    pub color: String,
    #[serde(skip_serializing_if = "empty")]
    pub icon: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Comment {
    pub id: Id,
    pub card_id: Id,
    pub author: ActorRef,
    pub text: String,
    pub created_at: Time,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub edited_at: Option<Time>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryEntry {
    pub id: Id,
    pub card_id: Id,
    pub actor: ActorRef,
    pub text: String,
    pub at: Time,
    #[serde(skip_serializing_if = "no")]
    pub has_previous: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Attachment {
    pub id: Id,
    pub card_id: Id,
    pub name: String,
    pub size: i64,
    pub r#type: String,
    pub has_preview: bool,
    pub created_at: Time,
}

#[derive(Serialize)]
pub struct BoardView {
    pub seq: i64,
    pub board: Board,
    pub lists: Vec<List>,
    pub cards: Vec<Card>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub descriptions: Vec<Description>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub comments: Vec<Comment>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CardView {
    pub seq: i64,
    pub card: Card,
    pub list_name: String,
    pub description: String,
    pub checklists: Vec<Checklist>,
    pub items: Vec<Item>,
    pub comments: Vec<Comment>,
    pub history: Vec<HistoryEntry>,
    pub attachments: Vec<Attachment>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FoundCard {
    #[serde(flatten)]
    pub card: Card,
    pub list_name: String,
    pub board_name: String,
}

#[derive(Serialize)]
pub struct Found {
    pub cards: Vec<FoundCard>,
    pub more: bool,
}

#[derive(Serialize)]
pub struct Activity {
    pub seq: i64,
    pub events: Vec<serde_json::Value>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChangedCard {
    pub card: Card,
    pub list_name: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub comments: Vec<Comment>,
}

// Events

#[derive(Serialize)]
pub struct ListRef {
    pub id: Id,
    pub name: String,
}

#[derive(Serialize, Deserialize, Clone, Copy)]
#[serde(deny_unknown_fields)]
pub struct Seen {
    pub after: i64,
    pub through: i64,
}

#[derive(Serialize)]
pub struct Change {
    pub kind: &'static str,
    pub id: Id,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub value: Option<Box<serde_json::value::RawValue>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Event<'a> {
    pub seq: i64,
    pub r#type: &'a str,
    pub at: Time,
    pub actor: ActorRef,
    #[serde(skip_serializing_if = "empty")]
    pub board_id: &'a str,
    #[serde(skip_serializing_if = "empty")]
    pub card_id: &'a str,
    #[serde(skip_serializing_if = "empty")]
    pub title: &'a str,
    #[serde(skip_serializing_if = "empty")]
    pub code: &'a str,
    #[serde(skip_serializing_if = "empty")]
    pub list_id: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<ListRef>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub did: Vec<String>,
    #[serde(skip_serializing_if = "empty")]
    pub comment_id: &'a str,
    #[serde(skip_serializing_if = "empty")]
    pub excerpt: &'a str,
    #[serde(skip_serializing_if = "empty")]
    pub client: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seen: Option<Seen>,
    pub changes: Vec<Change>,
}

// What requests bring

#[derive(Deserialize, Default, Clone, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Placement {
    pub after: Option<Id>,
    #[serde(default)]
    pub first: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BoardPatch {
    pub name: Option<String>,
    pub code: Option<String>,
    pub color: Option<BoardColor>,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BoardColor {
    Blue,
    Coral,
    Forest,
    Plum,
    Graphite,
}

impl BoardColor {
    pub fn name(&self) -> &'static str {
        match self {
            Self::Blue => "blue",
            Self::Coral => "coral",
            Self::Forest => "forest",
            Self::Plum => "plum",
            Self::Graphite => "graphite",
        }
    }
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum ListColor {
    #[default]
    None,
    Sky,
    Lime,
    Amber,
    Rose,
    Lilac,
}

impl ListColor {
    pub fn name(&self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Sky => "sky",
            Self::Lime => "lime",
            Self::Amber => "amber",
            Self::Rose => "rose",
            Self::Lilac => "lilac",
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct NewList {
    pub id: Option<Id>,
    pub after: Option<Id>,
    #[serde(default)]
    pub first: bool,
    pub name: String,
    #[serde(default)]
    pub color: ListColor,
    #[serde(default)]
    pub card_limit: i64,
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ListPatch {
    pub name: Option<String>,
    pub color: Option<ListColor>,
    pub card_limit: Option<i64>,
    pub collapsed: Option<bool>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NewCard {
    pub id: Option<Id>,
    pub after: Option<Id>,
    #[serde(default)]
    pub first: bool,
    pub title: String,
    #[serde(default)]
    pub description: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Replacement {
    pub old: String,
    pub new: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CardPatch {
    pub title: Option<String>,
    pub description: Option<String>,
    #[serde(default)]
    pub replace: Vec<Replacement>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct MoveCard {
    pub after: Option<Id>,
    #[serde(default)]
    pub first: bool,
    pub list_id: Id,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CardChange {
    pub after: Option<Id>,
    #[serde(default)]
    pub first: bool,
    pub card_id: Id,
    pub title: Option<String>,
    pub description: Option<String>,
    #[serde(default)]
    pub replace: Vec<Replacement>,
    #[serde(default)]
    pub list_id: Id,
    pub comment: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CardChanges {
    pub cards: Vec<CardChange>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NewChecklist {
    pub id: Option<Id>,
    pub name: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Name {
    pub name: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NewText {
    pub id: Option<Id>,
    pub text: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Text {
    pub text: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ItemPatch {
    pub text: Option<String>,
    pub done: Option<bool>,
}
