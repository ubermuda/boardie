#[derive(Debug)]
pub enum Error {
    /// Safe to show to whoever caused it: an HTTP status and a message.
    Known(u16, String),
    /// A body or query that doesn't fit, with what is wrong.
    Unfit(u16, String),
    Internal(String),
}

pub type Result<T> = std::result::Result<T, Error>;

pub fn invalid<T>(m: impl Into<String>) -> Result<T> {
    Err(Error::Known(422, m.into()))
}
pub fn unauthorized<T>(m: &str) -> Result<T> {
    Err(Error::Known(401, m.into()))
}
pub fn forbidden<T>(m: &str) -> Result<T> {
    Err(Error::Known(403, m.into()))
}
pub fn not_found<T>(m: impl Into<String>) -> Result<T> {
    Err(Error::Known(404, m.into()))
}
pub fn conflict<T>(m: impl Into<String>) -> Result<T> {
    Err(Error::Known(409, m.into()))
}

impl From<rusqlite::Error> for Error {
    fn from(e: rusqlite::Error) -> Self {
        Error::Internal(e.to_string())
    }
}
impl From<serde_json::Error> for Error {
    fn from(e: serde_json::Error) -> Self {
        Error::Internal(e.to_string())
    }
}

/// Turns the errors of a query about one thing into ones to show.
pub fn about<T>(what: &str, r: rusqlite::Result<T>) -> Result<T> {
    match r {
        Err(rusqlite::Error::QueryReturnedNoRows) => not_found(format!("That {what} doesn’t exist.")),
        Err(rusqlite::Error::SqliteFailure(e, _)) if matches!(e.extended_code.get(), 1555 | 2067) => conflict(format!("That {what} already exists.")),
        r => Ok(r?),
    }
}
