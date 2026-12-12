//! Prism's engine, for Swift.
//!
//! The apps are Swift; the engine is Rust. This crate is the seam: the
//! part of [`prism`] an app needs, shaped so that [UniFFI] can generate
//! the Swift (or Kotlin) on the other side. It adds no behaviour — every
//! function here is a thin wrapper — only a boundary that crosses well:
//!
//! - **[`PrismEngine`]** — a graph kept synced and indexed: files, sync,
//!   the indices' questions, queries, rivers. Events come back through an
//!   [`EngineObserver`] the app implements; a GitHub token is asked of a
//!   [`TokenProvider`] the app implements.
//! - **[`NoteDocument`]** — one note being edited: rows, the outline's
//!   commands, frontmatter.
//! - Functions on text: the spans in a row ([`inline_spans`]), toggling
//!   a style, conflicts, merging.
//!
//! Three rules shape it. Text positions are **UTF-16** offsets, as
//! `NSString` and TextKit count. Rows are named by **path** (`[UInt32]`).
//! And nothing here blocks on the network except what says it waits
//! ([`PrismEngine::sync_now`]); the rest returns at once and reports
//! through the observer.
//!
//! # Building for Swift
//!
//! ```sh
//! crates/prism-ffi/build-swift.sh        # → crates/prism-ffi/swift/
//! ```
//!
//! makes the library, generates `prism_ffi.swift` with its C header and
//! module map, and runs the Swift test in `swift/Tests`. See the README
//! beside this crate for using the result from Xcode or SwiftPM.
//!
//! [UniFFI]: https://mozilla.github.io/uniffi-rs/

mod document;
mod editing;
mod engine;
mod github;

pub use document::*;
pub use editing::*;
pub use engine::*;
pub use github::*;

uniffi::setup_scaffolding!();

/// Anything that went wrong, with words to show.
#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum PrismError {
    /// Signing in again is what it takes.
    #[error("{0}")]
    SignedOut(String),
    /// It may work if tried again: the network was down, the remote busy.
    #[error("{0}")]
    Transient(String),
    #[error("{0}")]
    Failed(String),
}

impl From<prism::Error> for PrismError {
    fn from(error: prism::Error) -> Self {
        match &error {
            prism::Error::Sync(prism::sync::Error::Auth(_)) => PrismError::SignedOut(error.to_string()),
            prism::Error::Sync(sync) if sync.is_transient() => PrismError::Transient(error.to_string()),
            _ => PrismError::Failed(error.to_string()),
        }
    }
}

impl From<prism::index::Error> for PrismError {
    fn from(error: prism::index::Error) -> Self {
        PrismError::Failed(error.to_string())
    }
}

impl From<prism::SyncFailure> for PrismError {
    fn from(failure: prism::SyncFailure) -> Self {
        if failure.needs_sign_in {
            PrismError::SignedOut(failure.message)
        } else if failure.will_retry {
            PrismError::Transient(failure.message)
        } else {
            PrismError::Failed(failure.message)
        }
    }
}

/// A foreign callback that threw something unexpected.
impl From<uniffi::UnexpectedUniFFICallbackError> for PrismError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        PrismError::Failed(error.reason)
    }
}

/// Makes a bare repository — one with no working tree, to be pushed to:
/// a remote on a disk, or a test's stand-in for GitHub.
#[uniffi::export]
pub fn create_bare_repository(path: String, branch: String) -> Result<(), PrismError> {
    prism::sync::Repository::init_bare(&path, &branch).map_err(|error| PrismError::Failed(error.to_string()))
}

/// A title as a file's name: `Project Atlas` → `project-atlas`.
#[uniffi::export]
pub fn slug(title: String) -> String {
    prism::slug(&title)
}

/// The key two names are compared by: case and spacing aside.
#[uniffi::export]
pub fn name_key(name: String) -> String {
    prism::markup::name_key(&name)
}

/// What a link to the page at a path is written with: its file's name —
/// `project-atlas` for `notes/project-atlas.md`, the date for a day's
/// page. `None` for a file that is no page.
#[uniffi::export]
pub fn link_name(path: String) -> Option<String> {
    prism::markup::NoteKind::link_name(&path).map(str::to_owned)
}

/// The day or the week a few words ask for — `today`, `last tuesday`,
/// `next week`, `Jan 3` — as its page is named: `2026-11-10`,
/// `2026-W47`. `today` is the day it is where the words are said, so
/// named. `None` for words that say no day.
#[uniffi::export]
pub fn spoken_date(text: String, today: String) -> Option<String> {
    let today = prism::markup::Day::parse(&today)?;
    prism::markup::spoken(&text, today).map(|when| when.to_string())
}

/// A day's or a week's page as it is called where it is shown, from
/// the name its file has: `2025-11-12` is "Nov 12, 2025", `2026-W46`
/// is "Week 46, 2026". `nil` for a name that is neither's. Links are
/// still written with the name; this is only how it reads.
#[uniffi::export]
pub fn date_title(name: String) -> Option<String> {
    prism::markup::shown_date(&name)
}

/// A page's title as the apps have it: a day's or a week's, its date as
/// it is read; any other, as the engine has it.
pub(crate) fn shown_title(path: &str, title: String) -> String {
    let name = path.rsplit('/').next().unwrap_or(path).trim_end_matches(".md");
    let dated = path.starts_with("daily/") || path.starts_with("weekly/");
    dated.then(|| prism::markup::shown_date(name)).flatten().unwrap_or(title)
}

/// The river a link's target names — `rivers/Work` is `Work` — if any.
#[uniffi::export]
pub fn river_name(link_target: String) -> Option<String> {
    prism::markup::river::name_of(&link_target).map(str::to_owned)
}
