//! Full-text search over what pages say.

use crate::{File, Index, Result};
use rusqlite::{params, Connection, Transaction};

/// The words of every page, as they read — Markdown taken out — in
/// SQLite's FTS5. Private pages are indexed like any other, and found
/// only by a connection that shows them ([`show_private`](crate::show_private)).
pub struct Search;

/// A page a search found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hit {
    pub path: String,
    pub title: String,
    /// The text around the first match, the matched words between `[`
    /// and `]`.
    pub snippet: String,
    /// The picture or PDF that says it, where the page itself does not.
    pub asset: Option<String>,
}

impl Index for Search {
    fn name(&self) -> &'static str {
        "search"
    }

    fn version(&self) -> u32 {
        3
    }

    fn create(&self, tx: &Transaction<'_>) -> Result<()> {
        tx.execute_batch("CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(path UNINDEXED, title, body, tokenize = 'unicode61 remove_diacritics 2');")?;
        Ok(())
    }

    fn clear(&self, tx: &Transaction<'_>) -> Result<()> {
        tx.execute("DELETE FROM search", [])?;
        Ok(())
    }

    fn remove(&self, tx: &Transaction<'_>, path: &str) -> Result<()> {
        tx.execute("DELETE FROM search WHERE path = ?1", [path])?;
        Ok(())
    }

    fn put(&self, tx: &Transaction<'_>, file: &File<'_>) -> Result<()> {
        let Some(note) = file.note() else { return Ok(()) };
        tx.execute("INSERT INTO search (path, title, body) VALUES (?1, ?2, ?3)", params![file.path, note.title(file.path), note.plain_text()])?;
        Ok(())
    }
}

impl Search {
    /// The pages with every word typed, best first. The last word matches
    /// as a prefix, so results come as it is typed. A title match counts
    /// for more than one in the body, and a page changed lately for more
    /// than one long left alone: how well the words match (BM25, a title
    /// eight times the body) is raised by up to half for a page changed
    /// just now, and by less the longer ago it was changed.
    pub fn search(db: &Connection, typed: &str, limit: usize) -> Result<Vec<Hit>> {
        let Some(query) = fts_query(typed) else { return Ok(Vec::new()) };
        let mut statement = db.prepare(&format!(
            "SELECT path, title, snippet(search, 2, '[', ']', '…', 12) FROM search
                 WHERE search MATCH ?1 AND {} ORDER BY bm25(search, 0.0, 8.0, 1.0) * {RECENCY} * {LIVE}, path LIMIT ?2",
            crate::seen("search.path")
        ))?;
        let hits = statement
            .query_map(params![query, limit as i64], |r| Ok(Hit { path: r.get(0)?, title: r.get(1)?, snippet: r.get(2)?, asset: None }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(hits)
    }
}

/// How much a find counts for its page not being archived: an archived
/// page's a fifth as much — found, but after the rest. (BM25 is negative:
/// the more it counts, the lower.)
const LIVE: &str = "(CASE WHEN search.path IN (SELECT path FROM note_fields WHERE key = 'archived' AND position = 0
     AND trim(value) != '' AND lower(trim(value)) NOT IN ('false', 'no', 'off', '0', 'n')) THEN 0.2 ELSE 1.0 END)";

/// How much more a find counts for its page having been changed lately:
/// 1.5 for one changed now, 1.25 a month ago, towards 1 with age. A page
/// with no time known counts as it is.
const RECENCY: &str = "(1.0 + 0.5 / (1.0 + max(0, CAST(strftime('%s', 'now') AS INTEGER)
     - coalesce((SELECT modified FROM prism_dates WHERE prism_dates.path = search.path), 0)) / 2592000.0))";

impl Search {
    /// Every page with every word typed, in no order: for a query's
    /// `text:` condition.
    pub fn matching(db: &Connection, typed: &str) -> Result<Vec<String>> {
        let Some(query) = fts_query(typed) else { return Ok(Vec::new()) };
        let mut statement = db.prepare(&format!("SELECT path FROM search WHERE search MATCH ?1 AND {}", crate::seen("search.path")))?;
        let paths = statement.query_map([query], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(paths)
    }
}

/// What was typed, as an FTS5 query: each word quoted, so nothing typed
/// is taken for syntax, and the last one a prefix.
pub(crate) fn fts_query(typed: &str) -> Option<String> {
    let words: Vec<String> =
        typed.split(|c: char| !(c.is_alphanumeric() || c == '_')).filter(|word| !word.is_empty()).map(|word| format!("\"{word}\"")).collect();
    let (last, rest) = words.split_last()?;
    Some(rest.iter().cloned().chain([format!("{last}*")]).collect::<Vec<_>>().join(" "))
}

#[cfg(test)]
mod tests {
    #[test]
    fn typed_text_is_never_syntax() {
        assert_eq!(super::fts_query("kick-off NOT \"x\" (y)").as_deref(), Some("\"kick\" \"off\" \"NOT\" \"x\" \"y\"*"));
        assert_eq!(super::fts_query("  ").as_deref(), None);
        assert_eq!(super::fts_query("café").as_deref(), Some("\"café\"*"));
    }
}
