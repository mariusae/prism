//! A note open for writing, for Swift: `prism_markup::Session`, with
//! offsets in UTF-16 — a text view's own.
//!
//! [`NoteEditor`] is what an editor component holds. Its text view shows
//! what the session projects of the note's tree, and hands every change
//! made in it back to the session; the session, not the view, is the note.

use crate::document::{FrontmatterField, NoteMeta};
use crate::engine::RiverFoldedRow;
use prism::markup::editor::{self, Command, CompletionKind, Layout, LineKind, RowKind, RunKind};
use prism::markup::river::FoldedRow;
use prism::markup::{inline, Note, Session, Style, Value};
use std::collections::HashMap;
use std::ops::Range;
use std::sync::{Arc, Mutex, MutexGuard};

/// Byte offsets of a text as UTF-16 offsets, and back, each in one pass.
struct Offsets {
    /// For each byte offset that starts a character (and the end): the
    /// UTF-16 units before it.
    utf16: Vec<u32>,
}

impl Offsets {
    fn of(text: &str) -> Offsets {
        let mut utf16 = vec![0u32; text.len() + 1];
        let mut units = 0u32;
        for (at, c) in text.char_indices() {
            for inside in 0..c.len_utf8() {
                utf16[at + inside] = units;
            }
            units += c.len_utf16() as u32;
        }
        utf16[text.len()] = units;
        Offsets { utf16 }
    }

    fn to16(&self, byte: usize) -> u32 {
        self.utf16[byte.min(self.utf16.len() - 1)]
    }

    /// The byte offset of a UTF-16 offset: the first byte at or past it.
    fn to8(&self, utf16: u32) -> usize {
        self.utf16.partition_point(|units| *units < utf16).min(self.utf16.len() - 1)
    }
}

/// The text a view shows: the session's, with each link to a page — one
/// atom there — shown as that atom and then its label's words, so that the
/// words of a long title wrap as any words do. The atom stays, first: the
/// room for the link's icon. Offsets of the shown text are UTF-16.
struct Shown {
    text: String,
    /// For each byte offset of the session's text that starts a character
    /// (and its end): the UTF-16 units before it in the shown text.
    utf16: Vec<u32>,
    /// Each label: its UTF-16 span in the shown text — its atom's offset,
    /// and its words' end — and its atom's bytes in the session's text.
    labels: Vec<(u32, u32, Range<usize>)>,
}

impl Shown {
    /// The session's text, with these atoms — by byte offset — given these labels.
    fn of(raw: &str, expand: &[(usize, String)]) -> Shown {
        let mut utf16 = vec![0u32; raw.len() + 1];
        let mut text = String::with_capacity(raw.len() + expand.iter().map(|(_, label)| label.len()).sum::<usize>());
        let mut labels = Vec::with_capacity(expand.len());
        let mut next = expand.iter().peekable();
        let mut units = 0u32;
        for (at, c) in raw.char_indices() {
            for inside in 0..c.len_utf8() {
                utf16[at + inside] = units;
            }
            text.push(c);
            let start = units;
            units += c.len_utf16() as u32;
            while next.peek().is_some_and(|(byte, _)| *byte < at) {
                next.next();
            }
            if let Some((_, label)) = next.next_if(|(byte, _)| *byte == at) {
                text.push_str(label);
                units += label.encode_utf16().count() as u32;
                labels.push((start, units, at..at + c.len_utf8()));
            }
        }
        utf16[raw.len()] = units;
        Shown { text, utf16, labels }
    }

    fn to16(&self, byte: usize) -> u32 {
        self.utf16[byte.min(self.utf16.len() - 1)]
    }

    /// The session's byte offset of a place in the shown text. A place in
    /// a label's words is none of the session's: it is the link's start,
    /// or — `after` — its end, for a link is changed whole or not at all.
    fn to8(&self, utf16: u32, after: bool) -> usize {
        if let Some((_, _, atom)) = self.labels.iter().find(|(start, end, _)| *start < utf16 && utf16 < *end) {
            return if after { atom.end } else { atom.start };
        }
        self.utf16.partition_point(|units| *units < utf16).min(self.utf16.len() - 1)
    }

    /// A range of the shown text, in the session's bytes: a link it runs
    /// into is in it whole; a place in a label, its end.
    fn range(&self, start: u32, end: u32) -> Range<usize> {
        let end = end.max(start);
        if start == end {
            let at = self.to8(start, true);
            return at..at;
        }
        self.to8(start, false)..self.to8(end, true)
    }
}

/// A row's words, plain, as a view shows them: a link to a page by its
/// label — the one given, else its own, else its target — and a picture by
/// nothing; one line.
fn words_of(markdown: &str, labels: Option<&HashMap<String, String>>) -> String {
    use prism::markup::rich::{AtomKind, Mark, Rich, ATOM};
    let rich = Rich::parse(markdown);
    let mut out = String::with_capacity(rich.text.len());
    for (at, c) in rich.text.char_indices() {
        if c != ATOM {
            out.push(if c == '\n' || c == '\u{2028}' { ' ' } else { c });
            continue;
        }
        let atom = rich.runs.iter().find_map(|run| match &run.mark {
            Mark::Atom(atom) if run.range.start == at => Some(&atom.kind),
            _ => None,
        });
        if let Some(AtomKind::Page { target, label, embed: false }) = atom {
            let given = labels.and_then(|labels| labels.get(target)).filter(|label| !label.is_empty());
            out.push_str(given.or(label.as_ref()).unwrap_or(target));
        }
    }
    out.trim().to_owned()
}

/// Where two texts differ, in UTF-16: the range of the first that the
/// second replaces, and what with.
fn difference(before: &str, after: &str) -> (u32, u32, String) {
    let (was, is): (Vec<u16>, Vec<u16>) = (before.encode_utf16().collect(), after.encode_utf16().collect());
    let same = was.iter().zip(&is).take_while(|(a, b)| a == b).count();
    let tail = was[same..].iter().rev().zip(is[same..].iter().rev()).take_while(|(a, b)| a == b).count();
    let replacement = String::from_utf16_lossy(&is[same..is.len() - tail]);
    (same as u32, (was.len() - tail) as u32, replacement)
}

/// A row of a note's outline, as a search of a river's outlines lists it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BodyOutlineRow {
    /// Its place among all the note's rows, folded away or not: what
    /// [`NoteEditor::reveal_row`] is asked with.
    pub index: u32,
    /// How many rows it is under.
    pub depth: u32,
    /// Its words, plain: no Markdown.
    pub words: String,
    /// A heading's level.
    pub heading: Option<u8>,
    /// Its checkbox: open, or done.
    pub done: Option<bool>,
    pub has_children: bool,
}

/// What a line of a body is.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum BodyLineKind {
    Blank,
    Paragraph,
    Heading {
        level: u8,
    },
    /// A list item's first line: its number (for `1.`), its checkbox
    /// (open or done), and the bullet it is written with.
    Item {
        number: Option<u32>,
        done: Option<bool>,
        bullet: String,
    },
    Quote,
    /// A code fence's opening or closing line.
    Fence,
    /// A line inside a code fence.
    Code,
    Table,
    Rule,
}

/// One line of a body. Offsets are UTF-16.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BodyLine {
    pub start: u32,
    /// The line's end, before its line break.
    pub end: u32,
    pub kind: BodyLineKind,
    /// The spaces it is indented by.
    pub indent: u32,
    /// Where its words begin: after its indentation and marker.
    pub content: u32,
    /// How many list items it is inside.
    pub depth: u32,
    /// In an outline: whether the row is folded — the rows under it are
    /// not shown, and so are no lines of the body.
    pub is_folded: bool,
    /// In an outline: whether the row has rows under it, shown or not.
    pub has_children: bool,
    /// In an outline: whether the row, a link alone, is shown as the card
    /// of what it links to (`<!-- card -->` in the note).
    pub is_card: bool,
    /// A folded row: how many of the tasks hidden under it are done, and
    /// how many there are — its progress, though they are not shown.
    pub hidden_done: u32,
    pub hidden_tasks: u32,
}

/// What a stretch of a line means.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum BodyRunKind {
    /// Markup with nothing to show: hidden off the lines being written in.
    Markup,
    Strong,
    Emphasis,
    Strikethrough,
    Highlight,
    Code,
    /// A link to a page: its shown words.
    PageLink {
        target: String,
        is_embed: bool,
    },
    /// A link to the web: its shown words, or a bare address.
    WebLink {
        url: String,
    },
    Tag {
        name: String,
    },
    /// A picture: the whole of its markup.
    Image {
        source: String,
        alt: String,
        width: Option<f64>,
        height: Option<f64>,
    },
    /// A list item's bullet or number.
    Bullet,
    Checkbox {
        is_done: bool,
    },
    QuoteMark,
    Callout {
        kind: String,
    },
    /// A code fence's info string: `query`.
    FenceInfo {
        info: String,
    },
}

/// A stretch of a body, and what it means. Offsets are UTF-16.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct BodyRun {
    pub start: u32,
    pub end: u32,
    pub kind: BodyRunKind,
}

/// A body, read for a text view.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct BodyLayout {
    pub lines: Vec<BodyLine>,
    pub runs: Vec<BodyRun>,
}

/// A layout in the view's own offsets. `folds` says of each line of an
/// outline whether it is folded, and whether it has rows under it.
fn layout_of(read: Layout, offsets: &Shown, folds: &[(bool, bool)], cards: &[bool], hidden: &[(u32, u32)]) -> BodyLayout {
    let lines = read
        .lines
        .into_iter()
        .enumerate()
        .map(|(index, line)| BodyLine {
            start: offsets.to16(line.range.start),
            end: offsets.to16(line.range.end),
            kind: match line.kind {
                LineKind::Blank => BodyLineKind::Blank,
                LineKind::Paragraph => BodyLineKind::Paragraph,
                LineKind::Heading(level) => BodyLineKind::Heading { level },
                LineKind::Item { ordered, task, bullet } => BodyLineKind::Item { number: ordered, done: task, bullet: bullet.to_string() },
                LineKind::Quote => BodyLineKind::Quote,
                LineKind::Fence => BodyLineKind::Fence,
                LineKind::Code => BodyLineKind::Code,
                LineKind::Table => BodyLineKind::Table,
                LineKind::Rule => BodyLineKind::Rule,
            },
            indent: line.indent as u32,
            content: offsets.to16(line.content),
            depth: line.depth as u32,
            is_folded: folds.get(index).is_some_and(|fold| fold.0),
            has_children: folds.get(index).is_some_and(|fold| fold.1),
            is_card: cards.get(index).copied().unwrap_or(false),
            hidden_done: hidden.get(index).map_or(0, |tasks| tasks.0),
            hidden_tasks: hidden.get(index).map_or(0, |tasks| tasks.1),
        })
        .collect();
    let runs = read
        .runs
        .into_iter()
        .map(|run| BodyRun {
            start: offsets.to16(run.range.start),
            end: offsets.to16(run.range.end),
            kind: match run.kind {
                RunKind::Markup => BodyRunKind::Markup,
                RunKind::Strong => BodyRunKind::Strong,
                RunKind::Emphasis => BodyRunKind::Emphasis,
                RunKind::Strikethrough => BodyRunKind::Strikethrough,
                RunKind::Highlight => BodyRunKind::Highlight,
                RunKind::Code => BodyRunKind::Code,
                RunKind::PageLink { target, embed } => BodyRunKind::PageLink { target, is_embed: embed },
                RunKind::WebLink { url } => BodyRunKind::WebLink { url },
                RunKind::Tag { name } => BodyRunKind::Tag { name },
                RunKind::Image { source, alt, width, height } => BodyRunKind::Image { source, alt, width, height },
                RunKind::Bullet => BodyRunKind::Bullet,
                RunKind::Checkbox { done } => BodyRunKind::Checkbox { is_done: done },
                RunKind::QuoteMark => BodyRunKind::QuoteMark,
                RunKind::Callout { kind } => BodyRunKind::Callout { kind },
                RunKind::FenceInfo { info } => BodyRunKind::FenceInfo { info },
            },
        })
        .collect();
    BodyLayout { lines, runs }
}

/// Something an editor does to a body beyond typing a character.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum EditCommand {
    /// Return: a new line of the same sort.
    Newline,
    /// Delete at the start of a line's words: its marker is taken off.
    DeleteBackward,
    Indent,
    Outdent,
    MoveUp,
    MoveDown,
    DeleteRows,
    DuplicateRows,
    Bold,
    Italic,
    Strikethrough,
    Highlight,
    Code,
    /// A plain line → a checklist item → checked → a plain item.
    CycleChecklist,
    /// Made a task (`+ [ ]`), or a plain item again.
    ToggleTask,
    /// A click on a checkbox.
    ToggleCheckbox,
    Heading1,
    Heading2,
    Heading3,
    Bullet,
    Numbered,
    Quote,
    /// The rows above every sibling before them; below every one after.
    /// These, and the commands after them, are an outline's.
    MoveToTop,
    MoveToBottom,
    /// The rows under each row put out of sight; shown again.
    Fold,
    Unfold,
    ToggleFold,
    /// Shown as the card of what it links to, or as its words again.
    ToggleCard,
    /// Each row folded, with every row under it that has rows of its own.
    FoldCompletely,
    UnfoldCompletely,
    /// Every row of the note that has rows under it, folded.
    FoldAll,
    UnfoldAll,
    /// The open tasks and checklist items among the rows, checked.
    MarkDone,
    /// The checked rows right under each row, put after the rest.
    MoveDoneToBottom,
    /// Made a row of this kind, whatever it was.
    TurnParagraph,
    TurnBullet,
    /// `- [ ]`: a checklist item.
    TurnCheckbox,
    /// `+ [ ]`: a task.
    TurnTask,
    TurnNumbered,
    TurnHeading1,
    TurnHeading2,
    TurnHeading3,
    TurnQuote,
    /// ⌘↩, ⇧⌘↩, ⌥⌘↩: a new, empty row below the row's branch, above it, or its first child.
    InsertBelow,
    InsertAbove,
    InsertChild,
    /// ⌃⌥⌘↑ ⌃⌥⌘↓: moved among siblings, at their level.
    MoveUpKeepingLevel,
    MoveDownKeepingLevel,
    /// ⌃⌘⌫: the next row joined in, a space between.
    JoinRows,
    /// ⌃⌥⇧← / ⌃⌥⇧→.
    PromoteChildren,
    DemoteSiblings,
    /// ⌥⌘G: under a new row.
    Group,
    /// ⌃⌥K, ⌃⌥→, ⌃⌥←: the row alone, its children staying.
    DeleteRowOnly,
    IndentRowOnly,
    OutdentRowOnly,
    /// ⌥⌘9 ⌥⌘0 ⌃⌥⌘9 ⌃⌥⌘0: folded or shown a level at a time — the row's, or the note's.
    FoldByLevel,
    UnfoldByLevel,
    FoldAllByLevel,
    UnfoldAllByLevel,
    /// ⌃⌥↑ ⌃⌥↓: the row alone, a line up or down.
    MoveUpRowOnly,
    MoveDownRowOnly,
}

/// What a command comes to: text to replace, and where the selection
/// then stands. Offsets are UTF-16; the range is of the body as it was,
/// the selection of the body as it then is.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BodyEdit {
    pub start: u32,
    pub end: u32,
    pub replacement: String,
    pub selection_start: u32,
    pub selection_end: u32,
}

fn command(command: EditCommand) -> Command {
    match command {
        EditCommand::Newline => Command::Newline,
        EditCommand::DeleteBackward => Command::DeleteBackward,
        EditCommand::Indent => Command::Indent,
        EditCommand::Outdent => Command::Outdent,
        EditCommand::MoveUp => Command::MoveUp,
        EditCommand::MoveDown => Command::MoveDown,
        EditCommand::DeleteRows => Command::DeleteRows,
        EditCommand::DuplicateRows => Command::DuplicateRows,
        EditCommand::Bold => Command::Toggle(Style::Strong),
        EditCommand::Italic => Command::Toggle(Style::Emphasis),
        EditCommand::Strikethrough => Command::Toggle(Style::Strikethrough),
        EditCommand::Highlight => Command::Toggle(Style::Highlight),
        EditCommand::Code => Command::Toggle(Style::Code),
        EditCommand::CycleChecklist => Command::CycleChecklist,
        EditCommand::ToggleTask => Command::ToggleTask,
        EditCommand::ToggleCheckbox => Command::ToggleCheckbox,
        EditCommand::Heading1 => Command::Heading(1),
        EditCommand::Heading2 => Command::Heading(2),
        EditCommand::Heading3 => Command::Heading(3),
        EditCommand::Bullet => Command::Bullet,
        EditCommand::Numbered => Command::Numbered,
        EditCommand::Quote => Command::Quote,
        EditCommand::MoveToTop => Command::MoveToTop,
        EditCommand::MoveToBottom => Command::MoveToBottom,
        EditCommand::Fold => Command::Fold,
        EditCommand::Unfold => Command::Unfold,
        EditCommand::ToggleFold => Command::ToggleFold,
        EditCommand::ToggleCard => Command::ToggleCard,
        EditCommand::FoldCompletely => Command::FoldCompletely,
        EditCommand::UnfoldCompletely => Command::UnfoldCompletely,
        EditCommand::FoldAll => Command::FoldAll,
        EditCommand::UnfoldAll => Command::UnfoldAll,
        EditCommand::MarkDone => Command::MarkDone,
        EditCommand::MoveDoneToBottom => Command::MoveDoneToBottom,
        EditCommand::TurnParagraph => Command::Turn(RowKind::Paragraph),
        EditCommand::TurnBullet => Command::Turn(RowKind::Bullet),
        EditCommand::TurnCheckbox => Command::Turn(RowKind::Checkbox),
        EditCommand::TurnTask => Command::Turn(RowKind::Task),
        EditCommand::TurnNumbered => Command::Turn(RowKind::Numbered),
        EditCommand::TurnHeading1 => Command::Turn(RowKind::Heading(1)),
        EditCommand::TurnHeading2 => Command::Turn(RowKind::Heading(2)),
        EditCommand::TurnHeading3 => Command::Turn(RowKind::Heading(3)),
        EditCommand::TurnQuote => Command::Turn(RowKind::Quote),
        EditCommand::InsertBelow => Command::InsertBelow,
        EditCommand::InsertAbove => Command::InsertAbove,
        EditCommand::InsertChild => Command::InsertChild,
        EditCommand::MoveUpKeepingLevel => Command::MoveUpKeepingLevel,
        EditCommand::MoveDownKeepingLevel => Command::MoveDownKeepingLevel,
        EditCommand::JoinRows => Command::JoinRows,
        EditCommand::PromoteChildren => Command::PromoteChildren,
        EditCommand::DemoteSiblings => Command::DemoteSiblings,
        EditCommand::Group => Command::Group,
        EditCommand::DeleteRowOnly => Command::DeleteRowOnly,
        EditCommand::IndentRowOnly => Command::IndentRowOnly,
        EditCommand::OutdentRowOnly => Command::OutdentRowOnly,
        EditCommand::FoldByLevel => Command::FoldByLevel,
        EditCommand::UnfoldByLevel => Command::UnfoldByLevel,
        EditCommand::FoldAllByLevel => Command::FoldAllByLevel,
        EditCommand::UnfoldAllByLevel => Command::UnfoldAllByLevel,
        EditCommand::MoveUpRowOnly => Command::MoveUpRowOnly,
        EditCommand::MoveDownRowOnly => Command::MoveDownRowOnly,
    }
}

/// What can be done to a row of an outline: what a menu for it offers.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BodyRowInfo {
    pub is_folded: bool,
    /// Whether it has rows under it, shown or folded away.
    pub has_children: bool,
    /// How many rows its fold hides.
    pub hidden: u32,
    /// How many rows are shown under it: the lines after its own that go
    /// where it goes.
    pub shown: u32,
    /// Whether a row under it, however deep, is folded: Unfold
    /// Completely has something to do.
    pub folds_inside: bool,
    /// Whether it is unfolded and a row under it could be folded: Fold
    /// Completely has something to do.
    pub open_inside: bool,
    /// Its checkbox: open, or done. `nil` for a row without one.
    pub done: Option<bool>,
    /// Whether it is a plain bullet with checkboxes among the rows under it.
    pub has_checklist: bool,
    /// Whether Move Done to Bottom has something to do under it.
    pub done_to_move: bool,
    /// Whether it has a row before it at its level, and one after it.
    pub can_move_up: bool,
    pub can_move_down: bool,
}

/// A text that is a web or mail address and nothing else, trimmed: what,
/// pasted onto words, links them. `nil` for any other text.
#[uniffi::export]
pub fn web_address(text: String) -> Option<String> {
    inline::address(&text).map(str::to_owned)
}

/// A note open for writing: what an editor holds.
///
/// The note is here — its frontmatter, its title, its body as a tree —
/// not in the text view. The view shows [`text`](Self::text), dressed by
/// [`layout`](Self::layout); tells the editor what was typed
/// ([`replace`](Self::replace)) and which command was given
/// ([`perform`](Self::perform)); and does what the answer says. The file
/// to save is [`markdown`](Self::markdown).
#[derive(uniffi::Object)]
pub struct NoteEditor {
    session: Mutex<Session>,
    /// What links to pages are shown as, by target — once a view has said
    /// ([`set_link_labels`](Self::set_link_labels)); till then each is its atom alone.
    labels: Mutex<Option<HashMap<String, String>>>,
}

impl NoteEditor {
    fn session(&self) -> MutexGuard<'_, Session> {
        self.session.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn labels(&self) -> MutexGuard<'_, Option<HashMap<String, String>>> {
        self.labels.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// The session's text as the view shows it: each link to a page with its label, if labels are given.
    fn shown(&self, session: &Session) -> Shown {
        let labels = self.labels();
        let Some(labels) = labels.as_ref() else { return Shown::of(session.text(), &[]) };
        let text = session.text();
        if !text.contains(prism::markup::rich::ATOM) {
            return Shown::of(text, &[]);
        }
        let expand: Vec<(usize, String)> = session
            .layout()
            .runs
            .into_iter()
            .filter_map(|run| match run.kind {
                RunKind::PageLink { target, embed: false } if text.get(run.range.clone()) == Some("\u{FFFC}") => {
                    let label = labels.get(&target).filter(|label| !label.is_empty()).cloned().unwrap_or(target);
                    Some((run.range.start, label))
                }
                _ => None,
            })
            .collect();
        Shown::of(text, &expand)
    }

    /// A change of the session's, in the view's own offsets: what of the
    /// text as it was is replaced, found by comparing it with the text as
    /// it now is; and the selection, of the text as it now is.
    fn changing(&self, change: impl FnOnce(&mut Session, &Shown) -> Option<prism::markup::session::Change>) -> Option<BodyEdit> {
        let mut session = self.session();
        let before = self.shown(&session);
        let made = change(&mut session, &before)?;
        let after = self.shown(&session);
        let (start, end, replacement) = difference(&before.text, &after.text);
        Some(BodyEdit { start, end, replacement, selection_start: after.to16(made.selection.start), selection_end: after.to16(made.selection.end) })
    }
}

#[uniffi::export]
impl NoteEditor {
    /// Opens a note's file.
    #[uniffi::constructor]
    pub fn open(source: String) -> Arc<NoteEditor> {
        Arc::new(NoteEditor { session: Mutex::new(Session::new(&source)), labels: Mutex::new(None) })
    }

    /// The note's file, as it now is. What was not edited is as it was read.
    pub fn markdown(&self) -> String {
        self.session().markdown()
    }

    /// Whether the note is written as prose — its top level more
    /// paragraphs than list items: how it is shown when no one has said.
    pub fn reads_as_prose(&self) -> bool {
        self.session().reads_as_prose()
    }

    /// Shows the note as prose, or not: rows made at the top level are
    /// written as paragraphs from then on. Nothing is changed by it.
    pub fn set_prose(&self, prose: bool) {
        self.session().set_prose(prose);
    }

    /// What the view shows.
    pub fn text(&self) -> String {
        let session = self.session();
        self.shown(&session).text
    }

    /// The pages the note links to, as written: those a view gives labels for.
    pub fn link_targets(&self) -> Vec<String> {
        let mut targets: Vec<String> = Vec::new();
        for run in self.session().layout().runs {
            if let RunKind::PageLink { target, embed: false } = run.kind {
                if !targets.contains(&target) {
                    targets.push(target);
                }
            }
        }
        targets
    }

    /// What each link to a page is shown as, by its target — its page's
    /// title, say. From then on each such link is its atom and then those
    /// words, which wrap as words do; one with none given, its target.
    /// The text changes: a view shows it again.
    pub fn set_link_labels(&self, labels: HashMap<String, String>) {
        *self.labels() = Some(labels);
    }

    /// What the view shows, read for drawing.
    pub fn layout(&self) -> BodyLayout {
        let session = self.session();
        layout_of(session.layout(), &self.shown(&session), &session.row_folds(), &session.row_cards(), &session.row_hidden_tasks())
    }

    /// What was typed, pasted or deleted in the view: a range of what it
    /// showed, replaced. The answer is what the view should now do —
    /// which is not always what was typed.
    pub fn replace(&self, start: u32, end: u32, replacement: String) -> BodyEdit {
        let edit = self.changing(|session, offsets| Some(session.replace(offsets.range(start, end), &replacement)));
        edit.unwrap_or(BodyEdit { start, end, replacement: String::new(), selection_start: start, selection_end: start })
    }

    /// What was pasted over a range of what the view shows: its lists kept
    /// as lists, its paragraphs as paragraphs — or, in an outline, a row
    /// each — with no empty rows for the blank lines between them. One
    /// line goes in as if it were typed.
    pub fn paste(&self, start: u32, end: u32, text: String) -> BodyEdit {
        let edit = self.changing(|session, offsets| Some(session.paste(offsets.range(start, end), &text)));
        edit.unwrap_or(BodyEdit { start, end, replacement: String::new(), selection_start: start, selection_end: start })
    }

    /// Carries out a command. `nil` when it has nothing to do there, and
    /// the view should do what it would have done.
    pub fn perform(&self, selection_start: u32, selection_end: u32, command: EditCommand) -> Option<BodyEdit> {
        self.changing(|session, offsets| session.perform(offsets.range(selection_start, selection_end), self::command(command)))
    }

    /// Carries out a command on some rows of an outline — lines of the
    /// body, counted from the first — wherever the caret is: the rows a
    /// finger is on, or those chosen together. Each takes what is under
    /// it along. The selection given is the view's own, and the answer
    /// says where it then is. For the commands done to rows; `nil` for one
    /// done at the caret, and as text.
    pub fn perform_on(&self, rows: Vec<u32>, selection_start: u32, selection_end: u32, command: EditCommand) -> Option<BodyEdit> {
        let rows: Vec<usize> = rows.into_iter().map(|row| row as usize).collect();
        self.changing(|session, offsets| {
            session.perform_on(&rows, offsets.range(selection_start, selection_end), self::command(command))
        })
    }

    /// Puts rows of an outline, with what is under them, before another
    /// row — one past the last for the end — at a depth: what carrying a
    /// row and letting go does. The depth counts the rows a row is under,
    /// and is held to what can be there (`drop_depth`). `nil` when that
    /// is where they already are.
    pub fn move_rows(&self, rows: Vec<u32>, before: u32, depth: u32, selection_start: u32, selection_end: u32) -> Option<BodyEdit> {
        let rows: Vec<usize> = rows.into_iter().map(|row| row as usize).collect();
        self.changing(|session, offsets| {
            session.move_rows(&rows, before as usize, depth as usize, offsets.range(selection_start, selection_end))
        })
    }

    /// Puts rows written as Markdown — carried from another note —
    /// before a row, at a depth: where `drop_depth`, asked with no
    /// rows, says they would go. One change, undone as one. `nil` in a
    /// note shown as text, and for Markdown with nothing in it.
    pub fn insert_rows(&self, markdown: String, before: u32, depth: u32, selection_start: u32, selection_end: u32) -> Option<BodyEdit> {
        self.changing(|session, offsets| {
            session.insert_rows(&markdown, before as usize, depth as usize, offsets.range(selection_start, selection_end))
        })
    }

    /// How deep rows carried would lie, put down before a row at a depth
    /// asked for: what `move_rows` would give them. `nil` where they
    /// cannot be put down: among the rows under one of them.
    pub fn drop_depth(&self, rows: Vec<u32>, before: u32, depth: u32) -> Option<u32> {
        let rows: Vec<usize> = rows.into_iter().map(|row| row as usize).collect();
        self.session().drop_depth(&rows, before as usize, depth as usize).map(|depth| depth as u32)
    }

    /// What can be done to a row of an outline. `nil` for no such row.
    pub fn row_info(&self, row: u32) -> Option<BodyRowInfo> {
        let info = self.session().row_info(row as usize)?;
        Some(BodyRowInfo {
            is_folded: info.folded,
            has_children: info.has_children,
            hidden: info.hidden as u32,
            shown: info.shown as u32,
            folds_inside: info.folds_inside,
            open_inside: info.open_inside,
            done: info.task,
            has_checklist: info.has_checklist,
            done_to_move: info.done_to_move,
            can_move_up: info.can_move_up,
            can_move_down: info.can_move_down,
        })
    }

    /// Some rows of an outline, with what is under them, as Markdown of
    /// their own: what copying them puts on the pasteboard, and what goes
    /// with them to another note.
    /// A row's own Markdown — what a view shows as rich words: for what
    /// is found in it (a link alone, pictures).
    pub fn row_markdown(&self, row: u32) -> Option<String> {
        self.session().row_markdown(row as usize)
    }

    /// The words chosen in the view, as Markdown: what copying them gives.
    pub fn markdown_between(&self, start: u32, end: u32) -> String {
        let session = self.session();
        let offsets = self.shown(&session);
        session.markdown_between(offsets.range(start, end))
    }

    pub fn markdown_of(&self, rows: Vec<u32>) -> String {
        let rows: Vec<usize> = rows.into_iter().map(|row| row as usize).collect();
        self.session().markdown_of(&rows)
    }

    /// Links the words selected to an address — `[words](address)` — or
    /// points the link they are the words of there: what pasting an
    /// address onto words does. `nil` when nothing is selected, when the
    /// selection spans lines, or when the address is none (`web_address`).
    pub fn link(&self, selection_start: u32, selection_end: u32, address: String) -> Option<BodyEdit> {
        self.changing(|session, offsets| session.link(offsets.range(selection_start, selection_end), &address))
    }

    /// Every row of the outline the view shows, under folds or not, in
    /// reading order: what a search of a river's outlines looks through.
    pub fn outline(&self) -> Vec<BodyOutlineRow> {
        self.session()
            .outline()
            .into_iter()
            .enumerate()
            .map(|(index, row)| BodyOutlineRow {
                index: index as u32,
                depth: row.depth as u32,
                words: words_of(&row.text, self.labels().as_ref()),
                heading: row.heading,
                done: row.task,
                has_children: row.has_children,
            })
            .collect()
    }

    /// Brings a row of the outline into sight — the rows it is under
    /// unfolded — and says where its words then start in the text, as
    /// the view shows it. `nil` for no such row, or one not shown. The
    /// view shows the text again if it changed.
    pub fn reveal_row(&self, index: u32) -> Option<u32> {
        let mut session = self.session();
        let at = session.reveal_row(index as usize)?;
        Some(self.shown(&session).to16(at))
    }

    /// The rows folded: each by its place among all the body's rows —
    /// shown or not — and its words. The form a river keeps them in, for
    /// an app to save and hand back.
    pub fn folded_rows(&self) -> Vec<RiverFoldedRow> {
        self.session().folded_rows().into_iter().map(|row| RiverFoldedRow { index: row.index as u32, text: row.text }).collect()
    }

    /// Folds these rows, and no others: as the app remembers them. A row
    /// is found by its words, at its place or nearest to it; one no
    /// longer there, or with nothing under it, is passed over. Says
    /// whether anything changed: if it did, the view shows other text,
    /// and what was done before cannot be undone after.
    pub fn set_folded_rows(&self, rows: Vec<RiverFoldedRow>) -> bool {
        let rows: Vec<FoldedRow> = rows.into_iter().map(|row| FoldedRow { index: row.index as usize, text: row.text }).collect();
        self.session().set_folded_rows(&rows)
    }

    // --- Focus: one row of the outline, shown as a note of its own ------------

    /// The name of a row shown — a line of the outline, counted from the
    /// first — given one now if it had none. A name is written in the
    /// note, after the row, where nothing shows it; it is what
    /// `set_focus` takes and what a river's card keeps. `nil` for a row
    /// that is no list's: only those can have rows under them.
    pub fn row_name(&self, row: u32) -> Option<String> {
        self.session().anchor_row(row as usize)
    }

    /// Shows only what is under the row of a name — or, given none, the
    /// whole note again. What is written is written in the note all the
    /// same, and `markdown` is the whole file. Says whether there is
    /// such a row; if not, the whole note is shown.
    pub fn set_focus(&self, name: Option<String>) -> bool {
        self.session().set_focus(name.as_deref())
    }

    /// Shows only where a page is spoken of: the first row that links to
    /// it by any of `names` — its file's name, its title, its aliases —
    /// with what is under that row. Nothing is named, and nothing in the
    /// note changes. Says whether there was such a row; if not, the whole
    /// note is shown.
    pub fn focus_on_links(&self, names: Vec<String>) -> bool {
        self.session().focus_on_links(&names)
    }

    /// Shows only the smallest row that holds every place one of `words`
    /// is said. Says whether there was one smaller than the note.
    pub fn focus_on_words(&self, words: Vec<String>) -> bool {
        self.session().focus_on_words(&words)
    }

    /// Shows only a row — at a path of the whole body, as a backlink's
    /// `row` says — and what is under it, the row itself written in with
    /// the rest: a place in the note, on a card of what links to a page.
    /// Says whether there is such a row; if not, the whole note is shown.
    pub fn focus_on_row(&self, row: Vec<u32>) -> bool {
        let path: Vec<usize> = row.into_iter().map(|index| index as usize).collect();
        self.session().focus_on_row(&path)
    }

    /// The name of the row focused on, when one is.
    pub fn focus(&self) -> Option<String> {
        self.session().focus()
    }

    /// The words of the row focused on, as they are written: the title
    /// of what is shown.
    pub fn focus_title(&self) -> Option<String> {
        self.session().focus_title()
    }

    /// The row focused on as it reads, its Markdown taken out.
    pub fn focus_label(&self) -> Option<String> {
        self.session().focus_label()
    }

    /// Writes the row focused on anew.
    pub fn set_focus_title(&self, title: String) {
        self.session().set_focus_title(&title)
    }

    /// The rows the row focused on is under, outermost first, each as
    /// it reads: the way to it from the note's top.
    pub fn focus_trail(&self) -> Vec<String> {
        self.session().focus_trail()
    }

    /// The name of a row the row focused on is under — `levels` 1 the
    /// one right over it — given one now if it had none: what to focus
    /// on to see more. `nil` when that far out is the whole note.
    pub fn focus_out(&self, levels: u32) -> Option<String> {
        self.session().focus_out(levels as usize)
    }

    /// Takes the last change back, structure and all.
    pub fn undo(&self) -> Option<BodyEdit> {
        self.changing(|session, _| session.undo())
    }

    pub fn redo(&self) -> Option<BodyEdit> {
        self.changing(|session, _| session.redo())
    }

    pub fn can_undo(&self) -> bool {
        self.session().can_undo()
    }

    pub fn can_redo(&self) -> bool {
        self.session().can_redo()
    }

    /// Whether nothing is written in the body.
    pub fn is_blank(&self) -> bool {
        self.session().body().is_blank()
    }

    /// Whether the note, kept at `path`, was never given a title: no
    /// first heading, and a file's name that says nothing.
    pub fn is_untitled(&self, path: String) -> bool {
        self.session().is_untitled(&path)
    }

    /// What the note, kept at `path`, is called, to be shown: its title;
    /// a day's, its date as it is read; never given one, its first words.
    pub fn title(&self, path: String) -> String {
        let title = self.session().title(&path);
        crate::shown_title(&path, title)
    }

    /// The words an untitled note could be titled by: its first line's.
    pub fn first_line(&self) -> Option<String> {
        self.session().first_line()
    }

    /// Takes the first line out of the body and gives its words: to
    /// title the note by. What it held under it moves up into its place.
    pub fn take_first_line(&self) -> Option<String> {
        self.session().take_first_line()
    }

    /// The title written in the note: its first heading's words, if it has one.
    pub fn heading(&self) -> Option<String> {
        self.session().heading()
    }

    /// Titles the note: its first heading, made if it had none.
    pub fn set_title(&self, title: String) {
        self.session().set_title(&title);
    }

    /// What the note says about itself, for a note kept at `path`.
    pub fn meta(&self, path: String) -> NoteMeta {
        let meta = Note::parse(&self.session().markdown()).meta(&path);
        NoteMeta { names: meta.names(), title: crate::shown_title(&path, meta.title), aliases: meta.aliases, tags: meta.tags, is_private: meta.private }
    }

    /// The frontmatter's entries, in the order written.
    pub fn fields(&self) -> Vec<FrontmatterField> {
        let session = self.session();
        let Some(front) = session.frontmatter() else { return Vec::new() };
        front.iter().map(|(key, value)| FrontmatterField { key: key.to_owned(), values: value.to_list(), is_list: matches!(value, Value::List(_)) }).collect()
    }

    /// Whether a field marks the note: it is there, with a value that
    /// does not say no. `pinned: 3` marks; `inbox: no` does not.
    pub fn is_marked(&self, key: String) -> bool {
        self.session().frontmatter().is_some_and(|front| front.flag(&key))
    }

    /// A field's first value, if it has one.
    pub fn field(&self, key: String) -> Option<String> {
        self.session().frontmatter().and_then(|front| front.list(&key).into_iter().next())
    }

    pub fn set_field(&self, key: String, value: String) {
        self.session().frontmatter_mut().set(&key, value);
    }

    /// Sets a field to a list, written an item a line.
    pub fn set_list_field(&self, key: String, values: Vec<String>) {
        self.session().frontmatter_mut().set_list_by_line(&key, values);
    }

    /// Takes a field out; and the frontmatter with it, if it was the last.
    pub fn remove_field(&self, key: String) -> bool {
        let mut session = self.session();
        let removed = session.frontmatter_mut().remove(&key);
        session.drop_empty_frontmatter();
        removed
    }
}

/// What is being typed that could be finished.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum BodyCompletionKind {
    Link,
    Embed,
    Tag,
    /// `@typed`: a page looked for, by name or by what it says, to link to.
    Mention,
    /// `/typed`: a command looked for by its name.
    Command,
}

/// A name half-typed at the caret. Offsets are UTF-16.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BodyCompletion {
    pub kind: BodyCompletionKind,
    /// What has been typed of it, after the `[[` or the `#`.
    pub typed: String,
    /// All of it, markup included: what choosing a name replaces.
    pub start: u32,
    pub end: u32,
}

/// What is being typed at the caret that could be finished, if anything.
#[uniffi::export]
pub fn completion_at(body: String, caret: u32) -> Option<BodyCompletion> {
    let offsets = Offsets::of(&body);
    let found = editor::completion(&body, offsets.to8(caret))?;
    Some(BodyCompletion {
        kind: match found.kind {
            CompletionKind::Link => BodyCompletionKind::Link,
            CompletionKind::Embed => BodyCompletionKind::Embed,
            CompletionKind::Tag => BodyCompletionKind::Tag,
            CompletionKind::Mention => BodyCompletionKind::Mention,
            CompletionKind::Command => BodyCompletionKind::Command,
        },
        typed: found.typed,
        start: offsets.to16(found.range.start),
        end: offsets.to16(found.range.end),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offsets_cross_in_utf16() {
        let editor = NoteEditor::open("- 🚀 **go** [[Café]]\n".into());
        let (body, layout) = (editor.text(), editor.layout());
        let units: Vec<u16> = body.encode_utf16().collect();
        let text = |run: &BodyRun| String::from_utf16(&units[run.start as usize..run.end as usize]).unwrap();
        assert!(layout.runs.iter().any(|run| run.kind == BodyRunKind::Strong && text(run) == "go"));
        // The page link is one character of the view, after "🚀 go ": 6 units in.
        assert!(layout.runs.iter().any(|run| matches!(&run.kind, BodyRunKind::PageLink { target, .. } if target == "Café") && run.start == 6));
        assert_eq!((layout.lines[0].content, layout.lines[0].end), (0, units.len() as u32));
        let typed = completion_at("🚀 see [[Caf".into(), 12).unwrap();
        assert_eq!((typed.kind, typed.typed.as_str(), typed.start, typed.end), (BodyCompletionKind::Link, "Caf", 7, 12));
    }

    #[test]
    fn a_link_to_a_page_is_shown_with_its_label_and_changed_whole() {
        let editor = NoteEditor::open("- notes from [[meeting-x]] then\n".into());
        assert_eq!(editor.text(), "notes from \u{FFFC} then");
        assert_eq!(editor.link_targets(), vec!["meeting-x".to_string()]);
        editor.set_link_labels(HashMap::from([("meeting-x".to_string(), "Meeting: Object model".to_string())]));
        let text = editor.text();
        assert_eq!(text, "notes from \u{FFFC}Meeting: Object model then");
        // The link's run covers its atom and its words.
        let layout = editor.layout();
        let link = layout.runs.iter().find(|run| matches!(&run.kind, BodyRunKind::PageLink { .. })).unwrap();
        assert_eq!((link.start, link.end), (11, 11 + 1 + 21));
        // Typed inside the words: after the link, and the link kept as it was.
        let edit = editor.replace(15, 15, "!".into());
        assert_eq!(editor.markdown(), "- notes from [[meeting-x]]! then\n");
        assert_eq!((edit.start, edit.end, edit.replacement.as_str(), edit.selection_start), (33, 33, "!", 34));
        // A character of its words deleted: the whole link goes.
        let edit = editor.replace(32, 33, String::new());
        assert_eq!(editor.markdown(), "- notes from ! then\n");
        assert_eq!((edit.start, edit.end, edit.replacement.as_str(), edit.selection_start), (11, 33, "", 11));
        // Copied across the words: the link, as Markdown.
        let editor = NoteEditor::open("- see [[a]] and [[b]]\n".into());
        editor.set_link_labels(HashMap::from([("a".to_string(), "Alpha".to_string())]));
        assert_eq!(editor.text(), "see \u{FFFC}Alpha and \u{FFFC}b");
        assert_eq!(editor.markdown_between(6, 14), "[[a]] and");
    }

    #[test]
    fn an_editor_is_the_note_and_the_view_follows_it() {
        let source = "---\ntags: [a]\n---\n# Atlas 🚀\n\n- one 🚀\n- two\n";
        let editor = NoteEditor::open(source.into());
        assert_eq!((editor.text().as_str(), editor.heading().as_deref()), ("one 🚀\ntwo", Some("Atlas 🚀")));
        // Typed after the rocket, in UTF-16 as a text view counts: "one 🚀" is 6 units.
        let edit = editor.replace(6, 6, "!".into());
        assert_eq!((edit.start, edit.end, edit.replacement.as_str(), edit.selection_start), (6, 6, "!", 7));
        // Return there: the view is told to put a line break in, and the note has a new row.
        let edit = editor.perform(7, 7, EditCommand::Newline).unwrap();
        assert_eq!((edit.start, edit.replacement.as_str(), edit.selection_start), (8, "\n", 8));
        assert_eq!(editor.markdown(), "---\ntags: [a]\n---\n# Atlas 🚀\n\n- one 🚀!\n- \n- two\n");
        // Indenting changes the note, and nothing the view shows.
        let edit = editor.perform(8, 8, EditCommand::Indent).unwrap();
        assert!(edit.start == edit.end && edit.replacement.is_empty() && edit.selection_start == 8);
        assert!(editor.undo().is_some() && editor.can_redo());
        // Its title and fields are its own.
        editor.set_title("Atlas".into());
        editor.set_field("pinned".into(), "true".into());
        assert!(editor.remove_field("tags".into()));
        assert_eq!(editor.markdown(), "---\npinned: true\n---\n# Atlas\n\n- one 🚀!\n- \n- two\n");
        assert_eq!(editor.meta("notes/atlas.md".into()).title, "Atlas");
        assert_eq!(editor.fields().len(), 1);
    }

    #[test]
    fn rows_fold_and_move_in_the_views_own_offsets() {
        let editor = NoteEditor::open("- 🚀 one\n  - 9:00–9:30 two\n  - 10:00 three\n- last\n".into());
        // Folded from elsewhere: the caret, in "last", stays in its word.
        let caret = editor.text().encode_utf16().count() as u32 - 2;
        let edit = editor.perform_on(vec![0], caret, caret, EditCommand::Fold).unwrap();
        assert_eq!((editor.text().as_str(), edit.selection_start), ("🚀 one\nlast", caret - 26));
        let lines = editor.layout().lines;
        assert_eq!((lines[0].is_folded, lines[0].has_children, lines[1].is_folded), (true, true, false));
        assert_eq!(editor.folded_rows(), [RiverFoldedRow { index: 0, text: "🚀 one".into() }]);
        assert_eq!(editor.row_info(0).map(|info| (info.is_folded, info.hidden, info.can_move_down)), Some((true, 2, true)));
        assert!(!editor.set_folded_rows(editor.folded_rows()) && editor.set_folded_rows(Vec::new()));
        assert_eq!(editor.text().lines().count(), 4);
        // Carried to the top; copied; an address pasted on a word.
        assert_eq!(editor.drop_depth(vec![3], 0, 4), Some(0));
        editor.move_rows(vec![3], 0, 0, 0, 0).unwrap();
        assert_eq!(editor.markdown_of(vec![0, 1]), "- last\n- 🚀 one\n  - 9:00–9:30 two\n  - 10:00 three\n");
        assert_eq!(web_address(" https://example.com ".into()).as_deref(), Some("https://example.com"));
        let edit = editor.link(0, 4, "https://example.com".into()).unwrap();
        // The view shows the words; the note has the link.
        assert!(editor.text().starts_with("last\n") && edit.selection_start == 4);
        assert!(editor.markdown().starts_with("- [last](https://example.com)\n"));
    }
}
