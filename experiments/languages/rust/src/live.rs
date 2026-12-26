//! Passes events on to whoever follows them.
use serde::Deserialize;
use std::sync::Arc;
use tokio::sync::broadcast;

/// An event as it was saved, and what decides who gets it.
pub struct Said {
    pub seq: i64,
    pub board: String,
    pub agents: bool,
    pub seen: bool,
    pub payload: String,
}

impl Said {
    pub fn read(seq: i64, payload: String) -> Said {
        #[derive(Deserialize, Default)]
        #[serde(rename_all = "camelCase", default)]
        struct Head {
            r#type: String,
            board_id: String,
            seen: Option<serde::de::IgnoredAny>,
        }
        let h: Head = serde_json::from_str(&payload).unwrap_or_default();
        Said { seq, board: h.board_id, agents: h.r#type.starts_with("agent."), seen: h.seen.is_some(), payload }
    }
}

pub struct Hub(broadcast::Sender<Arc<Said>>);

impl Hub {
    /// Readers that fall further behind than this read the database again.
    pub fn new() -> Hub {
        Hub(broadcast::channel(1024).0)
    }
    pub fn tell(&self, s: Arc<Said>) {
        // Nobody listening is fine.
        let _ = self.0.send(s);
    }
    pub fn follow(&self) -> broadcast::Receiver<Arc<Said>> {
        self.0.subscribe()
    }
}
