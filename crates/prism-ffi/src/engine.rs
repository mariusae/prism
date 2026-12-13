//! The engine, for an app.

use crate::PrismError;
use prism::index::{rusqlite::Connection, Catalog, Links, NoteRow, Resolved, Tasks};
use prism::markup::{river, FieldKind, NoteKind, River};
use prism::sync::{Auth, Config, Identity, Mode, Report, Schedule};
use prism::{Engine, EngineConfig, Event, Status};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, UNIX_EPOCH};

type Result<T, E = PrismError> = std::result::Result<T, E>;

/// Gives a GitHub token good for a while yet. Asked each time the engine
/// talks to the remote, on the engine's thread: refresh it here.
#[uniffi::export(with_foreign)]
pub trait TokenProvider: Send + Sync {
    fn token(&self) -> Result<String, PrismError>;
}

/// The parts of a clone, in the order they happen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ClonePart {
    /// The history is coming down.
    Receiving,
    /// What came down is being put together.
    Resolving,
    /// The files are being written out.
    CheckingOut,
}

/// How far along a clone is.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CloneProgress {
    pub part: ClonePart,
    /// Of the whole clone, from 0 to 1.
    pub fraction: f64,
    /// So many of so many, within the part.
    pub done: u64,
    pub total: u64,
    /// The bytes that have come down so far, while receiving.
    pub bytes: u64,
}

/// Told how far along a clone is, a few times a second, on the thread
/// that clones.
#[uniffi::export(with_foreign)]
pub trait CloneWatcher: Send + Sync {
    fn on_progress(&self, progress: CloneProgress);
}

/// Told what the engine does, as it happens, on a thread of the
/// engine's: hop to the main thread before touching the interface.
#[uniffi::export(with_foreign)]
pub trait EngineObserver: Send + Sync {
    fn on_event(&self, event: EngineEvent);
}

/// How an engine is set up. Every field has a sensible nothing.
#[derive(Debug, Clone, Default, uniffi::Record)]
pub struct EngineOptions {
    /// This device's name, noted in each commit.
    #[uniffi(default = None)]
    pub device: Option<String>,
    /// Who commits are by; both, or git's own configuration is used.
    #[uniffi(default = None)]
    pub author_name: Option<String>,
    #[uniffi(default = None)]
    pub author_email: Option<String>,
    /// Paths never committed, beyond `.gitignore`.
    #[uniffi(default = [])]
    pub exclude: Vec<String>,
    /// How long writing must pause before it is pushed. Thirty seconds,
    /// unless said.
    #[uniffi(default = None)]
    pub idle_seconds: Option<f64>,
    /// Where the index database is kept; inside `.git`, unless said.
    #[uniffi(default = None)]
    pub index_path: Option<String>,
}

/// What a sync cycle did.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SyncReport {
    /// In words: "committed “Update Atlas”, 2 changes pulled, pushed".
    pub summary: String,
    pub committed: Option<String>,
    pub pulled: u32,
    pub pushed: bool,
    /// Files the cycle wrote in the working tree.
    pub changed: Vec<String>,
    /// Files left with conflict markers, or a conflict copy beside them.
    pub conflicted: Vec<String>,
    /// Files too large to commit.
    pub skipped_large_files: Vec<String>,
    pub seconds: f64,
}

/// Something the engine did, or found out.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum EngineEvent {
    SyncStarted {
        is_full: bool,
    },
    SyncFinished {
        report: SyncReport,
    },
    SyncFailed {
        message: String,
        will_retry: bool,
        needs_sign_in: bool,
    },
    /// A sync wrote these files: what is on screen may be out of date.
    FilesChanged {
        paths: Vec<String>,
    },
    /// The indices took these paths in, whoever wrote them: refresh
    /// backlinks, search results, tasks.
    IndexUpdated {
        paths: Vec<String>,
    },
    IndexFailed {
        message: String,
    },
    RelayConnected,
    RelayPush {
        after: String,
    },
    RelayDisconnected {
        reason: String,
        retry_seconds: f64,
    },
}

/// How syncing stands.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum SyncStatus {
    Idle,
    Syncing,
    /// The last cycle went well, at this time (seconds since 1970).
    Synced {
        at: f64,
    },
    Failed {
        message: String,
        will_retry: bool,
        needs_sign_in: bool,
    },
}

/// How a save over a file that may have changed ended.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SaveResult {
    /// What the file holds now: show it, and base the next save on it.
    pub content: String,
    /// Whether the file had changed underneath the draft.
    pub was_merged: bool,
    pub is_conflicted: bool,
}

/// What renaming a page did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenameResult {
    pub old_title: String,
    pub new_title: String,
    /// Every file rewritten.
    pub rewritten: Vec<String>,
}

/// A page, as the catalog lists it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PageInfo {
    pub path: String,
    /// What it is called, to be shown: its title; a day's or a week's,
    /// its date as it is read; for a note never given one, its first
    /// words. It may change, and two pages may share one.
    pub title: String,
    /// What tells it from every other page: its file's name, which links
    /// to it are written with. For a day, `2026-11-12`.
    pub name: String,
    /// `day`, `week` or `note`.
    pub kind: String,
    pub is_private: bool,
    /// Whether it holds a conflict left for a person to settle.
    pub is_conflicted: bool,
    /// Whether nothing is written in it.
    pub is_blank: bool,
    /// When it was made and last changed, in seconds since the Unix
    /// epoch: read off git's history, not written in the page.
    pub created: Option<i64>,
    pub modified: Option<i64>,
    /// Whether it was never given a title: `title` is its first words.
    pub is_untitled: bool,
}

/// What a name leads to.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ResolvedPage {
    pub path: String,
    /// False for a day's or week's page not written yet.
    pub exists: bool,
}

/// A link, seen from the page it leads to — or from the one it is in.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PageLink {
    /// The page the link is written in.
    pub source: String,
    /// The name it links to, as written.
    pub target: String,
    /// Link, embed or tag: a page's backlinks are all three.
    pub kind: crate::document::LinkKind,
    /// The frontmatter key it is written under; `nil` for one in the body.
    pub field: Option<String>,
    /// The row it is in; empty for one in the frontmatter's `related`.
    pub row: Vec<u32>,
    /// That row's text, as Markdown: the link's surroundings.
    pub context: String,
}

/// A name more than one page claims as its title or an alias.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NameClash {
    pub name: String,
    /// The pages claiming it; links lead to the first.
    pub paths: Vec<String>,
}

fn search_hit(hit: prism::index::Hit) -> SearchHit {
    SearchHit { title: crate::shown_title(&hit.path, hit.title), path: hit.path, snippet: hit.snippet, asset: hit.asset }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchHit {
    pub path: String,
    pub title: String,
    /// The text around the match, matched words between `[` and `]`.
    pub snippet: String,
    /// The picture or PDF that says it (`assets/paper.pdf`), where the page itself does not.
    pub asset: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TaskInfo {
    pub path: String,
    pub row: Vec<u32>,
    pub text: String,
    pub is_done: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TagCount {
    pub tag: String,
    pub pages: u32,
}

/// A name linked to that no page answers to, and how many links want it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct WantedPage {
    pub name: String,
    pub links: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PageField {
    pub key: String,
    pub values: Vec<String>,
}

/// What kind of value a typed field holds.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FieldType {
    Text,
    Number,
    Date,
    Link,
    Url,
    Flag,
    Choice { options: Vec<String> },
}

/// A field a tag gives the pages tagged with it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TypedField {
    pub name: String,
    pub kind: FieldType,
}

/// How a query's pages are to be shown.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum QueryShow {
    List,
    Inline,
    Table,
    Cards,
    Count,
    Tree,
}

/// What a query found.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QueryOutcome {
    pub pages: Vec<PageInfo>,
    /// How many there were before the query's `limit`.
    pub total: u32,
    pub show: QueryShow,
    pub columns: Vec<String>,
}

/// A row folded in a river's card.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RiverFoldedRow {
    pub index: u32,
    pub text: String,
}

/// A card of a saved river.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RiverCard {
    pub title: String,
    /// The row of the page it shows, by that row's name, when it shows
    /// only what is under one (`NoteEditor::set_focus`).
    pub focus: Option<String>,
    pub folded_rows: Vec<RiverFoldedRow>,
    /// For a card placed by hand among what a query finds.
    pub place_rank: Option<i64>,
    pub place_key: Option<String>,
}

/// A page that links to another, with every link it writes there: what
/// a card's foot says, in one question rather than one for each link.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LinkedFrom {
    pub page: PageInfo,
    /// Its links, in the order written.
    pub links: Vec<PageLink>,
}

/// A saved river, as a list of rivers shows it.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RiverEntry {
    pub name: String,
    pub icon: Option<String>,
    pub color: Option<String>,
    pub place: Option<f64>,
    /// Whether a query finds (some of) its cards.
    pub is_query: bool,
    /// How many cards it shows: those held, and those its query finds
    /// and that are not hidden.
    pub count: u32,
}

/// A card of a river, with the page it shows: `nil` for one whose page
/// is gone, or not written yet.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ShownCard {
    pub card: RiverCard,
    pub page: Option<PageInfo>,
}

/// A river as it is shown: its cards held, each with its page, and what
/// its query finds besides them — all in one question.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RiverPages {
    pub river: SavedRiver,
    pub held: Vec<ShownCard>,
    /// What its query finds that is not held and not hidden, in its order.
    pub found: Vec<PageInfo>,
}

/// A saved river.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SavedRiver {
    pub cards: Vec<RiverCard>,
    /// A query river's query: the body of its block.
    pub query: Option<String>,
    pub placed: Vec<RiverCard>,
    pub folded: Vec<String>,
    /// The cards kept at its top.
    pub pinned: Vec<String>,
    pub opened: Vec<String>,
    pub hidden: Vec<String>,
    pub icon: Option<String>,
    pub color: Option<String>,
    pub place: Option<f64>,
}

fn page(row: NoteRow) -> PageInfo {
    PageInfo {
        title: crate::shown_title(&row.path, row.title),
        name: NoteKind::link_name(&row.path).unwrap_or(&row.path).to_owned(),
        path: row.path,
        kind: row.kind,
        is_private: row.private,
        is_conflicted: row.conflicted,
        is_blank: row.blank,
        created: row.created,
        modified: row.modified,
        is_untitled: row.untitled,
    }
}

fn link(link: prism::index::Backlink) -> PageLink {
    PageLink {
        source: link.source,
        target: link.target,
        kind: link.kind.into(),
        field: link.field,
        row: link.block.into_iter().map(|i| i as u32).collect(),
        context: link.context,
    }
}

fn task(task: prism::index::TaskRow) -> TaskInfo {
    TaskInfo { path: task.path, row: task.block.into_iter().map(|i| i as u32).collect(), text: task.text, is_done: task.done }
}

fn typed_field(spec: prism::markup::FieldSpec) -> TypedField {
    let kind = match spec.kind {
        FieldKind::Text => FieldType::Text,
        FieldKind::Number => FieldType::Number,
        FieldKind::Date => FieldType::Date,
        FieldKind::Link => FieldType::Link,
        FieldKind::Url => FieldType::Url,
        FieldKind::Flag => FieldType::Flag,
        FieldKind::Choice(options) => FieldType::Choice { options },
    };
    TypedField { name: spec.name, kind }
}

fn report(report: Report) -> SyncReport {
    SyncReport {
        summary: report.to_string(),
        seconds: report.duration().as_secs_f64(),
        committed: report.committed,
        pulled: report.pulled as u32,
        pushed: report.pushed,
        changed: report.changed,
        conflicted: report.conflicted,
        skipped_large_files: report.skipped_large_files.into_iter().map(|(path, _)| path).collect(),
    }
}

fn event(event: Event) -> EngineEvent {
    match event {
        Event::SyncStarted(mode) => EngineEvent::SyncStarted { is_full: mode == Mode::Full },
        Event::SyncFinished(Ok(done)) => EngineEvent::SyncFinished { report: report(done) },
        Event::SyncFinished(Err(failure)) => {
            EngineEvent::SyncFailed { message: failure.message, will_retry: failure.will_retry, needs_sign_in: failure.needs_sign_in }
        }
        Event::FilesChanged(paths) => EngineEvent::FilesChanged { paths },
        Event::IndexUpdated { changed, .. } => EngineEvent::IndexUpdated { paths: changed },
        Event::IndexFailed(message) => EngineEvent::IndexFailed { message },
        Event::Relay(prism::relay::ListenerEvent::Connected) => EngineEvent::RelayConnected,
        Event::Relay(prism::relay::ListenerEvent::Push { after }) => EngineEvent::RelayPush { after },
        Event::Relay(prism::relay::ListenerEvent::Disconnected { reason, retry_in }) => {
            EngineEvent::RelayDisconnected { reason, retry_seconds: retry_in.as_secs_f64() }
        }
    }
}

/// The pages a river's cards show, by path.
fn held_paths(db: &Connection, cards: &[river::Card]) -> std::collections::HashSet<String> {
    cards.iter().filter_map(|card| Catalog::resolve(db, &card.title).ok().flatten()).map(|resolved| resolved.path().to_owned()).collect()
}

fn card(card: &river::Card) -> RiverCard {
    RiverCard {
        title: card.title.clone(),
        focus: card.focus.clone(),
        folded_rows: card.folded_rows.iter().map(|row| RiverFoldedRow { index: row.index as u32, text: row.text.clone() }).collect(),
        place_rank: card.place.as_ref().map(|(rank, _)| *rank),
        place_key: card.place.as_ref().map(|(_, key)| key.clone()),
    }
}

fn to_card(card: RiverCard) -> river::Card {
    river::Card {
        title: card.title,
        focus: card.focus,
        folded_rows: card.folded_rows.into_iter().map(|row| river::FoldedRow { index: row.index as usize, text: row.text }).collect(),
        place: card.place_rank.map(|rank| (rank, card.place_key.unwrap_or_default())),
    }
}

/// A graph, kept synced and indexed in the background.
///
/// Make one per graph, keep it for as long as the graph is open, and
/// drop it to stop. Every method may be called from any thread.
#[derive(uniffi::Object)]
pub struct PrismEngine {
    engine: Engine,
    /// A connection of this object's own to the indices, to answer from.
    index: Mutex<Connection>,
    observer: Arc<Mutex<Option<Arc<dyn EngineObserver>>>>,
}

impl PrismEngine {
    fn make(engine: Engine) -> Result<Arc<PrismEngine>> {
        let index = Mutex::new(engine.index()?);
        let observer: Arc<Mutex<Option<Arc<dyn EngineObserver>>>> = Arc::default();
        // Events are passed on from a thread of their own, which ends
        // when the engine does.
        let (events, current) = (engine.subscribe(), observer.clone());
        std::thread::Builder::new()
            .name("prism-events".into())
            .spawn(move || {
                for engine_event in events {
                    let observer = current.lock().ok().and_then(|observer| observer.clone());
                    if let Some(observer) = observer {
                        observer.on_event(event(engine_event));
                    }
                }
            })
            .map_err(|e| PrismError::Failed(e.to_string()))?;
        Ok(Arc::new(PrismEngine { engine, index, observer }))
    }

    fn db(&self) -> MutexGuard<'_, Connection> {
        self.index.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn config(options: EngineOptions, token: Option<Arc<dyn TokenProvider>>) -> EngineConfig {
        let mut schedule = Schedule::default();
        if let Some(idle) = options.idle_seconds.filter(|s| s.is_finite() && *s >= 0.0) {
            schedule.idle = Duration::from_secs_f64(idle);
        }
        let identity = match (options.author_name, options.author_email) {
            (Some(name), Some(email)) => Some(Identity::new(name, email)),
            _ => None,
        };
        EngineConfig {
            sync: Config { device: options.device, identity, exclude: options.exclude, ..Config::default() },
            schedule,
            auth: match token {
                Some(provider) => Auth::source(move || provider.token().map_err(|e| e.to_string())),
                None => Auth::Default,
            },
            index_path: options.index_path.map(Into::into),
        }
    }
}

#[uniffi::export]
impl PrismEngine {
    /// Opens the graph at `root`, which must be a git repository's
    /// working tree. Its indices are brought up to date at once.
    #[uniffi::constructor(default(token = None))]
    pub fn open(root: String, options: EngineOptions, token: Option<Arc<dyn TokenProvider>>) -> Result<Arc<PrismEngine>> {
        PrismEngine::make(Engine::start(&root, PrismEngine::config(options, token))?)
    }

    /// Clones a repository into `root`, and opens it. Waits for the clone.
    /// `watcher`, if given, is told how far along the clone is.
    #[uniffi::constructor(default(token = None, watcher = None))]
    pub fn clone_repository(
        url: String,
        root: String,
        options: EngineOptions,
        token: Option<Arc<dyn TokenProvider>>,
        watcher: Option<Arc<dyn CloneWatcher>>,
    ) -> Result<Arc<PrismEngine>> {
        let config = PrismEngine::config(options, token);
        PrismEngine::make(Engine::clone_watched(&url, &root, config, |progress| {
            if let Some(watcher) = &watcher {
                let part = match progress.part {
                    prism::sync::ClonePart::Receiving => ClonePart::Receiving,
                    prism::sync::ClonePart::Resolving => ClonePart::Resolving,
                    prism::sync::ClonePart::CheckingOut => ClonePart::CheckingOut,
                };
                watcher.on_progress(CloneProgress {
                    part,
                    fraction: progress.fraction(),
                    done: progress.done as u64,
                    total: progress.total as u64,
                    bytes: progress.bytes as u64,
                });
            }
        })?)
    }

    /// Makes a new, empty graph at `root` — a repository with no commits
    /// yet, its remote `origin` at `remote_url` when one is given — and
    /// opens it.
    #[uniffi::constructor(default(remote_url = None, token = None))]
    pub fn create(root: String, remote_url: Option<String>, options: EngineOptions, token: Option<Arc<dyn TokenProvider>>) -> Result<Arc<PrismEngine>> {
        let repo = prism::sync::Repository::init(&root, "main").map_err(prism::Error::from)?;
        if let Some(url) = remote_url {
            repo.set_remote("origin", &url).map_err(prism::Error::from)?;
        }
        drop(repo);
        PrismEngine::make(Engine::start(&root, PrismEngine::config(options, token))?)
    }

    /// Who is told what the engine does; nobody, for `nil`.
    pub fn set_observer(&self, observer: Option<Arc<dyn EngineObserver>>) {
        if let Ok(mut current) = self.observer.lock() {
            *current = observer;
        }
    }

    // --- Files -------------------------------------------------------------

    /// A file's text; nothing when there is no such file.
    pub fn read(&self, path: String) -> Result<Option<String>> {
        Ok(self.engine.graph().read(&path)?)
    }

    /// Writes a file — atomically, and only when it differs — and has it
    /// indexed and, in a while, synced. Says whether anything was written.
    pub fn write(&self, path: String, content: String) -> Result<bool> {
        Ok(self.engine.write(&path, &content)?)
    }

    /// Saves a draft without overwriting what changed underneath it:
    /// `base` is the file as the editor last saw it.
    pub fn save_merging(&self, path: String, draft: String, base: Option<String>) -> Result<SaveResult> {
        let saved = self.engine.save_merging(&path, &draft, base.as_deref())?;
        Ok(SaveResult { content: saved.content, was_merged: saved.merged, is_conflicted: saved.conflicted })
    }

    /// Makes a new note with a title; answers its path. A page already
    /// there is left as it is.
    pub fn create_note(&self, title: String) -> Result<String> {
        Ok(self.engine.create_note(&title)?)
    }

    /// The path a new page of this title would take.
    pub fn path_for_title(&self, title: String) -> String {
        self.engine.path_for_title(&title)
    }

    /// Keeps a file in `assets/` under a readable name, never over
    /// another. Answers the path to link to.
    pub fn add_asset(&self, name: String, content: Vec<u8>) -> Result<String> {
        Ok(self.engine.add_asset(&name, &content)?)
    }

    pub fn delete(&self, path: String) -> Result<bool> {
        Ok(self.engine.delete(&path)?)
    }

    /// Renames a page and relinks the graph: every page that linked to
    /// the old title, and every river that held it, names the new one.
    pub fn rename_note(&self, path: String, new_title: String) -> Result<RenameResult> {
        let renamed = self.engine.rename_note(&path, &new_title)?;
        Ok(RenameResult { old_title: renamed.old_title, new_title: renamed.new_title, rewritten: renamed.rewritten })
    }

    /// Changes one of a page's aliases, and rewrites every link written
    /// with the old one. The result's titles are the alias before and after.
    pub fn rename_alias(&self, path: String, alias: String, new_alias: String) -> Result<RenameResult> {
        let renamed = self.engine.rename_alias(&path, &alias, &new_alias)?;
        Ok(RenameResult { old_title: renamed.old_title, new_title: renamed.new_title, rewritten: renamed.rewritten })
    }

    /// Takes one of a page's aliases away; links written with it are
    /// rewritten with the page's title.
    pub fn remove_alias(&self, path: String, alias: String) -> Result<RenameResult> {
        let renamed = self.engine.remove_alias(&path, &alias)?;
        Ok(RenameResult { old_title: renamed.old_title, new_title: renamed.new_title, rewritten: renamed.rewritten })
    }

    /// Checks a task off, or opens it again, as `open_tasks` listed it:
    /// by its page, row and text. It is found by its text where the page
    /// has changed since. Answers the row it was found at; `nil` when
    /// the page has no such task any more.
    pub fn set_task(&self, path: String, row: Vec<u32>, text: String, done: bool) -> Result<Option<Vec<u32>>> {
        let row: Vec<usize> = row.into_iter().map(|i| i as usize).collect();
        Ok(self.engine.set_task(&path, &row, &text, done)?.map(|found| found.into_iter().map(|i| i as u32).collect()))
    }

    /// Something in the graph's folder changed, by another hand, and
    /// nobody knows what: every file is looked at. Prefer
    /// `paths_changed` where the paths are known.
    pub fn note_changed(&self) {
        self.engine.note_changed();
    }

    /// These files changed, by another hand: index them now, and sync
    /// them once writing pauses. Paths are the graph's: `notes/atlas.md`.
    pub fn paths_changed(&self, paths: Vec<String>) {
        self.engine.paths_changed(&paths);
    }

    /// Where a graph-relative path is on disk: for showing a picture.
    pub fn absolute_path(&self, path: String) -> Result<String> {
        Ok(self.engine.graph().locate(&path)?.to_string_lossy().into_owned())
    }

    // --- Sync --------------------------------------------------------------

    /// Asks for a full sync, now: at launch, on coming to the front.
    pub fn sync(&self) {
        self.engine.sync();
    }

    /// Asks for what is written to be pushed now: on going to the background.
    pub fn push(&self) {
        self.engine.push();
    }

    /// The remote moved — a silent push said so: sync.
    pub fn remote_changed(&self) {
        self.engine.remote_changed();
    }

    /// A cycle, now, waited for. For a background wake that must say
    /// when it is done. Call it off the main thread.
    pub fn sync_now(&self, full: bool) -> Result<SyncReport> {
        Ok(report(self.engine.sync_blocking(if full { Mode::Full } else { Mode::Push })?))
    }

    /// Asks a cycle under way to stop at its next safe point: the system
    /// is taking the app's time back.
    pub fn stop_sync(&self) {
        self.engine.stop_sync();
    }

    /// Waits until everything asked so far is done: what was written is
    /// indexed. Call it off the main thread.
    pub fn settle(&self) {
        self.engine.settle();
    }

    pub fn status(&self) -> SyncStatus {
        match self.engine.status() {
            Status::Idle => SyncStatus::Idle,
            Status::Syncing => SyncStatus::Syncing,
            Status::Synced(at) => SyncStatus::Synced { at: at.duration_since(UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0) },
            Status::Failed(failure) => SyncStatus::Failed { message: failure.message, will_retry: failure.will_retry, needs_sign_in: failure.needs_sign_in },
        }
    }

    /// Where the graph's remote is.
    pub fn remote_url(&self) -> Option<String> {
        self.engine.remote_url().map(str::to_owned)
    }

    /// Listens to a sync relay for pushes to the graph's repository,
    /// which must be on GitHub.
    pub fn listen(&self, relay: String) -> Result<()> {
        Ok(self.engine.listen(&relay)?)
    }

    /// Stops listening to the relay, if it was.
    pub fn stop_listening(&self) {
        self.engine.stop_listening();
    }

    /// Tells a relay this phone's push token (hex), for the graph's
    /// repository: a silent push then wakes the app when another device
    /// pushes, and the app answers it with `remoteChanged`. `topic` is
    /// the app's bundle identifier; `sandbox`, whether it is signed for
    /// development. Waits for the relay: not for the main thread.
    pub fn register_phone(&self, relay: String, push_token: String, topic: String, sandbox: bool) -> Result<()> {
        Ok(self.engine.register_phone(&relay, &push_token, &topic, sandbox)?)
    }

    /// Takes this phone's push token back from a relay.
    pub fn unregister_phone(&self, relay: String, push_token: String) -> Result<()> {
        Ok(self.engine.unregister_phone(&relay, &push_token)?)
    }

    /// Watches the graph's folder for writes made around the engine.
    pub fn watch(&self) -> Result<()> {
        Ok(self.engine.watch()?)
    }

    // --- Pages -------------------------------------------------------------

    /// What a link's name leads to: a date first, then a title, an
    /// alias, a part of a title. Nothing: a page waiting to be written.
    pub fn resolve(&self, name: String) -> Result<Option<ResolvedPage>> {
        Ok(Catalog::resolve(&self.db(), &name)?
            .map(|resolved| ResolvedPage { exists: matches!(resolved, Resolved::Note(_)), path: resolved.path().to_owned() }))
    }

    pub fn page(&self, path: String) -> Result<Option<PageInfo>> {
        Ok(Catalog::get(&self.db(), &path)?.map(page))
    }

    /// Whether this engine's questions see private pages: listings,
    /// search, backlinks, tasks and queries alike. They do not, until
    /// asked to.
    pub fn set_shows_private(&self, show: bool) -> Result<()> {
        Ok(prism::index::show_private(&self.db(), show)?)
    }

    pub fn shows_private(&self) -> Result<bool> {
        Ok(prism::index::shows_private(&self.db())?)
    }

    /// Every page, by title.
    pub fn all_pages(&self) -> Result<Vec<PageInfo>> {
        Ok(Catalog::all(&self.db())?.into_iter().map(page).collect())
    }

    /// Pages whose title or alias starts with, or has a word starting
    /// with, what was typed: a chooser's first answer.
    pub fn complete(&self, typed: String, limit: u32) -> Result<Vec<PageInfo>> {
        Ok(Catalog::complete(&self.db(), &typed, limit as usize)?.into_iter().map(page).collect())
    }

    /// Every name a page answers to, its title first.
    pub fn names(&self, path: String) -> Result<Vec<String>> {
        Ok(Catalog::names(&self.db(), &path)?)
    }

    /// Every tag, most used first.
    pub fn tags(&self) -> Result<Vec<TagCount>> {
        Ok(Catalog::tags(&self.db())?.into_iter().map(|(tag, pages)| TagCount { tag, pages: pages as u32 }).collect())
    }

    pub fn tags_of(&self, path: String) -> Result<Vec<String>> {
        Ok(Catalog::tags_of(&self.db(), &path)?)
    }

    pub fn tagged(&self, tag: String) -> Result<Vec<PageInfo>> {
        Ok(Catalog::tagged(&self.db(), &tag)?.into_iter().map(page).collect())
    }

    /// A page's frontmatter, as indexed.
    pub fn fields(&self, path: String) -> Result<Vec<PageField>> {
        Ok(Catalog::fields(&self.db(), &path)?.into_iter().map(|(key, values)| PageField { key, values }).collect())
    }

    /// What every page that has a field says for it — the field's first
    /// value, by the page's path. For what a list shows of each row.
    pub fn field_values(&self, key: String) -> Result<HashMap<String, String>> {
        Ok(Catalog::field_values(&self.db(), &key)?.into_iter().collect())
    }

    /// The typed fields a page's tags give it: the form to show for it.
    pub fn schema(&self, path: String) -> Result<Vec<TypedField>> {
        Ok(Catalog::schema(&self.db(), &path)?.into_iter().map(typed_field).collect())
    }

    /// The typed fields a tag gives the pages tagged with it.
    pub fn field_specs(&self, tag: String) -> Result<Vec<TypedField>> {
        Ok(Catalog::field_specs(&self.db(), &tag)?.into_iter().map(typed_field).collect())
    }

    // --- Links, search, tasks ----------------------------------------------

    /// The links to a page, by every name it answers to.
    pub fn backlinks(&self, path: String) -> Result<Vec<PageLink>> {
        let db = self.db();
        // Only the links that lead here: of two pages with one title, a link by it is one page's.
        if Catalog::get(&db, &path)?.is_some() {
            return Ok(Links::leading_to(&db, &path)?.into_iter().map(link).collect());
        }
        // Not written yet, or a day: linked to by what it would be called.
        let mut names: Vec<String> = NoteKind::link_name(&path).map(str::to_owned).into_iter().collect();
        if !NoteKind::is_unnamed(&path) {
            names.push(NoteKind::path_title(&path));
        }
        Ok(Links::backlinks(&db, &names)?.into_iter().map(link).collect())
    }

    /// The pages that link to a page, each with its links there: newest
    /// first. Rivers, which are not pages, are left out.
    pub fn linked_from(&self, path: String) -> Result<Vec<LinkedFrom>> {
        let links = self.backlinks(path.clone())?;
        let db = self.db();
        let mut order: Vec<String> = Vec::new();
        let mut by_source: HashMap<String, Vec<PageLink>> = HashMap::new();
        for link in links {
            // A page's links to itself are not what links to it.
            if link.source == path {
                continue;
            }
            if !by_source.contains_key(&link.source) {
                order.push(link.source.clone());
            }
            by_source.entry(link.source.clone()).or_default().push(link);
        }
        let mut found = Vec::with_capacity(order.len());
        for source in order {
            let Some(row) = Catalog::get(&db, &source)? else { continue };
            let links = by_source.remove(&source).unwrap_or_default();
            found.push(LinkedFrom { page: page(row), links });
        }
        found.sort_by(|a, b| b.page.modified.cmp(&a.page.modified).then_with(|| a.page.title.cmp(&b.page.title)));
        Ok(found)
    }

    /// The links to a name, whether or not a page answers to it.
    pub fn links_to_name(&self, name: String) -> Result<Vec<PageLink>> {
        Ok(Links::backlinks(&self.db(), &[name])?.into_iter().map(link).collect())
    }

    /// The links written in a page.
    pub fn outgoing_links(&self, path: String) -> Result<Vec<PageLink>> {
        Ok(Links::outgoing(&self.db(), &path)?.into_iter().map(link).collect())
    }

    /// Names linked to that no page answers to, most wanted first.
    pub fn wanted_pages(&self) -> Result<Vec<WantedPage>> {
        Ok(Links::unresolved(&self.db())?.into_iter().map(|(name, links)| WantedPage { name, links: links as u32 }).collect())
    }

    /// The pages with every word typed, best first; the last word
    /// matches as a prefix.
    pub fn search(&self, typed: String, limit: u32) -> Result<Vec<SearchHit>> {
        Ok(self
            .engine
            .search(&self.db(), &typed, limit as usize)?
            .into_iter()
            .map(search_hit)
            .collect())
    }

    /// The PDFs with every word typed, best first, each under a page that
    /// shows it.
    pub fn search_papers(&self, typed: String, limit: u32) -> Result<Vec<SearchHit>> {
        Ok(self.engine.search_papers(&self.db(), &typed, limit as usize)?.into_iter().map(search_hit).collect())
    }

    /// The pictures pages show whose words have not been read: at most
    /// `limit`, as paths in the graph. The app reads each — with the
    /// device's own means — and says what it found with `set_picture_words`.
    pub fn pictures_unread(&self, limit: u32) -> Result<Vec<String>> {
        Ok(self.engine.pictures_unread(limit as usize)?)
    }

    /// Keeps the words read in a picture — none, for one without any:
    /// search then finds the pages showing it by them.
    pub fn set_picture_words(&self, asset: String, words: String) -> Result<()> {
        Ok(self.engine.set_picture_words(&asset, &words)?)
    }

    /// The pages left holding a conflict for a person to settle.
    pub fn conflicted_pages(&self) -> Result<Vec<PageInfo>> {
        Ok(Catalog::conflicted(&self.db())?.into_iter().map(page).collect())
    }

    /// The pages showing an asset (`assets/cat.png`).
    pub fn pages_showing(&self, asset: String) -> Result<Vec<String>> {
        let mut pages: Vec<String> = prism::index::Assets::used_in(&self.db(), &asset)?.into_iter().map(|used| used.path).collect();
        pages.dedup();
        Ok(pages)
    }

    /// The files in `assets/` that no page shows.
    pub fn unused_assets(&self) -> Result<Vec<String>> {
        Ok(prism::index::Assets::unused(&self.db())?)
    }

    /// The names more than one page claims as title or alias.
    pub fn duplicate_names(&self) -> Result<Vec<NameClash>> {
        Ok(Catalog::duplicates(&self.db())?.into_iter().map(|(name, paths)| NameClash { name, paths }).collect())
    }

    pub fn open_tasks(&self) -> Result<Vec<TaskInfo>> {
        Ok(Tasks::open(&self.db())?.into_iter().map(task).collect())
    }

    pub fn tasks_in(&self, path: String) -> Result<Vec<TaskInfo>> {
        Ok(Tasks::in_note(&self.db(), &path)?.into_iter().map(task).collect())
    }

    /// Runs a query block's body. `this` is the title of the page the
    /// query is in, for `{this}`.
    pub fn run_query(&self, body: String, this: Option<String>) -> Result<QueryOutcome> {
        use prism::index::Show;
        let options = prism::index::QueryOptions { this: this.as_deref() };
        let found = prism::index::query::run_text(&self.db(), &body, &options)?;
        Ok(QueryOutcome {
            total: found.total as u32,
            show: match found.show {
                Show::List => QueryShow::List,
                Show::Inline => QueryShow::Inline,
                Show::Table => QueryShow::Table,
                Show::Cards => QueryShow::Cards,
                Show::Count => QueryShow::Count,
                Show::Tree => QueryShow::Tree,
            },
            columns: found.columns,
            pages: found.pages.into_iter().map(page).collect(),
        })
    }

    // --- Rivers ------------------------------------------------------------

    // --- This device's own ---------------------------------------------------

    /// A value this device keeps about the graph, by name: which rivers
    /// are open, how they are folded. Never committed, never synced.
    pub fn local_value(&self, name: String) -> Result<Option<String>> {
        Ok(self.engine.local().get(&name)?)
    }

    /// Keeps a value under a name; `nil` forgets it.
    pub fn set_local_value(&self, name: String, value: Option<String>) -> Result<()> {
        Ok(self.engine.local().set(&name, value.as_deref())?)
    }

    /// The names kept that start with a prefix, sorted.
    pub fn local_names(&self, prefix: String) -> Result<Vec<String>> {
        Ok(self.engine.local().names(&prefix)?)
    }

    /// The graph's saved rivers, by name.
    pub fn river_names(&self) -> Vec<String> {
        self.engine.graph().river_names()
    }

    pub fn river(&self, name: String) -> Result<Option<SavedRiver>> {
        Ok(self.engine.graph().river(&name)?.map(|river| SavedRiver {
            cards: river.cards.iter().map(card).collect(),
            query: river.query.as_ref().map(ToString::to_string),
            placed: river.placed.iter().map(card).collect(),
            folded: river.folded,
            pinned: river.pinned,
            opened: river.opened,
            hidden: river.hidden,
            icon: river.icon,
            color: river.color,
            place: river.place,
        }))
    }

    /// Every saved river, as a list of them shows it: by its place, then by name.
    pub fn river_shelf(&self) -> Result<Vec<RiverEntry>> {
        let mut entries = Vec::new();
        for name in self.river_names() {
            let Some(river) = self.engine.graph().river(&name)? else { continue };
            let mut count = river.cards.len();
            if let Some(query) = &river.query {
                let held = held_paths(&self.db(), &river.cards);
                let found = prism::index::query::run_text(&self.db(), &query.to_string(), &prism::index::QueryOptions { this: None })?;
                count += found.pages.iter().filter(|row| !held.contains(&row.path) && !river.hidden.contains(&row.title) && !NoteKind::link_name(&row.path).is_some_and(|name| river.hidden.iter().any(|hidden| hidden == name))).count();
            }
            entries.push(RiverEntry { name, icon: river.icon, color: river.color, place: river.place, is_query: river.query.is_some(), count: count as u32 });
        }
        entries.sort_by(|a, b| match (a.place, b.place) {
            (Some(x), Some(y)) => x.partial_cmp(&y).unwrap_or(std::cmp::Ordering::Equal),
            (Some(_), None) => std::cmp::Ordering::Less,
            (None, Some(_)) => std::cmp::Ordering::Greater,
            (None, None) => a.name.to_lowercase().cmp(&b.name.to_lowercase()),
        });
        Ok(entries)
    }

    /// A saved river with its pages: its cards resolved, and its query run.
    pub fn river_pages(&self, name: String) -> Result<Option<RiverPages>> {
        let Some(river) = self.river(name)? else { return Ok(None) };
        let db = self.db();
        let mut held = Vec::with_capacity(river.cards.len());
        let mut paths = std::collections::HashSet::new();
        for card in &river.cards {
            let page = match Catalog::resolve(&db, &card.title)? {
                Some(Resolved::Note(path)) => Catalog::get(&db, &path)?.map(page),
                _ => None,
            };
            if let Some(page) = &page {
                paths.insert(page.path.clone());
            }
            held.push(ShownCard { card: card.clone(), page });
        }
        let mut found = Vec::new();
        if let Some(query) = &river.query {
            let outcome = prism::index::query::run_text(&db, query, &prism::index::QueryOptions { this: None })?;
            found = outcome.pages.into_iter().map(page).filter(|page| !paths.contains(&page.path) && !river.hidden.contains(&page.name) && !river.hidden.contains(&page.title)).collect();
        }
        Ok(Some(RiverPages { river, held, found }))
    }

    /// Saves a river under a name. Says whether its file changed.
    pub fn save_river(&self, name: String, river: SavedRiver) -> Result<bool> {
        // Made anew from what the app holds; saved over the file there
        // is, it keeps what that file has and a river does not read.
        let river = River {
            cards: river.cards.into_iter().map(to_card).collect(),
            query: river.query.map(|body| prism::markup::Query::parse(&body)),
            placed: river.placed.into_iter().map(to_card).collect(),
            folded: river.folded,
            pinned: river.pinned,
            opened: river.opened,
            hidden: river.hidden,
            icon: river.icon,
            color: river.color,
            place: river.place,
            source: None,
        };
        Ok(self.engine.save_river(&name, &river)?)
    }

    pub fn delete_river(&self, name: String) -> Result<bool> {
        Ok(self.engine.delete(&river::path(&name))?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn graph(files: &[(&str, &str)]) -> (tempfile::TempDir, Arc<PrismEngine>) {
        let dir = tempfile::tempdir().unwrap();
        for (path, text) in files {
            let file = dir.path().join(path);
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::write(file, text).unwrap();
        }
        let options = EngineOptions {
            device: None,
            author_name: Some("T".into()),
            author_email: Some("t@example.com".into()),
            exclude: vec![],
            idle_seconds: None,
            index_path: None,
        };
        let engine = PrismEngine::create(dir.path().to_string_lossy().into_owned(), None, options, None).unwrap();
        engine.settle();
        (dir, engine)
    }

    #[test]
    fn linked_from_groups_each_page_with_its_links() {
        let (_dir, engine) = graph(&[
            ("notes/atlas.md", "# Atlas\n\n- see [[Bike]]\n"),
            ("notes/bike.md", "# Bike\n\n- about [[Bike]] itself\n"),
            ("notes/cart.md", "# Cart\n\n- [[Bike]] one\n- [[Bike]] two\n"),
            ("rivers/Work.md", "- [[Bike]]\n"),
        ]);
        let found = engine.linked_from("notes/bike.md".into()).unwrap();
        let mut sources: Vec<(&str, usize)> = found.iter().map(|f| (f.page.path.as_str(), f.links.len())).collect();
        sources.sort();
        // Itself and the river are left out; Cart's two links are one entry.
        assert_eq!(sources, vec![("notes/atlas.md", 1), ("notes/cart.md", 2)]);
        assert_eq!(found.iter().find(|f| f.page.path == "notes/atlas.md").unwrap().page.title, "Atlas");
    }

    #[test]
    fn rivers_come_whole_in_one_question() {
        let (_dir, engine) = graph(&[
            ("notes/atlas.md", "# Atlas\n"),
            ("notes/bike.md", "---\ntags: [trip]\n---\n# Bike\n"),
            ("notes/cart.md", "---\ntags: [trip]\n---\n# Cart\n"),
            ("rivers/Trips.md", "- [[Bike]]\n- [[Gone]]\n\n```query\ntag: trip\n```\n"),
            ("rivers/Work.md", "---\nplace: 1\n---\n- [[Atlas]]\n"),
        ]);
        let shelf = engine.river_shelf().unwrap();
        let names: Vec<&str> = shelf.iter().map(|r| r.name.as_str()).collect();
        assert_eq!(names, vec!["Work", "Trips"]);
        let trips = &shelf[1];
        assert!(trips.is_query);
        // Two held, and Cart found besides Bike, which is held.
        assert_eq!(trips.count, 3);

        let pages = engine.river_pages("Trips".into()).unwrap().unwrap();
        let held: Vec<Option<&str>> = pages.held.iter().map(|c| c.page.as_ref().map(|p| p.path.as_str())).collect();
        assert_eq!(held, vec![Some("notes/bike.md"), None]);
        let found: Vec<&str> = pages.found.iter().map(|p| p.path.as_str()).collect();
        assert_eq!(found, vec!["notes/cart.md"]);
    }
}
