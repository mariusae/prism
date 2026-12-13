//! An editing session: a note being written, held as what it is.
//!
//! An editor does not edit text. It edits a note — its frontmatter, its
//! title, and its body as a tree of [`Block`]s — and a [`Session`] is that
//! note, open. A text view is only how the body is *shown* while it is
//! written: the session gives it a **projection** of the tree to display
//! ([`Session::text`], [`Session::layout`]), takes every change made in
//! the view as a change to the tree ([`Session::replace`],
//! [`Session::perform`]), and answers with what the view should then show
//! ([`Change`]).
//!
//! # Two ways of showing one tree
//!
//! A note is shown as rows, a row a block, as Bike shows an outline. The
//! view holds each block's words as they read — rich text, never its
//! Markdown ([`crate::rich`]); what kind of block it is — a bullet, a
//! task, a heading — and how deep, is for the view to draw beside them.
//! Return splits a block, Tab puts it under the one before, and every
//! such command is an operation on the tree ([`crate::outline`]). A
//! session's [`markdown`](Session::markdown) is the file, and what was
//! not edited is written as it was read.
//!
//! Offsets are bytes of the projection. In an outline, a line break
//! *inside* a block — a paragraph of two lines, a code block — is shown
//! as U+2028, so that a row is always one line of the view.

use crate::block::{Block, BlockKind, Document, Item, Marker, Task};
use crate::editor::{self, Command, Layout, Line, LineKind, RowKind};
use crate::frontmatter::Frontmatter;
use crate::inline;
use crate::note::name_key;
use crate::outline::{self, Path};
use crate::rich::{AtomKind, Mark, Rich};
use crate::river::FoldedRow;
use std::ops::Range;

/// What a view should do after the session changed: replace a range of
/// what it shows, and put the selection somewhere.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Change {
    /// The range to replace, of the projection as it was.
    pub range: Range<usize>,
    pub replacement: String,
    /// The selection after, in the projection as it then is.
    pub selection: Range<usize>,
}

/// A row of the outline, as a search of it lists it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutlineRow {
    /// How many rows it is under.
    pub depth: usize,
    /// Its words, as written: Markdown.
    pub text: String,
    /// A heading's level.
    pub heading: Option<u8>,
    /// A checkbox: open, or done.
    pub task: Option<bool>,
    pub has_children: bool,
}

/// A line break inside a block, as an outline shows it.
pub const SOFT_BREAK: char = '\u{2028}';

#[derive(Debug, Clone, PartialEq, Eq)]
struct RowSpan {
    path: Path,
    range: Range<usize>,
}

/// A note, open for writing. See the [module docs](self).
#[derive(Debug, Clone)]
pub struct Session {
    frontmatter: Option<Frontmatter>,
    /// The line that titles the note, with the blank lines after it: kept
    /// apart, since a card shows the title on its own.
    heading: String,
    body: Document,
    /// What the view shows.
    text: String,
    /// In an outline: each row's block, and where its words are.
    rows: Vec<RowSpan>,
    /// The body as it was before each change, newest last, with the
    /// selection there was: what Undo goes back to.
    undone: Vec<(Document, Range<usize>)>,
    redone: Vec<(Document, Range<usize>)>,
    /// Where the last typing left the caret: typing on from there is
    /// part of the same change.
    typing: Option<usize>,
    /// For a session focused on one row: the rest of the body, kept
    /// aside while `body` is only what is under that row.
    outer: Option<Outer>,
    /// A row just made a kind by what was typed at its start — `- `, `# `
    /// — with what was typed and the kind it was: Delete straight after
    /// gives the typed characters back, as Bike's does.
    typed_kind: Option<(Path, String, BlockKind)>,
    /// Styles put on — or off — with nothing chosen: what is typed next at
    /// that place takes them, as Bike's typing attributes.
    pending: Option<(usize, Vec<Mark>)>,
    /// Whether the note is shown as prose. Only what is written changes:
    /// a body row made, or put, at the top level is written as a
    /// paragraph rather than as `- ` — the same row either way.
    prose: bool,
}

/// What a focused session is not showing: the whole body — but for the
/// rows under the one focused on, which are the session's `body` while
/// it is — and where in it that row is.
#[derive(Debug, Clone)]
struct Outer {
    whole: Document,
    root: Path,
    /// Whether the row at `root` is shown too, with what is under it — a
    /// place in a note, as a card of what links to a page shows it — and
    /// not only what is under it.
    with_root: bool,
    /// The blank lines written before that row, kept here while it is
    /// shown first — where they would be a gap over nothing.
    root_gap: Vec<String>,
}

impl Session {
    /// Opens a note's file.
    pub fn new(source: &str) -> Session {
        let (frontmatter, rest) = Frontmatter::split(source);
        let heading_len = heading_len(rest);
        let mut session = Session {
            frontmatter,
            heading: rest[..heading_len].to_owned(),
            body: read_marks(Document::parse(&rest[heading_len..])),
            text: String::new(),
            rows: Vec::new(),
            undone: Vec::new(),
            redone: Vec::new(),
            typing: None,
            outer: None,
            typed_kind: None,
            pending: None,
            prose: false,
        };
        session.project();
        session
    }

    /// The note's file, as it now is. What was not edited is as it was read.
    pub fn markdown(&self) -> String {
        let front = self.frontmatter.as_ref().map(ToString::to_string).unwrap_or_default();
        format!("{front}{}{}", self.heading, written_marks(&self.whole()).to_markdown())
    }

    // --- Undoing ---------------------------------------------------------------

    /// Remembers the body as it is, before a change to it.
    fn remember(&mut self, selection: Range<usize>) {
        const KEPT: usize = 200;
        self.undone.push((self.body.clone(), selection));
        if self.undone.len() > KEPT {
            self.undone.remove(0);
        }
        self.redone.clear();
    }

    pub fn can_undo(&self) -> bool {
        !self.undone.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redone.is_empty()
    }

    /// Takes the last change back: the tree as it was, structure and all
    /// — an indent is undone though no word of the view moved. `None`
    /// when there is nothing to undo.
    pub fn undo(&mut self) -> Option<Change> {
        let (body, selection) = self.undone.pop()?;
        self.restore(body, selection, false)
    }

    /// Makes again a change that was undone.
    pub fn redo(&mut self) -> Option<Change> {
        let (body, selection) = self.redone.pop()?;
        self.restore(body, selection, true)
    }

    fn restore(&mut self, body: Document, selection: Range<usize>, redoing: bool) -> Option<Change> {
        let before = std::mem::take(&mut self.text);
        let now = (std::mem::replace(&mut self.body, body), selection.clone());
        if redoing { &mut self.undone } else { &mut self.redone }.push(now);
        self.typing = None;
        self.project();
        let (range, replacement) = difference(&before, &self.text);
        // Back where the change was made — or, made again, just after it.
        let selection = if redoing { range.start + replacement.len()..range.start + replacement.len() } else { clamp(&self.text, selection) };
        Some(Change { range, replacement, selection })
    }

    /// What the view shows.
    pub fn text(&self) -> &str {
        &self.text
    }

    /// The body, as a tree.
    pub fn body(&self) -> &Document {
        &self.body
    }

    pub fn frontmatter(&self) -> Option<&Frontmatter> {
        self.frontmatter.as_ref()
    }

    /// The frontmatter, made if the note had none.
    pub fn frontmatter_mut(&mut self) -> &mut Frontmatter {
        self.frontmatter.get_or_insert_with(Frontmatter::new)
    }

    /// Takes the frontmatter away, if nothing is left in it.
    pub fn drop_empty_frontmatter(&mut self) {
        if self.frontmatter.as_ref().is_some_and(Frontmatter::is_empty) {
            self.frontmatter = None;
        }
    }

    /// The title written in the note: its first heading's words, its markup taken out.
    pub fn heading(&self) -> Option<String> {
        let line = self.heading.lines().find(|line| !line.trim().is_empty())?;
        let words = line.strip_prefix("# ")?.trim();
        (!words.is_empty()).then(|| inline::plain_text(words.trim_end_matches('#')))
    }

    /// Whether the note, kept at `path`, was never given a title: see
    /// [`Note::is_untitled`](crate::Note::is_untitled).
    pub fn is_untitled(&self, path: &str) -> bool {
        self.heading().is_none() && crate::NoteKind::is_unnamed(path)
    }

    /// What the note, kept at `path`, is called. See [`title`](crate::note::title).
    pub fn title(&self, path: &str) -> String {
        crate::note::title(path, self.heading(), &self.body)
    }

    /// The words a note with no title could be titled by: its first
    /// line's, if that line is words — not code, not only a picture.
    pub fn first_line(&self) -> Option<String> {
        let block = self.body.blocks.first().filter(|block| block.kind != BlockKind::Code)?;
        let words = inline::plain_text(block.text.lines().next()?.trim().trim_end_matches('#').trim());
        (!words.is_empty()).then_some(words)
    }

    /// Takes the first line out of the body, and gives its words: the
    /// first step of making it the title, the second being to title the
    /// note by them. What that line held under it — an outline's rows —
    /// moves up into its place; what it went on to say on later lines
    /// stays, as the body's first words.
    pub fn take_first_line(&mut self) -> Option<String> {
        let words = self.first_line()?;
        self.remember(0..0);
        self.typing = None;
        let rest: Vec<&str> = self.body.blocks[0].text.lines().skip(1).collect();
        if rest.iter().any(|line| !line.trim().is_empty()) {
            self.body.blocks[0].text = rest.join("\n");
        } else {
            // Its rows, last first, each put after it at its own level: in their order.
            while self.body.blocks[0].children.last().is_some() {
                let last = self.body.blocks[0].children.len() - 1;
                if outline::outdent(&mut self.body, &[0, last]).is_none() {
                    break;
                }
            }
            if self.body.blocks[0].children.is_empty() {
                outline::remove(&mut self.body, &[0]);
            } else {
                self.body.blocks[0].text = String::new();
            }
        }
        self.project();
        Some(words)
    }

    /// Titles the note: its first heading, made if it had none.
    pub fn set_title(&mut self, title: &str) {
        let title = title.trim();
        if title.is_empty() {
            return;
        }
        // The blank lines a file has before its heading are kept.
        let blank = self.heading.len() - self.heading.trim_start_matches(['\n', '\r', ' ', '\t']).len();
        let (before, heading) = self.heading.split_at(blank);
        self.heading = match heading.split_once('\n') {
            Some((_, after)) => format!("{before}# {title}\n{after}"),
            None if heading.is_empty() => format!("{before}# {title}\n\n"),
            None => format!("{before}# {title}"),
        };
    }

    // --- Showing ---------------------------------------------------------------

    fn project(&mut self) {
        self.rows.clear();
        {
            {
                // A row with nothing left under it has nothing folded.
                fn tidy(blocks: &mut [Block]) {
                    for block in blocks {
                        block.folded &= !block.children.is_empty();
                        tidy(&mut block.children);
                    }
                }
                tidy(&mut self.body.blocks);
                let mut text = String::new();
                for (index, path) in visible(&self.body).into_iter().enumerate() {
                    let Some(block) = self.body.get(&path) else { continue };
                    if index > 0 {
                        text.push('\n');
                    }
                    let start = text.len();
                    // A row's words as they read: its Markdown never in the view.
                    let words = words_of(block).text;
                    text.extend(words.chars().map(|c| if c == '\n' { SOFT_BREAK } else { c }));
                    self.rows.push(RowSpan { path, range: start..text.len() });
                }
                self.text = text;
            }
        }
    }

    /// What the view shows, read for drawing: each line and what it is,
    /// each run and what it means. A line is a row, and its marker is
    /// not in the text: its kind says what to draw beside it.
    pub fn layout(&self) -> Layout {
        {
            {
                let mut layout = Layout { lines: Vec::with_capacity(self.rows.len()), runs: Vec::new() };
                for row in &self.rows {
                    let Some(block) = self.body.get(&row.path) else { continue };
                    let (kind, depth) = match &block.kind {
                        BlockKind::Item(item) => {
                            let (ordered, bullet) = match item.marker {
                                Marker::Bullet(bullet) => (None, bullet),
                                Marker::Ordered { number, delimiter } => (Some(number), delimiter),
                            };
                            (LineKind::Item { ordered, task: item.task.map(Task::is_done), bullet }, row.path.len())
                        }
                        // Every row a row, as Bike's: one under a row is a level deeper, whatever it is.
                        BlockKind::Paragraph | BlockKind::Raw => (LineKind::Paragraph, row.path.len()),
                        BlockKind::Heading(level) => (LineKind::Heading(*level), row.path.len()),
                        BlockKind::Quote => (LineKind::Quote, row.path.len()),
                        BlockKind::Code => (LineKind::Code, row.path.len()),
                        BlockKind::Table => (LineKind::Table, row.path.len()),
                        BlockKind::Rule => (LineKind::Rule, row.path.len()),
                    };
                    if is_rich(block) {
                        rich_runs(&Rich::parse(&block.text), row.range.start, &mut layout.runs);
                    } else if block.has_inline_content() {
                        editor::read_inline(&self.text, row.range.clone(), &mut layout.runs);
                    }
                    layout.lines.push(Line { range: row.range.clone(), kind, indent: 0, content: row.range.start, depth });
                }
                layout
            }
        }
    }

    // --- Writing ---------------------------------------------------------------

    /// What was typed, pasted or deleted in the view: a range of what it
    /// shows, replaced. The note is changed to match, and the answer is
    /// what the view should then do — which is not always what was typed:
    /// in an outline, `- ` typed at the start of a line makes it a bullet.
    pub fn replace(&mut self, range: Range<usize>, replacement: &str) -> Change {
        let range = clamp(&self.text, range);
        // `->` and `<-`, as they are typed, are the arrows they draw.
        let arrow = arrow(&self.text, &range, replacement);
        let (range, replacement) = arrow.map_or((range, replacement), |(range, arrow)| (range, arrow));
        // Typing on from where typing left off is one change to undo.
        let typing_on =
            range.is_empty() && self.typing == Some(range.start) && !replacement.contains('\n') && replacement != " " && replacement.chars().count() == 1;
        if !typing_on {
            self.remember(range.clone());
        }
        self.typed_kind = None;
        let change = self.replace_now(range, replacement);
        self.typing = (replacement.chars().count() == 1 && !replacement.contains('\n') && !replacement.contains(' ')).then_some(change.selection.end);
        change
    }

    /// What was pasted: text of several lines is read as the Markdown it
    /// may be. Its lists are lists, its headings headings, each of its
    /// other lines a row — and the blank lines between paragraphs are what
    /// sets them apart, never rows with nothing in them.
    ///
    /// In a note shown as prose, or one with nothing in it yet, paragraphs
    /// stay paragraphs; in an outline each is a row of it. One line, or
    /// anything pasted into code or a table, goes in as typed.
    pub fn paste(&mut self, range: Range<usize>, text: &str) -> Change {
        let range = clamp(&self.text, range);
        let text = text.replace("\r\n", "\n").replace(['\r', '\u{2029}', SOFT_BREAK], "\n");
        let trimmed = text.trim_matches('\n');
        let mut pasted = pasted_blocks(trimmed);
        let splits = self.rows.is_empty() || self.body.get(&self.rows[self.row_at(range.start)].path).is_some_and(Block::splits);
        // A row copied alone, put where there is nothing, is that row; among words, its words are as they were written.
        let one_row = !trimmed.contains('\n') && pasted.iter().any(|block| block.kind != BlockKind::Paragraph) && self.on_blank_row(&range);
        if !splits || pasted.is_empty() || !(trimmed.contains('\n') || one_row) {
            return self.replace(range, if splits { trimmed } else { &text });
        }
        self.remember(range.clone());
        self.typing = None;
        self.typed_kind = None;
        let before = self.text.clone();
        let nothing_yet = self.outer.is_none() && self.rows.len() <= 1 && (self.on_blank_row(&range) || (!range.is_empty() && range == (0..self.text.len())));
        // What was chosen goes first — which also makes the first row of a note with none.
        self.replace_rows(range.clone(), "");
        let row = self.rows[self.row_at(range.start)].clone();
        let Some(block) = self.body.get(&row.path).cloned() else { return self.replace_rows(range.start..range.start, trimmed) };
        let mut words = words_of(&block);
        let tail = words.split_off(rich_offset(&self.text[row.range.clone()], range.start - row.range.start));

        // Under a row whose rows are shown, what follows its words is the first of them.
        let nests = !block.children.is_empty() && block.is_item() && !block.folded;
        let blank = block.text.is_empty() && block.is_body_row() && block.children.is_empty();
        let prose = self.at_top(&row.path) && !nests && (self.prose || (nothing_yet && trimmed.contains("\n\n")));
        self.unname(&mut pasted);

        // Words at the paste's start go on from the row's; the rest are rows after it.
        let mut caret = None;
        let joins = !blank && pasted[0].kind == BlockKind::Paragraph;
        if joins {
            // The space it was copied with is kept between it and the words it goes on from.
            if trimmed.starts_with(' ') && !words.text.is_empty() {
                words.append(&Rich::plain(" "));
            }
            words.append(&Rich::parse(&pasted.remove(0).text));
            caret = Some((row.path.clone(), words.text.len()));
        }
        // Pasted before a row's words, as rows: before the row.
        let before_row = !joins && !blank && words.text.is_empty() && !tail.text.is_empty();
        let ends_in_words = pasted.last().is_some_and(|last| last.kind == BlockKind::Paragraph);
        if !prose {
            let mut after_item = true;
            for block in &mut pasted {
                if block.kind == BlockKind::Paragraph {
                    block.kind = BlockKind::Item(Item { marker: Marker::Bullet('-'), task: None });
                }
                if block.is_item() && after_item {
                    block.layout.gap.clear();
                }
                after_item = block.is_item();
            }
        }
        // What stood after the caret ends the last of them — or, after a list, is a row of its own.
        let count = pasted.len();
        let mut last_words = None;
        if !blank && !before_row && !tail.text.is_empty() {
            if let Some(last) = pasted.last_mut().filter(|_| ends_in_words) {
                let mut joined = words_of(last);
                if trimmed.ends_with(' ') {
                    joined.append(&Rich::plain(" "));
                }
                last_words = Some(joined.text.len());
                joined.append(&tail);
                set_words(last, &joined);
            } else if count == 0 {
                words.append(&tail);
            } else {
                let mut rest = Block::new(if prose { BlockKind::Paragraph } else { outline::next_kind(&block.kind) }, String::new());
                set_words(&mut rest, &tail);
                pasted.push(rest);
            }
        }
        let mut at = row.path.clone();
        if blank {
            let gone = outline::remove(&mut self.body, &at);
            if let (Some(first), Some(gone)) = (pasted.first_mut(), gone) {
                first.layout.gap = gone.layout.gap;
            }
        } else if !before_row {
            if let Some(block) = self.body.get_mut(&at) {
                set_words(block, &words);
            }
            if nests {
                at.push(0);
            } else if let Some(index) = at.last_mut() {
                *index += 1;
            }
        }
        for (index, block) in pasted.into_iter().enumerate() {
            if index + 1 == count {
                // The caret after the last of what was pasted, however deep that is.
                let (mut path, mut last) = (at.clone(), &block);
                while let Some(under) = last.children.last().filter(|_| !last.folded) {
                    path.push(last.children.len() - 1);
                    last = under;
                }
                caret = Some((path, last_words.unwrap_or_else(|| words_of(last).text.len())));
            }
            outline::insert(&mut self.body, &at, block);
            if let Some(index) = at.last_mut() {
                *index += 1;
            }
        }
        let (path, end) = caret.unwrap_or((row.path, 0));
        let offset = self.body.get(&path).map_or(0, |block| view_offset(&words_of(block).text, end));
        self.changed(before, (path, offset), None)
    }

    /// Whether a place is in a row with nothing in it, or a note with no rows.
    fn on_blank_row(&self, range: &Range<usize>) -> bool {
        range.is_empty()
            && (self.rows.is_empty()
                || self.body.get(&self.rows[self.row_at(range.start)].path).is_some_and(|block| block.text.is_empty() && block.is_body_row() && block.children.is_empty()))
    }

    /// Rows brought into the note: one with a name a row here already has comes without it.
    fn unname(&self, brought: &mut [Block]) {
        fn unname(block: &mut Block, taken: &[String]) {
            if block.anchor.as_ref().is_some_and(|name| taken.contains(name)) {
                block.anchor = None;
            }
            block.children.iter_mut().for_each(|under| unname(under, taken));
        }
        let taken: Vec<String> = self.whole().walk().filter_map(|block| block.anchor.clone()).collect();
        brought.iter_mut().for_each(|block| unname(block, &taken));
    }

    fn replace_now(&mut self, range: Range<usize>, replacement: &str) -> Change {
        self.replace_rows(range, replacement)
    }

    /// Carries out a command. `None` when it has nothing to do there, and
    /// the view should do what it would have done.
    pub fn perform(&mut self, selection: Range<usize>, command: Command) -> Option<Change> {
        self.undoably(selection, |session, selection| session.perform_now(selection, None, command))
    }

    /// Carries out a command on some rows of an outline, wherever the
    /// caret is: the rows a finger is on, or those chosen together. `rows`
    /// counts the rows shown, from the first; each takes what is under it
    /// along. `selection` is the view's own, and the answer says where it
    /// then is — with the words it was among, if they are still shown.
    ///
    /// For the commands that are done to rows: moving, deleting, folding,
    /// turning into another kind. `None` for one that is done at the caret
    /// (Return, emphasis), and as text.
    pub fn perform_on(&mut self, rows: &[usize], selection: Range<usize>, command: Command) -> Option<Change> {
        self.undoably(selection, |session, selection| session.perform_now(selection, Some(rows), command))
    }

    /// Makes a change that Undo takes back — if it is one: a change that
    /// answers `None`, or leaves the body as it was, is none.
    fn undoably(&mut self, selection: Range<usize>, change: impl FnOnce(&mut Session, Range<usize>) -> Option<Change>) -> Option<Change> {
        let selection = clamp(&self.text, selection);
        self.remember(selection.clone());
        self.typing = None;
        let change = change(self, selection);
        // Any command done is something other than Delete straight after a typed kind.
        if change.is_some() {
            self.typed_kind = None;
        }
        if change.is_none() {
            self.undone.pop();
        }
        change
    }

    fn perform_now(&mut self, selection: Range<usize>, rows: Option<&[usize]>, command: Command) -> Option<Change> {
        // A paragraph put under another row is written as one of a list, `- `; shown
        // as prose, a body row a command makes or puts at the top level is a paragraph.
        let nests = matches!(command, Command::Indent | Command::IndentRowOnly | Command::Group);
        let places = matches!(
            command,
            Command::Newline
                | Command::DeleteBackward
                | Command::Outdent
                | Command::OutdentRowOnly
                | Command::PromoteChildren
                | Command::InsertBelow
                | Command::InsertAbove
                | Command::Turn(_)
                | Command::Bullet
                | Command::Numbered
                | Command::CycleChecklist
                | Command::ToggleTask
                | Command::ToggleCheckbox
                | Command::Heading(_)
        );
        let change = self.perform_rows(selection, rows, command)?;
        if nests || (self.prose && places) {
            let (first, last) = (self.row_at(change.selection.start), self.row_at(change.selection.end));
            let paths: Vec<Path> = self.rows.get(first..=last).unwrap_or_default().iter().map(|row| row.path.clone()).collect();
            for path in paths {
                if nests {
                    self.as_item(&path);
                } else {
                    self.as_paragraph(&path);
                }
            }
        }
        Some(change)
    }

    /// Shows the note as prose, or not. The note is not changed; what is
    /// made from now on at the top level is written as paragraphs.
    pub fn set_prose(&mut self, prose: bool) {
        self.prose = prose;
    }

    /// Whether the note is written as prose: its top level more paragraphs
    /// than list items. How a note is first shown, when no one has said.
    pub fn reads_as_prose(&self) -> bool {
        let top = &self.whole().blocks;
        let paragraphs = top.iter().filter(|block| block.kind == BlockKind::Paragraph).count();
        let items = top.iter().filter(|block| block.is_item()).count();
        paragraphs > 0 && paragraphs >= items
    }

    /// A paragraph under another row made a `- ` row — the same row,
    /// written as a list's.
    fn as_item(&mut self, path: &[usize]) {
        let under = path.len() > 1 || self.outer.as_ref().is_some_and(|outer| !outer.with_root || outer.root.len() > 1);
        if let Some(block) = self.body.get_mut(path).filter(|block| under && block.kind == BlockKind::Paragraph) {
            block.kind = BlockKind::Item(Item { marker: Marker::Bullet('-'), task: None });
            block.layout.spacing = 1;
            // A list's rows follow one another: the blank line a paragraph had before it goes.
            block.layout.gap.clear();
        }
    }

    /// Whether a row is at the note's top level — where a paragraph is
    /// prose — and not under a row, nor in a card that shows only one.
    fn at_top(&self, path: &[usize]) -> bool {
        path.len() == 1 && self.outer.as_ref().is_none_or(|outer| outer.with_root && outer.root.len() == 1)
    }

    /// A body row at the top level, written `- `, made a paragraph — the
    /// same row, written the other way. Nothing else is changed.
    fn as_paragraph(&mut self, path: &[usize]) {
        let top = self.at_top(path);
        if let Some(block) = self.body.get_mut(path).filter(|block| top && block.is_body_row() && block.is_item()) {
            block.kind = BlockKind::Paragraph;
        }
    }

    /// Links the words selected to an address — `[words](address)` — or,
    /// when they are a link's words already, points that link there: what
    /// pasting an address onto words does. `None` when nothing is
    /// selected, when the selection spans rows or lines, or when the
    /// address is none ([`inline::address`]).
    pub fn link(&mut self, selection: Range<usize>, address: &str) -> Option<Change> {
        let address = inline::address(address)?.to_owned();
        self.undoably(selection, |session, selection| {
            {
                // The words chosen in a row, linked: a link mark on them.
                let index = session.row_at(selection.start);
                let row = session.rows.get(index)?.clone();
                if selection.is_empty() || selection.end > row.range.end || !session.body.get(&row.path).is_some_and(is_rich) {
                    return None;
                }
                let before = session.text.clone();
                let view = &session.text[row.range.clone()];
                let (a, b) = (rich_offset(view, selection.start - row.range.start), rich_offset(view, selection.end - row.range.start));
                let block = session.body.get_mut(&row.path)?;
                let mut words = words_of(block);
                if inline::address(&words.text[a..b]).is_some() {
                    return None;
                }
                // Brackets and spaces in an address would end its Markdown early.
                let target = address.trim().replace(' ', "%20").replace('(', "%28").replace(')', "%29");
                words.link(a..b, &target);
                set_words(block, &words);
                let caret = view_offset(&words.text, b);
                Some(session.changed(before, (row.path, caret), None))
            }
        })
    }

    // --- An outline's rows -------------------------------------------------------

    /// The row an offset is in.
    fn row_at(&self, offset: usize) -> usize {
        self.rows.partition_point(|row| row.range.end < offset).min(self.rows.len().saturating_sub(1))
    }

    fn row_of(&self, path: &[usize]) -> Option<&RowSpan> {
        self.rows.iter().find(|row| row.path == path)
    }

    /// Where a place in a block's words is in the view.
    fn place(&self, path: &[usize], offset: usize) -> usize {
        self.row_of(path).map_or(self.text.len(), |row| (row.range.start + offset).min(row.range.end))
    }

    /// Unfolds whatever a block is folded away under: it is shown.
    fn reveal(&mut self, path: &[usize]) {
        for depth in 1..path.len() {
            if let Some(over) = self.body.get_mut(&path[..depth]) {
                over.folded = false;
            }
        }
    }

    /// After a change to the tree: shows it again, and says how the view
    /// gets from what it showed to what it should. The caret is never
    /// left out of sight: what it is folded away under is unfolded.
    fn changed(&mut self, before: String, caret: (Path, usize), anchor: Option<(Path, usize)>) -> Change {
        self.reveal(&caret.0);
        if let Some((path, _)) = &anchor {
            self.reveal(path);
        }
        self.project();
        let (range, replacement) = difference(&before, &self.text);
        let end = self.place(&caret.0, caret.1);
        let start = anchor.map_or(end, |(path, offset)| self.place(&path, offset));
        Change { range, replacement, selection: start.min(end)..start.max(end) }
    }

    fn replace_rows(&mut self, range: Range<usize>, replacement: &str) -> Change {
        let before = self.text.clone();
        if self.rows.is_empty() {
            // Nothing written yet: the first words make the first row.
            self.body.blocks.push(if self.prose { Block::new(BlockKind::Paragraph, String::new()) } else { Block::bullet("") });
            self.project();
        }
        let (first, last) = (self.row_at(range.start), self.row_at(range.end));
        let mut path = self.rows[first].path.clone();
        // The range as places in the first and last rows' words.
        let start = rich_offset(&self.text[self.rows[first].range.clone()], range.start - self.rows[first].range.start);
        let end = rich_offset(&self.text[self.rows[last].range.clone()], range.end - self.rows[last].range.start);
        let first_words = self.body.get(&path).map(words_of).unwrap_or_default();
        let mut tail = self.body.get(&self.rows[last].path).map(words_of).unwrap_or_default();
        let tail = tail.split_off(end);
        // What is typed takes the marks of the words it joins — or those just put on there.
        let pending = self.pending.take().filter(|(at, _)| *at == range.start && range.is_empty()).map(|(_, marks)| marks);
        let within = first == last && start < end;
        let marks = pending.unwrap_or_else(|| if within { first_words.marks_over(start..end) } else { first_words.marks_at(start) });
        let mut words = first_words;
        words.split_off(start);
        let prefix = words.text.clone();

        // The rows after the first that the range reaches into are joined onto it.
        for row in first + 1..=last {
            let shown = visible(&self.body);
            let Some(position) = shown.iter().position(|shown| *shown == path) else { break };
            let Some(next) = shown.get(position + 1).cloned() else { break };
            // A folded row taken whole takes with it what it hid.
            if row < last {
                if let Some(block) = self.body.get_mut(&next).filter(|block| block.folded) {
                    block.children.clear();
                }
            }
            if outline::join_onto(&mut self.body, &next, &path).is_none() {
                // A block that does not join — code, a table — is taken out whole.
                outline::remove(&mut self.body, &next);
            }
        }

        let splits = self.body.get(&path).is_some_and(Block::splits);
        // Inside a block that is one piece, a line break stays inside it.
        let own = |piece: &str| piece.replace(SOFT_BREAK, "\n");
        let pieces: Vec<String> = if splits { replacement.split('\n').map(own).collect() } else { vec![own(replacement).replace('\r', "")] };
        let rich = self.body.get(&path).is_some_and(is_rich);
        let piece_words = |piece: &str| if rich { inserted(piece) } else { Rich::plain(piece) };
        let at = words.text.len();
        words.replace(at..at, &piece_words(&pieces[0]), Some(marks));
        let mut caret_words = words.text.len();
        if pieces.len() == 1 {
            words.append(&tail);
        }
        if let Some(block) = self.body.get_mut(&path) {
            set_words(block, &words);
        }
        for (index, piece) in pieces.iter().enumerate().skip(1) {
            let end = self.body.get(&path).map_or(0, |block| block.text.len());
            let Some(next) = outline::split(&mut self.body, &path, end) else { break };
            let mut next_words = piece_words(piece);
            caret_words = next_words.text.len();
            if index == pieces.len() - 1 {
                next_words.append(&tail);
            }
            if let Some(block) = self.body.get_mut(&next) {
                set_words(block, &next_words);
            }
            path = next;
            words = next_words;
        }
        let mut caret = (path.clone(), view_offset(&words.text, caret_words));

        // A marker typed at a row's start makes the row that kind. What was
        // typed is a step of its own to undo, as is Delete straight after it.
        if replacement == " " && pieces.len() == 1 && first == last {
            if let Some(kind) = self.typed_marker(&path, &prefix) {
                let literal = (self.body.clone(), self.rows[first].range.start + prefix.len() + 1..self.rows[first].range.start + prefix.len() + 1);
                let was = self.body.get(&path).map(|block| block.kind.clone());
                if let Some(block) = self.body.get_mut(&path) {
                    set_words(block, &tail);
                }
                outline::set_kind(&mut self.body, &path, kind);
                self.undone.push(literal);
                self.typed_kind = was.map(|was| (path.clone(), format!("{prefix} "), was));
                caret = (path, 0);
            }
        }
        self.changed(before, caret, None)
    }

    /// The kind a row becomes when this was typed at its start, then a space.
    fn typed_marker(&self, path: &[usize], typed: &str) -> Option<BlockKind> {
        let block = self.body.get(path)?;
        let plain_item = matches!(&block.kind, BlockKind::Item(Item { task: None, marker: Marker::Bullet(_) }));
        if !(block.kind == BlockKind::Paragraph || plain_item) {
            return None;
        }
        let item = |marker: Marker, task: Option<Task>| Some(BlockKind::Item(Item { marker, task }));
        let bullet = match &block.kind {
            BlockKind::Item(Item { marker: Marker::Bullet(bullet), .. }) => *bullet,
            _ => '-',
        };
        // Bike's bulleted row is a `*` item; a `-` item is a body row, drawn with no bullet.
        let body_row = plain_item && bullet == '-';
        match typed {
            "-" | "*" if !plain_item || body_row => item(Marker::Bullet('*'), None),
            // One kind of to-do: `+`, as Reflect wrote them, makes the same box as `[ ]`.
            "+" => item(Marker::Bullet(if bullet == '+' { '-' } else { bullet }), Some(Task::Open)),
            "[]" | "[ ]" | "-[]" => item(Marker::Bullet(bullet), Some(Task::Open)),
            "[x]" | "[X]" => item(Marker::Bullet(bullet), Some(Task::Done('x'))),
            ">" => Some(BlockKind::Quote),
            hashes if !hashes.is_empty() && hashes.len() <= 6 && hashes.bytes().all(|b| b == b'#') => Some(BlockKind::Heading(hashes.len() as u8)),
            numbered => {
                // By characters: what was typed may end in any letter.
                let delimiter = numbered.chars().last().filter(|c| *c == '.' || *c == ')')?;
                let digits = &numbered[..numbered.len() - 1];
                let number = digits.parse().ok().filter(|_| digits.len() <= 9)?;
                item(Marker::Ordered { number, delimiter }, None)
            }
        }
    }

    fn perform_rows(&mut self, selection: Range<usize>, rows: Option<&[usize]>, command: Command) -> Option<Change> {
        let at_caret = matches!(command, Command::Newline | Command::DeleteBackward | Command::Toggle(_));
        if at_caret && rows.is_some() {
            return None;
        }
        let before = self.text.clone();
        if self.rows.is_empty() {
            return None;
        }
        if at_caret {
            return self.perform_at_caret(before, selection, command);
        }
        if let Some(change) = self.perform_beside(&before, &selection, rows, &command) {
            return change;
        }
        let chosen = self.chosen(&selection, rows);
        let position = self.rows.iter().position(|row| Some(&row.path) == chosen.first())?;
        self.mark(&selection, &chosen);
        let done = self.rearrange(&command);
        self.rearranged(
            before,
            done,
            position,
            matches!(
                command,
                Command::Fold | Command::ToggleFold | Command::FoldCompletely | Command::FoldAll | Command::FoldByLevel | Command::FoldAllByLevel
            ),
        )
    }

    /// The commands that put a row beside the rows, join, or group them:
    /// the caret goes to where the writing goes on. `None` for any other
    /// command; `Some(None)` when it had nothing to do.
    fn perform_beside(&mut self, before: &str, selection: &Range<usize>, rows: Option<&[usize]>, command: &Command) -> Option<Option<Change>> {
        let beside = match command {
            Command::InsertBelow => Some(outline::Beside::Below),
            Command::InsertAbove => Some(outline::Beside::Above),
            Command::InsertChild => Some(outline::Beside::Child),
            Command::JoinRows | Command::Group => None,
            _ => return None,
        };
        let chosen = self.chosen(selection, rows);
        let done = (|| {
            if let Some(beside) = beside {
                // Above the first of them; below, or under, the last.
                let path = if beside == outline::Beside::Above { chosen.first()? } else { chosen.last()? }.clone();
                let new = outline::insert_row(&mut self.body, &path, beside)?;
                return Some(self.changed(before.to_owned(), (new, 0), None));
            }
            if *command == Command::Group {
                let new = outline::group(&mut self.body, &chosen)?;
                return Some(self.changed(before.to_owned(), (new, 0), None));
            }
            // Joined: the row the caret is in, and the row shown after it. The caret stays.
            let at = self.row_at(selection.start);
            let path = self.rows[at].path.clone();
            let next = self.rows.get(at + 1)?.path.clone();
            let caret = selection.start - self.rows[at].range.start;
            let (mut words, next_words) = (words_of(self.body.get(&path)?), words_of(self.body.get(&next)?));
            let (onto, _) = outline::join_next(&mut self.body, &path, &next)?;
            // The words joined as words: a space between, unless either has none to need.
            if !words.text.is_empty()
                && !next_words.text.is_empty()
                && !words.text.ends_with(char::is_whitespace)
                && !next_words.text.starts_with(char::is_whitespace)
            {
                let at = words.text.len();
                words.replace(at..at, &Rich::plain(" "), Some(Vec::new()));
            }
            words.append(&next_words);
            set_words(self.body.get_mut(&onto)?, &words);
            Some(self.changed(before.to_owned(), (onto, caret), None))
        })();
        Some(done)
    }

    /// The commands given where the caret is.
    fn perform_at_caret(&mut self, before: String, selection: Range<usize>, command: Command) -> Option<Change> {
        let collapsed = selection.start == selection.end;
        let first = self.row_at(selection.start);
        let start = (self.rows[first].path.clone(), selection.start - self.rows[first].range.start);
        let end_row = self.row_at(selection.end);
        let end = (self.rows[end_row].path.clone(), selection.end - self.rows[end_row].range.start);
        let path = start.0.clone();
        let kind = self.body.get(&path)?.kind.clone();
        match command {
            Command::Newline => {
                if !collapsed {
                    return Some(self.replace_rows(selection, "\n"));
                }
                let block = self.body.get(&path)?;
                if !block.splits() {
                    // Return on a block of code's empty last line: out of the block, into a
                    // row after it — the empty line gone, as Bike's code rows are left.
                    let offset = rich_offset(&self.text[self.rows[first].range.clone()], start.1);
                    let mut code = words_of(block);
                    if kind == BlockKind::Code && offset == code.text.len() && code.text.ends_with('\n') {
                        let end = code.text.len();
                        code.replace(end - 1..end, &Rich::plain(""), None);
                        set_words(self.body.get_mut(&path)?, &code);
                        let (&index, parent) = path.split_last()?;
                        let next = [parent, &[index + 1]].concat();
                        outline::insert(&mut self.body, &next, Block::new(BlockKind::Item(Item { marker: Marker::Bullet('-'), task: None }), ""))?;
                        return Some(self.changed(before, (next, 0), None));
                    }
                    // In code, a line of the same block.
                    return Some(self.replace_rows(selection, &SOFT_BREAK.to_string()));
                }
                // Return on a typed row with nothing in it — a task, a number, a
                // quote, a heading — makes it a plain row, where it is. On a plain
                // one it is a new row, as anywhere: never out a level.
                let typed = match &kind {
                    BlockKind::Item(Item { task, marker }) => task.is_some() || !matches!(marker, Marker::Bullet('-')),
                    BlockKind::Quote | BlockKind::Heading(_) => true,
                    _ => false,
                };
                // Return on an empty plain row at the note's top level: out of the
                // list, into prose — the row a paragraph, where it is.
                if block.text.is_empty() && !typed && block.children.is_empty() && kind != BlockKind::Paragraph && self.at_top(&path) {
                    outline::set_kind(&mut self.body, &path, BlockKind::Paragraph);
                    return Some(self.changed(before, (path, 0), None));
                }
                if block.text.is_empty() && typed {
                    let plain = if matches!(kind, BlockKind::Item(_)) || path.len() > 1 {
                        BlockKind::Item(Item { marker: Marker::Bullet('-'), task: None })
                    } else {
                        BlockKind::Paragraph
                    };
                    outline::set_kind(&mut self.body, &path, plain);
                    if let Some(siblings) = self.body.siblings_mut(&path) {
                        outline::renumber(siblings);
                    }
                    return Some(self.changed(before, (path, 0), None));
                }
                let words = words_of(block);
                let offset = rich_offset(&self.text[self.rows[first].range.clone()], start.1);
                let at_end = offset == words.text.len();
                // Return after a fence — ``` or ```rust — and nothing else: the row
                // is a code block, and the caret is on the line between its fences.
                let fenced = at_end
                    && block.children.is_empty()
                    && matches!(kind, BlockKind::Paragraph | BlockKind::Item(_))
                    && words.text.strip_prefix("```").is_some_and(|info| !info.contains(['`', '\n']));
                if fenced {
                    let fence = words.text.clone();
                    let close = "`".repeat(fence.len() - fence.trim_start_matches('`').len());
                    outline::set_kind(&mut self.body, &path, BlockKind::Code);
                    self.body.get_mut(&path)?.text = format!("{fence}\n{close}");
                    return Some(self.changed(before, (path, 0), None));
                }
                if offset == 0 && !at_end {
                    // At a row's start: an empty row above it, and the caret stays with the words.
                    let below = outline::open_above(&mut self.body, &path)?;
                    return Some(self.changed(before, (below, 0), None));
                }
                // The words split as words: the first half stays, the second goes to the new row.
                // (What a folded row hides stays under it: the new row comes after them.)
                let mut head = words;
                let tail = head.split_off(offset);
                set_words(self.body.get_mut(&path)?, &head);
                let end = self.body.get(&path)?.text.len();
                let next = outline::split(&mut self.body, &path, end)?;
                set_words(self.body.get_mut(&next)?, &tail);
                Some(self.changed(before, (next, 0), None))
            }
            Command::DeleteBackward => {
                if !collapsed {
                    return None;
                }
                if start.1 != 0 {
                    // Inside a row, the view's own: a picture is one character, and goes whole.
                    return None;
                }
                // Straight after a kind was made by typing: what was typed, back as words.
                if let Some((typed_path, typed, was)) = self.typed_kind.take().filter(|(typed_path, _, _)| *typed_path == path) {
                    outline::set_kind(&mut self.body, &typed_path, was);
                    let block = self.body.get_mut(&typed_path)?;
                    let mut words = words_of(block);
                    words.replace(0..0, &Rich::plain(&typed), Some(Vec::new()));
                    set_words(block, &words);
                    return Some(self.changed(before, (typed_path, typed.len()), None));
                }
                match kind {
                    // A plain row at the note's top level, nothing under it: its mark
                    // taken off — a paragraph, the same row. Delete again joins it to
                    // the row before. (A row with rows under it is written `- ` anyway.)
                    BlockKind::Item(Item { task: None, marker: Marker::Bullet('-') })
                        if self.at_top(&path) && self.body.get(&path).is_some_and(|block| block.children.is_empty()) =>
                    {
                        outline::set_kind(&mut self.body, &path, BlockKind::Paragraph);
                    }
                    // A bulleted row: a body row again.
                    BlockKind::Item(Item { task: None, marker: Marker::Bullet(bullet) }) if bullet != '-' => {
                        outline::set_kind(&mut self.body, &path, BlockKind::Item(Item { marker: Marker::Bullet('-'), task: None }));
                        return Some(self.changed(before, (path, 0), None));
                    }
                    // A code block with nothing in it, back to the fence it was typed as.
                    BlockKind::Code => {
                        let block = self.body.get_mut(&path)?;
                        let lines: Vec<&str> = block.text.lines().collect();
                        let empty = lines.len() >= 2 && is_fence(lines[lines.len() - 1]) && lines[1..lines.len() - 1].iter().all(|line| line.trim().is_empty());
                        if !empty || !is_fence(lines[0]) {
                            return None;
                        }
                        let fence = lines[0].trim().to_string();
                        let length = fence.len();
                        block.text = fence;
                        outline::set_kind(&mut self.body, &path, BlockKind::Item(Item { marker: Marker::Bullet('-'), task: None }));
                        return Some(self.changed(before, (path, length), None));
                    }
                    // First its checkbox — a body row then, as Bike's — then what makes it more than a line…
                    BlockKind::Item(Item { task: Some(_), marker }) => {
                        let marker = if matches!(marker, Marker::Ordered { .. }) { marker } else { Marker::Bullet('-') };
                        outline::set_kind(&mut self.body, &path, BlockKind::Item(Item { marker, task: None }));
                    }
                    BlockKind::Heading(_) | BlockKind::Quote | BlockKind::Item(Item { marker: Marker::Ordered { .. }, .. }) => {
                        outline::set_kind(&mut self.body, &path, BlockKind::Paragraph);
                    }
                    // …then it joins the row shown before it. Onto a block of code, its
                    // words go on the code's last line, inside the fence.
                    _ => {
                        let onto = self.rows.get(first.checked_sub(1)?)?.path.clone();
                        let (onto_words, row_words) = (self.body.get(&onto).map(words_of).unwrap_or_default(), words_of(self.body.get(&path)?));
                        if self.body.get(&onto).is_some_and(|block| block.kind == BlockKind::Code) {
                            let row = self.body.get(&path)?;
                            if !row.children.is_empty() {
                                return None;
                            }
                            let words = words_of(row);
                            let mut code = onto_words;
                            let offset = view_offset(&code.text, code.text.len());
                            code.append(&words);
                            outline::remove(&mut self.body, &path)?;
                            set_words(self.body.get_mut(&onto)?, &code);
                            return Some(self.changed(before, (onto, offset), None));
                        }
                        let (onto, _) = outline::join_onto(&mut self.body, &path, &onto)?;
                        // The words joined as words, the caret where they meet.
                        let mut joined = onto_words;
                        let offset = view_offset(&joined.text, joined.text.len());
                        joined.append(&row_words);
                        set_words(self.body.get_mut(&onto)?, &joined);
                        return Some(self.changed(before, (onto, offset), None));
                    }
                }
                Some(self.changed(before, (path, 0), None))
            }
            Command::Toggle(style) => {
                if first != end_row || !self.body.get(&path).is_some_and(is_rich) {
                    return None;
                }
                let view = &self.text[self.rows[first].range.clone()];
                let (a, b) = (rich_offset(view, start.1), rich_offset(view, end.1));
                let mark = match style {
                    inline::Style::Strong => Mark::Strong,
                    inline::Style::Emphasis => Mark::Emphasis('*'),
                    inline::Style::Strikethrough => Mark::Strikethrough,
                    inline::Style::Highlight => Mark::Highlight,
                    inline::Style::Code => Mark::Code(1),
                };
                let mut words = words_of(self.body.get(&path)?);
                if a == b {
                    // Nothing chosen: what is typed next here takes the style on, or off.
                    let mut marks = self.pending.take().filter(|(at, _)| *at == selection.start).map_or_else(|| words.marks_at(a), |(_, marks)| marks);
                    match marks.iter().position(|had| std::mem::discriminant(had) == std::mem::discriminant(&mark)) {
                        Some(at) => {
                            marks.remove(at);
                        }
                        None => marks.push(mark),
                    }
                    self.pending = Some((selection.start, marks));
                    return Some(Change { range: selection.start..selection.start, replacement: String::new(), selection: selection.clone() });
                }
                words.toggle(a..b, mark);
                set_words(self.body.get_mut(&path)?, &words);
                Some(self.changed(before, (path.clone(), view_offset(&words.text, b)), Some((path, view_offset(&words.text, a)))))
            }
            _ => None,
        }
    }

    // --- Rows rearranged ---------------------------------------------------------
    //
    // A command done to rows moves blocks about the tree, and every move
    // changes the paths of others. So nothing is followed by its path:
    // the rows chosen, and the places of the selection's ends, are marked
    // in the blocks' own words — with characters no text has — and found
    // again by those marks when the tree has settled. A mark goes
    // wherever its block goes.

    /// The rows a command is for — those given, or those the selection
    /// touches — without any that is under another of them.
    fn chosen(&self, selection: &Range<usize>, rows: Option<&[usize]>) -> Vec<Path> {
        let indexes: Vec<usize> = match rows {
            Some(rows) => {
                let mut rows: Vec<usize> = rows.iter().copied().filter(|row| *row < self.rows.len()).collect();
                rows.sort_unstable();
                rows.dedup();
                rows
            }
            None => {
                let (first, mut last) = (self.row_at(selection.start), self.row_at(selection.end));
                // A selection ending at a row's very start does not take that row.
                if last > first && self.rows[last].range.start == selection.end {
                    last -= 1;
                }
                (first..=last).collect()
            }
        };
        let mut chosen: Vec<Path> = Vec::new();
        for index in indexes {
            let path = &self.rows[index].path;
            if !chosen.iter().any(|top| path.starts_with(top)) {
                chosen.push(path.clone());
            }
        }
        chosen
    }

    /// Marks the selection's ends, and the rows chosen.
    fn mark(&mut self, selection: &Range<usize>, chosen: &[Path]) {
        // The end first: a mark put in before it would move it.
        for (offset, mark) in [(selection.end, CARET), (selection.start, ANCHOR)] {
            let Some(row) = self.rows.get(self.row_at(offset)) else { continue };
            let view = self.text[row.range.clone()].to_owned();
            if let Some(block) = self.body.get_mut(&row.path.clone()) {
                // Into the Markdown where the place is, so a row only moved is written as it was.
                let at = markdown_at(block, rich_offset(&view, offset - row.range.start));
                block.text.insert(at.min(block.text.len()), mark);
            }
        }
        for path in chosen {
            if let Some(block) = self.body.get_mut(path) {
                block.text.insert(0, CHOSEN);
            }
        }
    }

    /// The first of the rows chosen that is still to be dealt with — or
    /// the last — its mark taken off.
    fn next_chosen(&mut self, last: bool) -> Option<Path> {
        let path = marked(&self.body, CHOSEN, last)?;
        unmark(&mut self.body, &path, CHOSEN);
        Some(path)
    }

    /// Where a mark is, taken out: its block, and the place in its words.
    fn take_mark(&mut self, mark: char) -> Option<(Path, usize)> {
        let path = marked(&self.body, mark, false)?;
        let at = unmark(&mut self.body, &path, mark)?;
        Some((path, at))
    }

    /// Does to each chosen row what a command says. `None` when there was
    /// nothing to do.
    fn rearrange(&mut self, command: &Command) -> Option<()> {
        let mut any = false;
        match command {
            Command::Indent
            | Command::Outdent
            | Command::MoveUp
            | Command::MoveDown
            | Command::MoveUpKeepingLevel
            | Command::MoveDownKeepingLevel
            | Command::IndentRowOnly
            | Command::OutdentRowOnly
            | Command::PromoteChildren
            | Command::DemoteSiblings
            | Command::MoveUpRowOnly
            | Command::MoveDownRowOnly => {
                // Moved down, the last goes first, so each has room.
                // Outdented, too: each goes just after the parent, so the last goes first to keep their order.
                let down = matches!(command, Command::MoveDown | Command::MoveDownKeepingLevel | Command::MoveDownRowOnly | Command::Outdent);
                while let Some(at) = self.next_chosen(down) {
                    let moved = match command {
                        Command::Indent => {
                            let to = outline::indent(&mut self.body, &at);
                            // Under a folded row it would go out of sight: that row is unfolded.
                            if let Some(over) = to.as_ref().and_then(|to| self.body.get_mut(&to[..to.len() - 1])) {
                                over.folded = false;
                            }
                            to
                        }
                        Command::Outdent => outline::outdent(&mut self.body, &at),
                        Command::OutdentRowOnly => {
                            // What followed it comes under it — and is not to go out of sight there.
                            let followed = self.body.get(&at[..at.len() - 1]).is_some_and(|over| at[at.len() - 1] + 1 < over.children.len());
                            let to = outline::outdent_taking_followers(&mut self.body, &at);
                            if let Some(block) = to.as_ref().and_then(|to| self.body.get_mut(to)).filter(|block| followed && block.can_have_children()) {
                                block.folded = false;
                            }
                            to
                        }
                        Command::IndentRowOnly => {
                            // Under the row before, and its own children left at the level they were.
                            let to = outline::indent(&mut self.body, &at);
                            if let Some(to) = &to {
                                if let Some(over) = self.body.get_mut(&to[..to.len() - 1]) {
                                    over.folded = false;
                                }
                                outline::promote_children(&mut self.body, to);
                            }
                            to
                        }
                        Command::MoveUp => {
                            let shown = visible(&self.body);
                            outline::move_up_shown(&mut self.body, &at, &shown)
                        }
                        Command::MoveDown => {
                            let shown = visible(&self.body);
                            outline::move_down_shown(&mut self.body, &at, &shown)
                        }
                        Command::MoveUpKeepingLevel => outline::move_up(&mut self.body, &at),
                        Command::MoveDownKeepingLevel => {
                            let shown = visible(&self.body);
                            outline::move_down_keeping_level(&mut self.body, &at, &shown)
                        }
                        Command::PromoteChildren => outline::promote_children(&mut self.body, &at),
                        Command::MoveUpRowOnly => outline::move_row_alone(&mut self.body, &at, true),
                        Command::MoveDownRowOnly => outline::move_row_alone(&mut self.body, &at, false),
                        Command::DemoteSiblings => outline::demote_siblings(&mut self.body, &at),
                        _ => outline::move_down(&mut self.body, &at),
                    };
                    match moved {
                        Some(_) => any = true,
                        // The first could not go: none of them does.
                        None if !any => return None,
                        None => break,
                    }
                }
            }
            Command::MoveToTop | Command::MoveToBottom => {
                // To the top, the last goes first: the others come to stand above it, in their order.
                let up = *command == Command::MoveToTop;
                while let Some(mut at) = self.next_chosen(up) {
                    while let Some(to) = if up { outline::move_up(&mut self.body, &at) } else { outline::move_down(&mut self.body, &at) } {
                        at = to;
                        any = true;
                    }
                }
            }
            Command::DeleteRows => {
                while let Some(at) = self.next_chosen(true) {
                    any |= outline::remove(&mut self.body, &at).is_some();
                }
            }
            Command::DeleteRowOnly => {
                while let Some(at) = self.next_chosen(true) {
                    any |= outline::remove_row_only(&mut self.body, &at).is_some();
                }
            }
            Command::DuplicateRows => {
                while let Some(at) = self.next_chosen(true) {
                    any |= outline::duplicate(&mut self.body, &at).is_some();
                    // The selection goes with the copy.
                    if let Some(original) = self.body.get_mut(&at) {
                        unmark_all(std::slice::from_mut(original), &[ANCHOR, CARET]);
                    }
                }
            }
            Command::CycleChecklist
            | Command::ToggleTask
            | Command::ToggleCheckbox
            | Command::MarkDone
            | Command::Heading(_)
            | Command::Bullet
            | Command::Numbered
            | Command::Quote
            | Command::Turn(_) => {
                while let Some(at) = self.next_chosen(false) {
                    let Some(kind) = self.body.get(&at).map(|block| block.kind.clone()) else { continue };
                    let Some(next) = turned(&kind, command) else { continue };
                    let numbered = matches!(next, BlockKind::Item(Item { marker: Marker::Ordered { .. }, .. }));
                    outline::set_kind(&mut self.body, &at, next);
                    // A row made a numbered one takes the number its place gives it.
                    if let Some(siblings) = self.body.siblings_mut(&at).filter(|_| numbered) {
                        outline::renumber(siblings);
                    }
                    any = true;
                }
            }
            Command::Fold | Command::Unfold | Command::ToggleFold | Command::FoldCompletely | Command::UnfoldCompletely => {
                while let Some(at) = self.next_chosen(false) {
                    let Some(block) = self.body.get_mut(&at) else { continue };
                    any |= match command {
                        Command::Fold => set_fold(block, true),
                        Command::Unfold => set_fold(block, false),
                        Command::ToggleFold => set_fold(block, !block.folded),
                        Command::FoldCompletely => fold_all(std::slice::from_mut(block), true),
                        _ => fold_all(std::slice::from_mut(block), false),
                    };
                }
            }
            Command::ToggleCard => {
                // One way for all of them: as cards, unless every one is one already.
                let mut chosen = Vec::new();
                while let Some(at) = self.next_chosen(false) {
                    chosen.push(at);
                }
                let on = !chosen.iter().all(|at| self.body.get(at).is_some_and(|block| block.card));
                for at in chosen {
                    if let Some(block) = self.body.get_mut(&at).filter(|block| block.can_have_children()) {
                        any |= block.card != on;
                        block.card = on;
                    }
                }
            }
            Command::FoldByLevel | Command::UnfoldByLevel => {
                while let Some(at) = self.next_chosen(false) {
                    let Some(block) = self.body.get_mut(&at) else { continue };
                    let blocks = std::slice::from_mut(block);
                    any |= if *command == Command::FoldByLevel { fold_by_level(blocks) } else { unfold_by_level(blocks) };
                }
            }
            Command::FoldAllByLevel => any = fold_by_level(&mut self.body.blocks),
            Command::UnfoldAllByLevel => any = unfold_by_level(&mut self.body.blocks),
            Command::FoldAll => any = fold_all(&mut self.body.blocks, true),
            Command::UnfoldAll => any = fold_all(&mut self.body.blocks, false),
            Command::MoveDoneToBottom => {
                while let Some(at) = self.next_chosen(false) {
                    any |= self.body.get_mut(&at).is_some_and(|block| sink_done(&mut block.children));
                }
            }
            Command::Newline
            | Command::DeleteBackward
            | Command::Toggle(_)
            | Command::InsertBelow
            | Command::InsertAbove
            | Command::InsertChild
            | Command::JoinRows
            | Command::Group => {}
        }
        any.then_some(())
    }

    /// After rows were rearranged — or were not: takes the marks out,
    /// shows the tree again, and says how the view gets there. `position`
    /// is the first chosen row's, where the caret goes if its own row is
    /// gone. A caret that a fold put out of sight goes to the row that was
    /// `folding`; put out of sight any other way, it is shown again.
    fn rearranged(&mut self, before: String, done: Option<()>, position: usize, folding: bool) -> Option<Change> {
        unmark_all(&mut self.body.blocks, &[CHOSEN, ABOVE, BELOW]);
        let (anchor, caret) = (self.take_mark(ANCHOR), self.take_mark(CARET));
        done?;
        // Left as it was: nothing was done.
        if self.undone.last().is_some_and(|(body, _)| *body == self.body) {
            return None;
        }
        let mut shown = |place: Option<(Path, usize)>| {
            let (path, offset) = place?;
            let fold = (1..path.len()).find(|depth| self.body.get(&path[..*depth]).is_some_and(|over| over.folded));
            match fold {
                Some(depth) if folding => Some((path[..depth].to_vec(), 0)),
                _ => {
                    self.reveal(&path);
                    let offset = shown_in(self.body.get(&path)?, offset);
                    Some((path, offset))
                }
            }
        };
        let (anchor, caret) = (shown(anchor), shown(caret));
        self.project();
        let (range, replacement) = difference(&before, &self.text);
        let gone = self.rows.get(position.min(self.rows.len().saturating_sub(1))).map_or(0, |row| row.range.start);
        let end = caret.map_or(gone, |(path, offset)| self.place(&path, offset));
        let start = anchor.map_or(end, |(path, offset)| self.place(&path, offset));
        Some(Change { range, replacement, selection: start.min(end)..start.max(end) })
    }

    // --- Rows carried ------------------------------------------------------------

    /// Where rows carried would go, put down before a row: the row shown
    /// above that place and the one below it — the rows carried, and what
    /// is under them, passed over — and how deep, held to what can be
    /// there: no deeper than under the row above, if that row can hold
    /// rows and shows them; no shallower than the row below.
    fn drop_place(&self, chosen: &[Path], before: usize, depth: usize) -> Option<(Option<Path>, Option<Path>, usize)> {
        let before = before.min(self.rows.len());
        // Among the rows under one carried: nowhere to go.
        if self.rows.get(before).is_some_and(|row| chosen.iter().any(|top| row.path.len() > top.len() && row.path.starts_with(top))) {
            return None;
        }
        let stays = |row: &&RowSpan| !chosen.iter().any(|top| row.path.starts_with(top));
        let above = self.rows[..before].iter().rev().find(stays).map(|row| row.path.clone());
        let below = self.rows[before..].iter().find(stays).map(|row| row.path.clone());
        let deepest = above.as_ref().map_or(0, |path| {
            let holds = self.body.get(path).is_some_and(|block| block.can_have_children() && !block.folded);
            path.len() - 1 + usize::from(holds)
        });
        let shallowest = below.as_ref().map_or(0, |path| path.len() - 1).min(deepest);
        Some((above, below, depth.clamp(shallowest, deepest)))
    }

    /// How deep rows carried would lie, put down before a row at a depth
    /// asked for: the depth [`move_rows`](Self::move_rows) would give
    /// them, for a view to show where they will go. Depths count the rows
    /// a row is under: 0 at the top. `None` where they cannot be put
    /// down: among the rows under one of them.
    pub fn drop_depth(&self, rows: &[usize], before: usize, depth: usize) -> Option<usize> {
        if self.rows.is_empty() {
            return None;
        }
        self.drop_place(&self.chosen(&(0..0), Some(rows)), before, depth).map(|place| place.2)
    }

    /// Puts rows of an outline, with what is under them, before another
    /// row — `before` counts the rows shown, and one past the last is the
    /// end — at a depth: what carrying a row with a finger and letting go
    /// does. The depth is held to what can be there
    /// ([`drop_depth`](Self::drop_depth)). The blank lines of the page
    /// stay where they were. `None` when that is where the rows already
    /// are, when it is among the rows under one of them, and as text.
    pub fn move_rows(&mut self, rows: &[usize], before: usize, depth: usize, selection: Range<usize>) -> Option<Change> {
        self.undoably(selection, |session, selection| {
            if session.rows.is_empty() {
                return None;
            }
            let before_text = session.text.clone();
            let chosen = session.chosen(&selection, Some(rows));
            let position = session.rows.iter().position(|row| Some(&row.path) == chosen.first())?;
            let (above, below, depth) = session.drop_place(&chosen, before, depth)?;
            session.mark(&selection, &chosen);
            for (path, mark) in [(&above, ABOVE), (&below, BELOW)] {
                if let Some(block) = path.as_ref().and_then(|path| session.body.get_mut(path)) {
                    block.text.push(mark);
                }
            }
            // Taken out, the last first; the blank lines before each stay with the place.
            let mut carried: Vec<Block> = Vec::new();
            while let Some(at) = session.next_chosen(true) {
                let Some(mut block) = outline::remove(&mut session.body, &at) else { continue };
                if let Some(follower) = session.body.get_mut(&at).filter(|follower| follower.layout.gap.is_empty()) {
                    follower.layout.gap = std::mem::take(&mut block.layout.gap);
                }
                block.layout.gap.clear();
                carried.insert(0, block);
            }
            let (above, below) = (marked(&session.body, ABOVE, false), marked(&session.body, BELOW, false));
            let mut at = match &above {
                None => vec![0],
                // Under the row above: before its first row, or its only one.
                Some(above) if depth == above.len() => {
                    let first = below.as_ref().filter(|below| below.len() == above.len() + 1 && below.starts_with(above)).map(|below| below[above.len()]);
                    [above.as_slice(), &[first.unwrap_or(session.body.get(above).map_or(0, |block| block.children.len()))]].concat()
                }
                // After the row above, or after one it is under.
                Some(above) => {
                    let mut after = above[..=depth.min(above.len() - 1)].to_vec();
                    *after.last_mut()? += 1;
                    after
                }
            };
            for (index, mut block) in carried.into_iter().enumerate() {
                // At another depth, it is set in as that depth asks, and no further.
                if chosen.get(index).map_or(0, Vec::len) != at.len() {
                    block.layout.extra_indent = 0;
                }
                // Those where they go keep the blank lines before them, above.
                if index == 0 {
                    if let Some(follower) = session.body.get_mut(&at) {
                        block.layout.gap = std::mem::take(&mut follower.layout.gap);
                    }
                }
                outline::insert(&mut session.body, &at, block);
                *at.last_mut()? += 1;
            }
            session.rearranged(before_text, Some(()), position, false)
        })
    }

    /// Puts rows written as Markdown — carried here from another note, or
    /// from anywhere — before a row, at a depth: where
    /// [`drop_depth`](Self::drop_depth), asked with no rows, says they
    /// would go. A row that brings a name a row here already has comes
    /// without it. The caret is put at the first of them. `None` in a
    /// note shown as text, and for Markdown with nothing in it.
    pub fn insert_rows(&mut self, markdown: &str, before: usize, depth: usize, selection: Range<usize>) -> Option<Change> {
        self.undoably(selection, |session, _| {
            let mut carried = read_marks(Document::parse(markdown)).blocks;
            if carried.is_empty() {
                return None;
            }
            session.unname(&mut carried);
            let before_text = session.text.clone();
            let (above, below, depth) = session.drop_place(&[], before, depth)?;
            let mut at = match &above {
                None => vec![0],
                Some(above) if depth == above.len() => {
                    let first = below.as_ref().filter(|below| below.len() == above.len() + 1 && below.starts_with(above)).map(|below| below[above.len()]);
                    [above.as_slice(), &[first.unwrap_or(session.body.get(above).map_or(0, |block| block.children.len()))]].concat()
                }
                Some(above) => {
                    let mut after = above[..=depth.min(above.len() - 1)].to_vec();
                    *after.last_mut()? += 1;
                    after
                }
            };
            let first = at.clone();
            for (index, mut block) in carried.into_iter().enumerate() {
                block.layout.extra_indent = 0;
                block.layout.gap.clear();
                if index == 0 {
                    if let Some(follower) = session.body.get_mut(&at) {
                        block.layout.gap = std::mem::take(&mut follower.layout.gap);
                    }
                }
                outline::insert(&mut session.body, &at, block)?;
                *at.last_mut()? += 1;
            }
            session.project();
            let (range, replacement) = difference(&before_text, &session.text);
            let caret = session.place(&first, 0);
            Some(Change { range, replacement, selection: caret..caret })
        })
    }

    // --- What a view asks of rows --------------------------------------------------

    /// For each row shown: whether it is folded, and whether it has rows
    /// under it — shown or not.
    pub fn row_folds(&self) -> Vec<(bool, bool)> {
        self.rows
            .iter()
            .map(|row| self.body.get(&row.path).map_or((false, false), |block| (block.folded && !block.children.is_empty(), !block.children.is_empty())))
            .collect()
    }

    /// Of each row shown that is folded: how many of the tasks hidden under
    /// it are done, and how many there are — its progress, though none of
    /// them is shown. (0, 0) for every other row.
    pub fn row_hidden_tasks(&self) -> Vec<(u32, u32)> {
        self.rows
            .iter()
            .map(|row| {
                let Some(block) = self.body.get(&row.path) else { return (0, 0) };
                if !block.folded || block.children.is_empty() {
                    return (0, 0);
                }
                block.walk().skip(1).fold((0, 0), |(done, total), inner| match &inner.kind {
                    BlockKind::Item(Item { task: Some(task), .. }) => (done + u32::from(matches!(task, Task::Done(_))), total + 1),
                    _ => (done, total),
                })
            })
            .collect()
    }

    /// Of each row shown, whether it is shown as the card of its link.
    pub fn row_cards(&self) -> Vec<bool> {
        self.rows.iter().map(|row| self.body.get(&row.path).is_some_and(|block| block.card)).collect()
    }

    /// What can be done to a row shown: what a menu for it offers.
    pub fn row_info(&self, row: usize) -> Option<RowInfo> {
        let path = &self.rows.get(row)?.path;
        let block = self.body.get(path)?;
        let (&index, _) = path.split_last()?;
        let siblings = match path.len() {
            1 => self.body.blocks.len(),
            _ => self.body.get(&path[..path.len() - 1])?.children.len(),
        };
        let under = || block.walk().skip(1);
        let folded = block.folded && !block.children.is_empty();
        let plain_bullet = matches!(block.kind, BlockKind::Item(Item { marker: Marker::Bullet(_), task: None }));
        Some(RowInfo {
            folded,
            has_children: !block.children.is_empty(),
            hidden: if folded { under().count() } else { 0 },
            shown: self.rows[row + 1..].iter().take_while(|below| below.path.starts_with(path)).count(),
            folds_inside: under().any(|inner| inner.folded && !inner.children.is_empty()),
            open_inside: !folded && under().any(|inner| !inner.folded && !inner.children.is_empty()),
            task: block.task_state().map(Task::is_done),
            has_checklist: plain_bullet && under().any(|inner| inner.task_state().is_some()),
            done_to_move: sink_done(&mut block.children.clone()),
            can_move_up: index > 0,
            can_move_down: index + 1 < siblings,
        })
    }

    /// Some rows shown, with what is under them, as Markdown of their
    /// own: what copying them puts on the pasteboard, and what goes with
    /// them to another note. A row under another of them is written once,
    /// under it.
    /// A row's own Markdown: its words as the note has them.
    pub fn row_markdown(&self, row: usize) -> Option<String> {
        Some(self.body.get(&self.rows.get(row)?.path)?.text.clone())
    }

    /// What words chosen in the view are, as Markdown: what copying them
    /// gives. Rows' words, each row on a line of its own.
    pub fn markdown_between(&self, range: Range<usize>) -> String {
        if self.rows.is_empty() {
            return String::new();
        }
        let range = clamp(&self.text, range);
        let (first, last) = (self.row_at(range.start), self.row_at(range.end));
        let mut lines = Vec::new();
        for index in first..=last {
            let row = &self.rows[index];
            let Some(block) = self.body.get(&row.path) else { continue };
            let view = &self.text[row.range.clone()];
            let a = if index == first { rich_offset(view, range.start.saturating_sub(row.range.start)) } else { 0 };
            let b = if index == last { rich_offset(view, range.end.saturating_sub(row.range.start)) } else { usize::MAX };
            let mut words = words_of(block);
            let b = b.min(words.text.len());
            words.split_off(b);
            let words = words.split_off(a.min(b));
            lines.push(if is_rich(block) { words.markdown(false) } else { words.text });
        }
        lines.join("\n")
    }

    pub fn markdown_of(&self, rows: &[usize]) -> String {
        let mut blocks: Vec<Block> = self.chosen(&(0..0), Some(rows)).iter().filter_map(|path| self.body.get(path).cloned()).collect();
        for block in &mut blocks {
            block.layout.extra_indent = 0;
        }
        if let Some(first) = blocks.first_mut() {
            first.layout.gap.clear();
        }
        Document { blocks, final_newline: true, line_ending: self.body.line_ending, ..Document::default() }.to_markdown()
    }

    // --- Focus ---------------------------------------------------------------------
    //
    // A session can be **focused** on one row of the outline: it then
    // shows, and edits, only the rows under that row — as a note of
    // their own, the first of them at the margin. The rest of the note
    // is kept aside, untouched, and [`markdown`](Self::markdown) is the
    // whole file all the same. A row is focused on by its name
    // ([`Block::anchor`]), which it is given when first asked for: the
    // name is written in the note, so a view of it — a card in a river —
    // can be remembered, and found again whatever is written around it.

    /// The whole body: what is shown, and — focused — what is not.
    fn whole(&self) -> std::borrow::Cow<'_, Document> {
        let Some(outer) = &self.outer else { return std::borrow::Cow::Borrowed(&self.body) };
        let mut whole = outer.whole.clone();
        if outer.with_root {
            // The row and what is under it, as written here: it may have become several, or none.
            let (index, parent) = outer.root.split_last().expect("a focus is on a row");
            let siblings = if parent.is_empty() { Some(&mut whole.blocks) } else { whole.get_mut(parent).map(|block| &mut block.children) };
            if let Some(siblings) = siblings.filter(|siblings| *index < siblings.len()) {
                let mut shown = self.body.blocks.clone();
                if let Some(first) = shown.first_mut().filter(|first| first.layout.gap.is_empty()) {
                    first.layout.gap = outer.root_gap.clone();
                }
                siblings.splice(*index..*index + 1, shown);
            }
            return std::borrow::Cow::Owned(whole);
        }
        if let Some(root) = whole.get_mut(&outer.root) {
            root.children = self.body.blocks.clone();
            // The empty row a focus on a row with nothing under it is given to write in.
            if matches!(root.children.as_slice(), [only] if only.text.is_empty() && only.children.is_empty() && only.anchor.is_none()) {
                root.children.clear();
            }
        }
        std::borrow::Cow::Owned(whole)
    }

    /// The name of a row shown, given one now if it had none: what
    /// [`set_focus`](Self::set_focus) takes, and what a river keeps. Only
    /// a list's row can have one — only it can have rows under it.
    pub fn anchor_row(&mut self, row: usize) -> Option<String> {
        let path = self.rows.get(row)?.path.clone();
        self.anchor_at(&path, true)
    }

    /// The name of the block at a path — in the body shown (`shown`), or
    /// in what a focused session keeps aside.
    fn anchor_at(&mut self, path: &[usize], shown: bool) -> Option<String> {
        let name = new_anchor(&self.whole());
        let document = if shown { &mut self.body } else { &mut self.outer.as_mut()?.whole };
        let block = document.get_mut(path).filter(|block| block.can_have_children())?;
        Some(block.anchor.get_or_insert(name).clone())
    }

    /// The name of the row focused on, if the session is focused.
    pub fn focus(&self) -> Option<String> {
        let outer = self.outer.as_ref()?;
        outer.whole.get(&outer.root)?.anchor.clone()
    }

    /// Focuses on the row of a name — or, given none, on nothing: the
    /// whole note is shown again. Says whether there was such a row; if
    /// not, the whole note is shown. A focused session is an outline;
    /// what was done before cannot be undone after.
    pub fn set_focus(&mut self, name: Option<&str>) -> bool {
        if let Some(outer) = self.outer.take() {
            let mut whole = self.whole_with(outer);
            std::mem::swap(&mut self.body, &mut whole);
        }
        self.undone.clear();
        self.redone.clear();
        self.typing = None;
        let found = name.is_none_or(|name| anchored(&self.body, name).is_some_and(|root| self.focus_at(root)));
        self.project();
        found
    }

    /// Focuses on the block at a path of the whole body — which is then
    /// all the session shows of it. Says whether there is such a block.
    fn focus_at(&mut self, root: Path) -> bool {
        let Some(block) = self.body.get_mut(&root) else { return false };
        let mut under = std::mem::take(&mut block.children);
        if under.is_empty() {
            under.push(Block::bullet(""));
        }
        let shown = Document { blocks: under, final_newline: true, line_ending: self.body.line_ending, ..Document::default() };
        let whole = std::mem::replace(&mut self.body, shown);
        self.outer = Some(Outer { whole, root, with_root: false, root_gap: Vec::new() });
        true
    }

    /// Shows only a row and what is under it: a place in the note, as a
    /// card of what links to a page shows one, the row itself written in
    /// with the rest. What is written is written in the note all the same.
    /// Nothing is named. `path` is the row's as the note's file reads —
    /// [`Note::parse`](crate::Note::parse), and so the index: its title
    /// heading, if it has one, the first block. Says whether there is such
    /// a row; if not, the whole note is shown.
    pub fn focus_on_row(&mut self, path: &[usize]) -> bool {
        self.set_focus(None);
        // The title heading is kept apart from the body here: a block fewer at the top.
        let mut path = path.to_vec();
        if !self.heading.is_empty() {
            match path.first_mut() {
                Some(first) if *first > 0 => *first -= 1,
                _ => return false,
            }
        }
        let path = path.as_slice();
        let Some(block) = self.body.get(path).cloned() else { return false };
        let mut block = block;
        // Shown first, it has nothing before it to be set apart from: its gap kept aside.
        let root_gap = std::mem::take(&mut block.layout.gap);
        let shown = Document { blocks: vec![block], final_newline: true, line_ending: self.body.line_ending, ..Document::default() };
        let whole = std::mem::replace(&mut self.body, shown);
        self.outer = Some(Outer { whole, root: path.to_vec(), with_root: true, root_gap });
        self.project();
        true
    }

    /// Focuses where a mention is: on the first list item that links to a
    /// page by any of `names` — its own words, not those under it — the
    /// smallest block that holds the mention, with what is under it. For a
    /// card showing where a page is spoken of. Nothing is named, and
    /// nothing in the note changes. Says whether there was such a row; if
    /// not, the whole note is shown.
    pub fn focus_on_links(&mut self, names: &[String]) -> bool {
        let keys: Vec<String> = names.iter().map(|name| name_key(name)).filter(|key| !key.is_empty()).collect();
        self.focus_where(|session| {
            let found = session.body.rows().into_iter().find(|row| row.block.can_have_children() && links_to(&row.block.text, &keys))?.path;
            session.subtree_around(found)
        })
    }

    /// The smallest subtree holding a row that has rows under it: the row
    /// itself, if it has; else the row it is under, and so on up. None —
    /// the whole note — when no row above it has any.
    fn subtree_around(&self, mut path: Path) -> Option<Path> {
        while !path.is_empty() && !self.body.get(&path).is_some_and(|block| block.can_have_children() && !block.children.is_empty()) {
            path.pop();
        }
        (!path.is_empty()).then_some(path)
    }

    /// Focuses on the smallest list item that holds every place any of
    /// `words` is said, case aside — as a find narrows a note to where what
    /// was looked for is. Says whether there was one smaller than the note.
    pub fn focus_on_words(&mut self, words: &[String]) -> bool {
        let words: Vec<String> = words.iter().map(|word| word.to_lowercase()).filter(|word| !word.is_empty()).collect();
        self.focus_where(|session| {
            let found: Vec<Path> = session.body.rows().into_iter().filter(|row| says(&row.block.text, &words)).map(|row| row.path).collect();
            let first = found.first()?;
            // What all of them are under — or they themselves, one row.
            let mut common = first.clone();
            for path in &found[1..] {
                let same = common.iter().zip(path).take_while(|(a, b)| a == b).count();
                common.truncate(same);
            }
            // Narrowed to a list item with rows under it, never past the note's top.
            session.subtree_around(common)
        })
    }

    fn focus_where(&mut self, find: impl FnOnce(&Session) -> Option<Path>) -> bool {
        self.set_focus(None);
        let Some(root) = find(self) else { return false };
        let found = self.focus_at(root);
        self.project();
        found
    }

    /// The whole body, of a session that was focused: its parts put together.
    fn whole_with(&mut self, outer: Outer) -> Document {
        self.outer = Some(outer);
        let whole = self.whole().into_owned();
        self.outer = None;
        whole
    }

    /// The words of the row focused on: the title of what is shown.
    pub fn focus_title(&self) -> Option<String> {
        let outer = self.outer.as_ref()?;
        Some(outer.whole.get(&outer.root)?.text.clone())
    }

    /// The row focused on as it reads, its Markdown taken out: what to call what is shown.
    pub fn focus_label(&self) -> Option<String> {
        self.focus_title().map(|title| inline::plain_text(&title))
    }

    /// Writes the row focused on anew: its words, on one line.
    pub fn set_focus_title(&mut self, title: &str) {
        let Some(outer) = &mut self.outer else { return };
        if let Some(root) = outer.whole.get_mut(&outer.root) {
            root.text = title.split_whitespace().collect::<Vec<_>>().join(" ");
        }
    }

    /// The rows the row focused on is under, outermost first, each as it
    /// reads: the way to it from the note's top.
    pub fn focus_trail(&self) -> Vec<String> {
        let Some(outer) = &self.outer else { return Vec::new() };
        (1..outer.root.len()).filter_map(|depth| outer.whole.get(&outer.root[..depth])).map(|block| inline::plain_text(&block.text)).collect()
    }

    /// The name of a row the row focused on is under — the one right
    /// over it (`levels` 1), the one over that — given one now if it had
    /// none: what to focus on, to see more. `None` where there is no such
    /// row: `levels` up is the whole note.
    pub fn focus_out(&mut self, levels: usize) -> Option<String> {
        let root = self.outer.as_ref()?.root.clone();
        let depth = root.len().checked_sub(levels).filter(|depth| *depth >= 1 && levels >= 1)?;
        self.anchor_at(&root[..depth], false)
    }

    // --- Folds ---------------------------------------------------------------------

    /// The rows folded: each by its place among all the body's rows —
    /// shown or not, counted from the first — and its words. The form a
    /// river keeps them in ([`crate::river::Card::folded_rows`]): what an
    /// app saves, and hands back with [`set_folded_rows`](Self::set_folded_rows).
    pub fn folded_rows(&self) -> Vec<FoldedRow> {
        let folded = |block: &Block| block.folded && !block.children.is_empty();
        if !self.body.walk().any(folded) {
            return Vec::new();
        }
        self.body.rows().iter().enumerate().filter(|(_, row)| folded(row.block)).map(|(index, row)| FoldedRow { index, text: row.block.text.clone() }).collect()
    }

    /// Every row of what is shown — under folds or not — in reading
    /// order: what a search of the outline looks through. A row is known
    /// by its place here, as a fold is ([`folded_rows`](Self::folded_rows)).
    pub fn outline(&self) -> Vec<OutlineRow> {
        self.body
            .rows()
            .into_iter()
            .map(|row| OutlineRow {
                depth: row.depth,
                text: row.block.text.clone(),
                heading: match row.block.kind {
                    BlockKind::Heading(level) => Some(level),
                    _ => None,
                },
                task: match row.block.kind {
                    BlockKind::Item(item) => item.task.map(|task| matches!(task, Task::Done(_))),
                    _ => None,
                },
                has_children: !row.block.children.is_empty(),
            })
            .collect()
    }

    /// Brings a row into sight: the rows it is under unfolded. Where its
    /// words then start in the text, if it is shown; `None` for no such
    /// row, or one the view does not show (in a note shown as text).
    pub fn reveal_row(&mut self, index: usize) -> Option<usize> {
        let path = self.body.rows().get(index)?.path.clone();
        let mut opened = false;
        for end in 1..path.len() {
            if let Some(block) = self.body.get_mut(&path[..end]) {
                if block.folded {
                    block.folded = false;
                    opened = true;
                }
            }
        }
        if opened {
            self.typing = None;
            self.project();
        }
        let span = self.rows.iter().find(|row| row.path == path)?;
        Some(span.range.start)
    }

    /// Folds these rows, and no others: as the app remembers them. A row
    /// is found by its words — at its place, or nearest to it, the note
    /// having perhaps changed since ([`Document::locate`] tells how a
    /// block is known again) — and one no longer there, or with nothing
    /// under it, is passed over. Says whether anything changed; if it
    /// did, the view shows other text ([`text`](Self::text)), and what was
    /// done before cannot be undone after.
    pub fn set_folded_rows(&mut self, rows: &[FoldedRow]) -> bool {
        let before = self.folded_rows();
        self.fold(rows);
        if self.folded_rows() == before {
            return false;
        }
        self.undone.clear();
        self.redone.clear();
        self.typing = None;
        self.project();
        true
    }

    /// Folds the rows that answer to these, and unfolds every other.
    fn fold(&mut self, rows: &[FoldedRow]) {
        if rows.is_empty() && !self.body.walk().any(|block| block.folded) {
            return;
        }
        let all = self.body.rows();
        let fits = |at: usize, row: &FoldedRow| all.get(at).is_some_and(|found| found.block.text == row.text && !found.block.children.is_empty());
        let paths: Vec<Path> = rows
            .iter()
            .filter_map(|row| {
                let at =
                    if fits(row.index, row) { Some(row.index) } else { (0..all.len()).filter(|at| fits(*at, row)).min_by_key(|at| at.abs_diff(row.index)) };
                at.map(|at| all[at].path.clone())
            })
            .collect();
        drop(all);
        fold_all(&mut self.body.blocks, false);
        for path in paths {
            if let Some(block) = self.body.get_mut(&path) {
                block.folded = true;
            }
        }
    }
}

/// What can be done to a row of an outline: see [`Session::row_info`].
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct RowInfo {
    pub folded: bool,
    /// Whether it has rows under it, shown or folded away.
    pub has_children: bool,
    /// How many rows its fold hides.
    pub hidden: usize,
    /// How many rows are shown under it: those that go where it goes.
    pub shown: usize,
    /// Whether a row under it, however deep, is folded: Unfold Completely
    /// has something to do.
    pub folds_inside: bool,
    /// Whether it is unfolded and a row under it could be folded: Fold
    /// Completely has something to do.
    pub open_inside: bool,
    /// Its checkbox: open, or done. `None` for a row without one.
    pub task: Option<bool>,
    /// Whether it is a plain bullet with checkboxes among the rows under
    /// it: a checklist's head.
    pub has_checklist: bool,
    /// Whether a checked row right under it stands before an unchecked
    /// one: Move Done to Bottom has something to do.
    pub done_to_move: bool,
    /// Whether it has a row before it at its level to move above, and
    /// one after it to move below.
    pub can_move_up: bool,
    pub can_move_down: bool,
}

// Marks put in a block's words while rows are rearranged: noncharacters,
// which no text holds. See "Rows rearranged".
const ANCHOR: char = '\u{FDD0}';
const CARET: char = '\u{FDD1}';
const CHOSEN: char = '\u{FDD2}';
const ABOVE: char = '\u{FDD3}';
const BELOW: char = '\u{FDD4}';

/// The first block with a mark in its words, in reading order — or the last.
fn marked(document: &Document, mark: char, last: bool) -> Option<Path> {
    let rows = document.rows();
    let mut found = rows.iter().filter(|row| row.block.text.contains(mark)).map(|row| row.path.clone());
    if last {
        found.next_back()
    } else {
        found.next()
    }
}

/// Takes a mark out of a block's words; says where it was.
fn unmark(document: &mut Document, path: &[usize], mark: char) -> Option<usize> {
    let block = document.get_mut(path)?;
    let at = block.text.find(mark)?;
    block.text.remove(at);
    Some(at)
}

fn unmark_all(blocks: &mut [Block], marks: &[char]) {
    for block in blocks {
        if block.text.contains(marks) {
            block.text.retain(|c| !marks.contains(&c));
        }
        unmark_all(&mut block.children, marks);
    }
}

/// The rows an outline shows, in reading order: every block not under a
/// folded one.
fn visible(document: &Document) -> Vec<Path> {
    fn visit(blocks: &[Block], path: &mut Path, out: &mut Vec<Path>) {
        for (index, block) in blocks.iter().enumerate() {
            path.push(index);
            out.push(path.clone());
            if !block.folded {
                visit(&block.children, path, out);
            }
            path.pop();
        }
    }
    let mut out = Vec::new();
    visit(&document.blocks, &mut Vec::new(), &mut out);
    out
}

/// What a folded row's first line ends with, in the note's file: which
/// rows are folded is the note's own to remember, and so the same in
/// every river and on every device. A comment, which nothing shows.
pub const FOLDED: &str = "<!-- folded -->";

/// What a row shown as the card of its link ends with, in the note's
/// file: how a link is shown is the note's own, the same everywhere. A
/// comment, which other readers of Markdown do not show.
pub const CARD: &str = "<!-- card -->";

/// A row's name, as the note's file has it after the row's first line:
/// `<!-- ^k3f9 -->`.
fn written_anchor(name: &str) -> String {
    format!("<!-- ^{name} -->")
}

/// The name in a comment that is a row's name and nothing else.
fn read_anchor(comment: &str) -> Option<&str> {
    let name = comment.strip_prefix("<!--")?.strip_suffix("-->")?.trim().strip_prefix('^')?;
    (!name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')).then_some(name)
}

/// A body as it was read, the marks at the end of its rows' first lines
/// taken out of their words: a row marked folded, having rows under it,
/// is folded; a row with a name has it as its [`Block::anchor`].
fn read_marks(mut document: Document) -> Document {
    fn read(blocks: &mut [Block]) {
        for block in blocks {
            while block.can_have_children() {
                let line = block.text.find('\n').unwrap_or(block.text.len());
                let first = block.text[..line].trim_end();
                if let Some(kept) = first.strip_suffix(FOLDED) {
                    let kept = kept.trim_end().len();
                    block.text.replace_range(kept..line, "");
                    block.folded = !block.children.is_empty();
                } else if let Some(kept) = first.strip_suffix(CARD) {
                    let kept = kept.trim_end().len();
                    block.text.replace_range(kept..line, "");
                    block.card = true;
                } else if let Some((at, name)) = first.rfind("<!--").and_then(|at| Some((at, read_anchor(&first[at..])?))) {
                    // The first written is the one kept, were there two.
                    block.anchor = Some(name.to_owned());
                    let kept = first[..at].trim_end().len();
                    block.text.replace_range(kept..line, "");
                } else {
                    break;
                }
            }
            read(&mut block.children);
        }
    }
    read(&mut document.blocks);
    document
}

/// A body as it is written: each named row's first line ending with its
/// name, and each folded row's with the mark of a fold.
fn written_marks(document: &Document) -> std::borrow::Cow<'_, Document> {
    fn write(blocks: &mut [Block]) {
        for block in blocks {
            let folded = block.folded && !block.children.is_empty();
            let marks: Vec<String> = block
                .anchor
                .as_deref()
                .map(written_anchor)
                .into_iter()
                .chain(block.card.then(|| CARD.to_owned()))
                .chain(folded.then(|| FOLDED.to_owned()))
                .collect();
            if !marks.is_empty() {
                let line = block.text.find('\n').unwrap_or(block.text.len());
                let gap = if block.text[..line].is_empty() { "" } else { " " };
                block.text.insert_str(line, &format!("{gap}{}", marks.join(" ")));
            }
            write(&mut block.children);
        }
    }
    if !document.walk().any(|block| block.anchor.is_some() || block.card || (block.folded && !block.children.is_empty())) {
        return std::borrow::Cow::Borrowed(document);
    }
    let mut marked = document.clone();
    write(&mut marked.blocks);
    std::borrow::Cow::Owned(marked)
}

/// Whether a block's words link to a page by one of these name keys.
fn links_to(text: &str, keys: &[String]) -> bool {
    fn any(spans: &[inline::Span], keys: &[String]) -> bool {
        spans.iter().any(|span| {
            let target = match &span.kind {
                inline::SpanKind::WikiLink { target, .. } => Some(target.as_str()),
                inline::SpanKind::Tag(name) => Some(name.as_str()),
                _ => None,
            };
            target.is_some_and(|target| keys.contains(&name_key(target))) || any(&span.children, keys)
        })
    }
    !keys.is_empty() && any(&inline::parse(text), keys)
}

/// Whether a block's words say any of these, case aside.
fn says(text: &str, words: &[String]) -> bool {
    let text = inline::plain_text(text).to_lowercase();
    words.iter().any(|word| text.contains(word.as_str()))
}

/// A name for a row: a few letters no row of the body has.
fn new_anchor(document: &Document) -> String {
    use std::hash::{BuildHasher, Hasher};
    const LETTERS: &[u8] = b"abcdefghijklmnopqrstuvwxyz0123456789";
    loop {
        // Random as a hasher's keys are: nothing here needs more.
        let mut bits = std::collections::hash_map::RandomState::new().build_hasher().finish();
        let name: String = (0..6)
            .map(|_| {
                let letter = LETTERS[(bits % LETTERS.len() as u64) as usize] as char;
                bits /= LETTERS.len() as u64;
                letter
            })
            .collect();
        if !document.walk().any(|block| block.anchor.as_deref() == Some(name.as_str())) {
            return name;
        }
    }
}

/// Where the row of a name is.
fn anchored(document: &Document, name: &str) -> Option<Path> {
    document.rows().into_iter().find(|row| row.block.anchor.as_deref() == Some(name)).map(|row| row.path)
}

/// Folds a block, or unfolds it; a block with nothing under it is never
/// folded. Says whether that changed it.
fn set_fold(block: &mut Block, folded: bool) -> bool {
    let folded = folded && !block.children.is_empty();
    std::mem::replace(&mut block.folded, folded) != folded
}

/// Folds some blocks and every block under them, or unfolds them. Says
/// whether that changed any.
fn fold_all(blocks: &mut [Block], folded: bool) -> bool {
    let mut any = false;
    for block in blocks {
        any |= set_fold(block, folded);
        any |= fold_all(&mut block.children, folded);
    }
    any
}

/// The deepest level, among blocks and those under them, of rows whose
/// children are shown — counting the blocks given as level 0.
fn deepest_shown(blocks: &[Block], depth: usize) -> Option<usize> {
    blocks.iter().filter(|block| !block.children.is_empty() && !block.folded).map(|block| deepest_shown(&block.children, depth + 1).unwrap_or(depth)).max()
}

/// The shallowest level of folded rows that can be seen: under nothing folded.
fn shallowest_folded(blocks: &[Block], depth: usize) -> Option<usize> {
    blocks
        .iter()
        .filter_map(|block| match (block.children.is_empty(), block.folded) {
            (true, _) => None,
            (false, true) => Some(depth),
            (false, false) => shallowest_folded(&block.children, depth + 1),
        })
        .min()
}

fn fold_at(blocks: &mut [Block], depth: usize, level: usize, folded: bool) -> bool {
    let mut any = false;
    for block in blocks {
        if depth == level {
            any |= set_fold(block, folded);
        } else if !block.folded {
            any |= fold_at(&mut block.children, depth + 1, level, folded);
        }
    }
    any
}

/// Collapse by level, as Bike's: the deepest level of rows whose children
/// are shown is folded — level by level, outward, each time it is asked.
fn fold_by_level(blocks: &mut [Block]) -> bool {
    deepest_shown(blocks, 0).is_some_and(|level| fold_at(blocks, 0, level, true))
}

/// Expand by level: the shallowest level folded is shown — inward, a
/// level each time.
fn unfold_by_level(blocks: &mut [Block]) -> bool {
    shallowest_folded(blocks, 0).is_some_and(|level| fold_at(blocks, 0, level, false))
}

/// Puts the checked items of a list after the rest, each kind in the
/// order it was in; the blank lines stay where they were on the page.
/// Says whether any moved.
fn sink_done(children: &mut Vec<Block>) -> bool {
    let done = |block: &Block| block.task_state().is_some_and(Task::is_done);
    if !children.iter().skip_while(|block| !done(block)).any(|block| !done(block)) {
        return false;
    }
    let gaps: Vec<Vec<String>> = children.iter_mut().map(|block| std::mem::take(&mut block.layout.gap)).collect();
    let (mut sorted, sunk): (Vec<Block>, Vec<Block>) = std::mem::take(children).into_iter().partition(|block| !done(block));
    sorted.extend(sunk);
    for (block, gap) in sorted.iter_mut().zip(gaps) {
        block.layout.gap = gap;
    }
    *children = sorted;
    true
}

/// What a block of a kind becomes under a command; `None` when the
/// command has nothing to say to it.
fn turned(kind: &BlockKind, command: &Command) -> Option<BlockKind> {
    let item = |marker: Marker, task: Option<Task>| BlockKind::Item(Item { marker, task });
    let (marker, task) = match kind {
        BlockKind::Item(item) => (Some(item.marker), item.task),
        BlockKind::Paragraph | BlockKind::Heading(_) | BlockKind::Quote => (None, None),
        _ => return None,
    };
    let bullet = match marker {
        Some(Marker::Bullet(bullet)) => Some(bullet),
        _ => None,
    };
    let dash = bullet.filter(|b| *b != '+').unwrap_or('-');
    Some(match command {
        Command::CycleChecklist => match task {
            None => item(Marker::Bullet(dash), Some(Task::Open)),
            Some(Task::Open) => item(marker.unwrap_or(Marker::Bullet('-')), Some(Task::Done('x'))),
            Some(Task::Done(_)) => item(Marker::Bullet(dash), None),
        },
        // A box on, or off: the same box as the checklist's.
        Command::ToggleTask => match task {
            Some(_) => item(Marker::Bullet(dash), None),
            None => item(Marker::Bullet(dash), Some(Task::Open)),
        },
        Command::ToggleCheckbox => match task {
            Some(Task::Open) => item(marker?, Some(Task::Done('x'))),
            Some(Task::Done(_)) => item(marker?, Some(Task::Open)),
            None => return None,
        },
        Command::Heading(level) => {
            if *kind == BlockKind::Heading(*level) {
                BlockKind::Paragraph
            } else {
                BlockKind::Heading((*level).clamp(1, 6))
            }
        }
        Command::Bullet => {
            if bullet.is_some() && task.is_none() {
                BlockKind::Paragraph
            } else {
                item(Marker::Bullet('-'), None)
            }
        }
        Command::Numbered => {
            if matches!(marker, Some(Marker::Ordered { .. })) {
                BlockKind::Paragraph
            } else {
                item(Marker::Ordered { number: 1, delimiter: '.' }, None)
            }
        }
        Command::Quote => {
            if *kind == BlockKind::Quote {
                BlockKind::Paragraph
            } else {
                BlockKind::Quote
            }
        }
        Command::MarkDone => match task {
            Some(Task::Open) => item(marker?, Some(Task::Done('x'))),
            _ => return None,
        },
        Command::Turn(to) => match to {
            RowKind::Paragraph => BlockKind::Paragraph,
            RowKind::Bullet => item(Marker::Bullet(dash), None),
            RowKind::Checkbox => item(Marker::Bullet(dash), Some(task.unwrap_or(Task::Open))),
            RowKind::Task => item(Marker::Bullet('+'), Some(task.unwrap_or(Task::Open))),
            RowKind::Numbered => {
                item(marker.filter(|marker| matches!(marker, Marker::Ordered { .. })).unwrap_or(Marker::Ordered { number: 1, delimiter: '.' }), None)
            }
            RowKind::Heading(level) => BlockKind::Heading((*level).clamp(1, 6)),
            RowKind::Quote => BlockKind::Quote,
        },
        _ => return None,
    })
}

/// The arrow that what is typed completes: `>` after `-` is →, `-` after
/// `<` is ←, and the two characters become the one. Not in code — there
/// they are what was meant — and not the `-->` that ends a comment.
fn arrow(text: &str, range: &Range<usize>, typed: &str) -> Option<(Range<usize>, &'static str)> {
    if !range.is_empty() {
        return None;
    }
    let before = &text[..range.start];
    let arrow = match typed {
        ">" if before.ends_with('-') && !before.ends_with("--") => "→",
        "-" if before.ends_with('<') => "←",
        _ => return None,
    };
    // Inside a code span or a fence, a backtick before here is still open.
    if before.matches('`').count() % 2 == 1 {
        return None;
    }
    Some((range.start - 1..range.start, arrow))
}

/// How much of a note's text after its frontmatter is its title: a first
/// line that is `# Title` — after blank lines, if the file has any there
/// — with the blank lines after it.
fn heading_len(rest: &str) -> usize {
    let blank: usize = rest.split_inclusive('\n').take_while(|line| line.trim().is_empty() && line.ends_with('\n')).map(str::len).sum();
    let first = rest[blank..].split_inclusive('\n').next().unwrap_or("");
    let words = first.trim_end_matches(['\n', '\r']);
    if words.strip_prefix("# ").is_none_or(|title| title.trim().is_empty()) {
        return 0;
    }
    let mut end = blank + first.len();
    for line in rest[end..].split_inclusive('\n') {
        if !line.trim().is_empty() {
            break;
        }
        end += line.len();
    }
    end
}

fn clamp(text: &str, range: Range<usize>) -> Range<usize> {
    let floor = |mut at: usize| {
        at = at.min(text.len());
        while !text.is_char_boundary(at) {
            at -= 1;
        }
        at
    };
    let start = floor(range.start);
    start..floor(range.end).max(start)
}

/// Whether a line is a code fence: three backticks or tildes, and perhaps a language.
fn is_fence(line: &str) -> bool {
    let line = line.trim();
    let marks = line.len() - line.trim_start_matches(['`', '~']).len();
    marks >= 3 && line.chars().skip(marks).all(|c| c.is_alphanumeric() || "+#.-_".contains(c))
}

/// Whether a block's words are edited as rich text — shown without their
/// Markdown — rather than as written: code and tables are as written.
fn is_rich(block: &Block) -> bool {
    matches!(block.kind, BlockKind::Paragraph | BlockKind::Heading(_) | BlockKind::Item(_) | BlockKind::Quote)
}

/// A fenced block of code's parts: its opening fence line, its code, and
/// its closing fence — one made to match, if it had none. `None` for a
/// block that is not code between fences.
fn fenced(block: &Block) -> Option<(&str, &str, String)> {
    if block.kind != BlockKind::Code {
        return None;
    }
    let (open, rest) = block.text.split_once('\n').unwrap_or((&block.text, ""));
    let mark = open.trim_start().chars().next().filter(|c| matches!(c, '`' | '~'))?;
    let run = open.trim_start().chars().take_while(|c| *c == mark).count();
    if run < 3 {
        return None;
    }
    let closes = |line: &str| line.trim().len() >= run && line.trim().chars().all(|c| c == mark);
    Some(match rest.rsplit_once('\n') {
        Some((code, close)) if closes(close) => (open, code, close.to_owned()),
        None if closes(rest) => (open, "", rest.to_owned()),
        _ => (open, rest, mark.to_string().repeat(run)),
    })
}

/// A block's words: rich, as written — or, for code between fences, the
/// code: its fences are Markdown, and never shown.
fn words_of(block: &Block) -> Rich {
    if is_rich(block) {
        Rich::parse(&block.text)
    } else if let Some((_, code, _)) = fenced(block) {
        Rich::plain(code)
    } else {
        Rich::plain(&block.text)
    }
}

/// Words put back in a block: as Markdown, as written, or as code between its fences.
fn set_words(block: &mut Block, words: &Rich) {
    block.text = if is_rich(block) {
        words.markdown(!matches!(block.kind, BlockKind::Heading(_)))
    } else if let Some((open, _, close)) = fenced(block) {
        let between = if words.text.is_empty() { String::new() } else { format!("{}\n", words.text) };
        format!("{open}\n{between}{close}")
    } else {
        words.text.clone()
    };
}

/// A place in a row as the view shows it — its line breaks U+2028 — as a
/// place in its words, whose line breaks are `\n`.
fn rich_offset(view_row: &str, offset: usize) -> usize {
    let offset = offset.min(view_row.len());
    offset - view_row[..offset].matches(SOFT_BREAK).count() * (SOFT_BREAK.len_utf8() - 1)
}

/// A place in a row's words as the view shows it.
fn view_offset(words: &str, offset: usize) -> usize {
    let offset = offset.min(words.len());
    offset + words[..offset].matches('\n').count() * (SOFT_BREAK.len_utf8() - 1)
}

/// A block's Markdown, at a place in its words.
fn markdown_at(block: &Block, rich: usize) -> usize {
    if is_rich(block) {
        Rich::markdown_offset(&block.text, rich, false)
    } else if let Some((open, code, _)) = fenced(block) {
        open.len() + 1 + rich.min(code.len())
    } else {
        rich
    }
}

/// Where a place in a block's Markdown is shown in its row.
fn shown_in(block: &Block, markdown: usize) -> usize {
    let rich = if is_rich(block) {
        Rich::shown_offset(&block.text, markdown)
    } else if let Some((open, code, _)) = fenced(block) {
        markdown.saturating_sub(open.len() + 1).min(code.len())
    } else {
        markdown
    };
    view_offset(&words_of(block).text, rich)
}

/// Text pasted, as the blocks it is: Markdown's, but that each line of a
/// paragraph is one of its own — text from elsewhere breaks its lines
/// where it means them to break.
fn pasted_blocks(text: &str) -> Vec<Block> {
    let mut blocks = Vec::new();
    for mut block in read_marks(Document::parse(text)).blocks {
        if block.kind != BlockKind::Paragraph {
            blocks.push(block);
            continue;
        }
        let mut gap = std::mem::take(&mut block.layout.gap);
        for line in block.text.split('\n').map(str::trim).filter(|line| !line.is_empty()) {
            let mut paragraph = Block::new(BlockKind::Paragraph, line);
            paragraph.layout.gap = std::mem::take(&mut gap);
            blocks.push(paragraph);
        }
    }
    blocks
}

/// What text inserted in words means: Markdown, for what was pasted or
/// put in whole — a link completed, a picture — and plain for what is typed.
fn inserted(piece: &str) -> Rich {
    if piece.chars().count() > 1 {
        let rich = Rich::parse(piece);
        if !rich.runs.is_empty() {
            return rich;
        }
    }
    Rich::plain(piece)
}

/// The layout's runs for a rich row: its marks, and its atoms, in the view.
fn rich_runs(words: &Rich, row_start: usize, runs: &mut Vec<editor::Run>) {
    use editor::RunKind;
    let at = |offset: usize| row_start + view_offset(&words.text, offset);
    for run in &words.runs {
        let kind = match &run.mark {
            Mark::Strong => RunKind::Strong,
            Mark::Emphasis(_) => RunKind::Emphasis,
            Mark::Strikethrough => RunKind::Strikethrough,
            Mark::Highlight => RunKind::Highlight,
            Mark::Code(_) => RunKind::Code,
            Mark::Link { target, .. } => RunKind::WebLink { url: target.clone() },
            Mark::Autolink | Mark::Url => RunKind::WebLink { url: words.text[run.range.clone()].to_owned() },
            Mark::Tag(name) => RunKind::Tag { name: name.clone() },
            Mark::Atom(atom) => match &atom.kind {
                AtomKind::Page { target, embed, .. } => RunKind::PageLink { target: target.clone(), embed: *embed },
                AtomKind::Picture { source, alt, width, height } => RunKind::Image { source: source.clone(), alt: alt.clone(), width: *width, height: *height },
                AtomKind::Comment => RunKind::Markup,
            },
        };
        runs.push(editor::Run { range: at(run.range.start)..at(run.range.end), kind });
    }
}

/// The least that turns one text into another: a range of the first, and
/// what replaces it.
fn difference(before: &str, after: &str) -> (Range<usize>, String) {
    let mut start = before.bytes().zip(after.bytes()).take_while(|(a, b)| a == b).count();
    while !before.is_char_boundary(start) || !after.is_char_boundary(start) {
        start -= 1;
    }
    let (rest_before, rest_after) = (&before[start..], &after[start..]);
    let mut same = rest_before.bytes().rev().zip(rest_after.bytes().rev()).take_while(|(a, b)| a == b).count();
    while !rest_before.is_char_boundary(rest_before.len() - same) || !rest_after.is_char_boundary(rest_after.len() - same) {
        same -= 1;
    }
    (start..before.len() - same, rest_after[..rest_after.len() - same].to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::inline::Style;

    const NOTE: &str = "---\ntags: [Projects]\n---\n# Project Atlas\n\nA paragraph\nof two lines.\n\n## Next\n\n*   Book a room\n    *   ask [[Grace]]\n+ [ ] Send invites\n1. First\n\n```query\ntag: Person\n```\n";

    /// Applies a change to what a view shows, as the view would.
    fn shown(view: &mut String, change: &Change) {
        view.replace_range(change.range.clone(), &change.replacement);
    }

    /// A session in an outline, and the view of it.
    #[test]
    fn the_outline_lists_every_row_and_a_row_is_brought_into_sight() {
        let mut session = Session::new("- one\n  - two\n    - three\n- four\n");
        let rows: Vec<(usize, String)> = session.outline().into_iter().map(|row| (row.depth, row.text)).collect();
        assert_eq!(rows, vec![(0, "one".into()), (1, "two".into()), (2, "three".into()), (0, "four".into())]);
        // "one" folded: "three" is not shown, but listed still.
        session.set_folded_rows(&[FoldedRow { index: 0, text: "one".into() }]);
        assert_eq!(session.text(), "one\nfour");
        assert_eq!(session.outline().len(), 4);
        let at = session.reveal_row(2).unwrap();
        assert_eq!(session.text(), "one\ntwo\nthree\nfour");
        assert_eq!(&session.text()[at..at + 5], "three");
        assert!(session.reveal_row(9).is_none());
    }

    #[test]
    fn a_folded_row_is_marked_in_the_file_and_read_folded_again() {
        const NOTE: &str = "# Plan\n\n- one\n  - under\n- [ ] two\n  more of two\n  - under two\n- three\n";
        let (mut session, mut view) = outline(NOTE);
        on(&mut session, &mut view, &["one"], 0, Command::ToggleFold).unwrap();
        on(&mut session, &mut view, &["two"], 0, Command::ToggleFold).unwrap();
        let written = session.markdown();
        assert_eq!(written, "# Plan\n\n- one <!-- folded -->\n  - under\n- [ ] two <!-- folded -->\n  more of two\n  - under two\n- three\n");
        // Read again: folded as they were, and the marks no part of the rows' words.
        let again = Session::new(&written);
        assert_eq!(again.folded_rows().iter().map(|row| (row.index, row.text.as_str())).collect::<Vec<_>>(), [(0, "one"), (2, "two\nmore of two")]);
        assert!(!again.text().contains("folded") && !again.text().contains("under"));
        assert_eq!(again.markdown(), written);
        // Unfolded, a row is written as it was; a mark on a row with nothing under it is dropped.
        let (mut session, mut view) = outline(&written);
        on(&mut session, &mut view, &["one"], 0, Command::ToggleFold).unwrap();
        on(&mut session, &mut view, &["two"], 0, Command::ToggleFold).unwrap();
        assert_eq!(session.markdown(), NOTE);
        assert_eq!(Session::new("- alone <!-- folded -->\n").markdown(), "- alone\n");
        // In code, they are only words.
        const CODE: &str = "```\nx <!-- folded -->\n```\n";
        assert_eq!(Session::new(CODE).markdown(), CODE);
    }

    #[test]
    fn a_session_focuses_where_a_page_is_spoken_of_or_words_are_said() {
        const NOTE: &str = "# Day\n\n- standup\n- met with [[Ada Lovelace|Ada]] about\n  - the engine\n  - and [[Babbage]]\n- later #ada\n";
        let (mut session, view) = outline(NOTE);
        assert!(session.focus_on_links(&["Ada Lovelace".into()]));
        assert_eq!((session.focus_title().as_deref(), session.text()), (Some("met with [[Ada Lovelace|Ada]] about"), "the engine\nand \u{FFFC}"));
        assert_eq!(session.focus(), None, "nothing is named for it");
        assert_eq!(session.markdown(), NOTE, "and nothing in the note changes");
        // A mention in a row with nothing under it: the row it is under — a
        // subtree, never a row alone.
        assert!(session.focus_on_links(&["babbage".into()]) && session.focus_title().as_deref() == Some("met with [[Ada Lovelace|Ada]] about"));
        // A tag is a mention too — at the top, under nothing, it is the whole
        // note; as is a page not spoken of.
        assert!(!session.focus_on_links(&["Ada".into()]) && session.text() == view);
        assert!(!session.focus_on_links(&["Nobody".into()]) && session.text() == view);
        // Words: the smallest subtree holding every place they are said.
        assert!(session.focus_on_words(&["ENGINE".into(), "babbage".into()]));
        assert_eq!(session.focus_title().as_deref(), Some("met with [[Ada Lovelace|Ada]] about"));
        assert!(session.focus_on_words(&["engine".into()]) && session.focus_title().as_deref() == Some("met with [[Ada Lovelace|Ada]] about"));
        // A day linked in a row of its own at the top: the whole note.
        let (mut session, view) = outline("# Cos\n\n- [[2026-11-12]]\n- What are you up to\n- Kitchen\n  - don't make your own\n");
        assert!(!session.focus_on_links(&["2026-11-12".into()]) && session.text() == view);
        // Said in two places with nothing over both: the whole note.
        assert!(!session.focus_on_words(&["standup".into(), "later".into()]) && session.text() == view);
    }

    #[test]
    fn a_session_focused_on_a_place_shows_and_edits_the_row_with_what_is_under_it() {
        const NOTE: &str = "# Day\n\n- one\n\n- met [[Ada]] about\n  - the engine\n- three\n";
        let (mut session, view) = outline(NOTE);
        // The row a link to Ada is in, by the path the note's own references give — the index's:
        // the row itself shown, and what is under it.
        let place = |source: &str| crate::Note::parse(source).references().links.into_iter().find(|link| link.target == "Ada").unwrap().block;
        assert_eq!(place(NOTE), [2], "counted with the title heading");
        assert!(!session.focus_on_row(&[0]), "the title is no place");
        assert!(session.focus_on_row(&place(NOTE)));
        assert_eq!(session.text(), "met \u{FFFC} about\nthe engine");
        assert_eq!(session.layout().lines[0].depth, 1, "the row at the margin");
        assert_eq!(session.focus_trail(), Vec::<String>::new());
        assert_eq!(session.focus(), None, "nothing is named for it");
        assert_eq!(session.markdown(), NOTE, "and nothing in the note changes: the blank line over it kept");
        // Written in — the row itself, and a row after it — it is the note that is written in, there.
        let mut view_now = session.text().to_owned();
        let end = view_now.len();
        shown(&mut view_now, &session.replace(end..end, "!"));
        shown(&mut view_now, &session.perform(end + 1..end + 1, Command::Newline).unwrap());
        shown(&mut view_now, &session.perform(end + 2..end + 2, Command::Outdent).unwrap());
        let end = view_now.len();
        shown(&mut view_now, &session.replace(end..end, "after"));
        shown(&mut view_now, &session.replace(0..0, "I "));
        assert_eq!(session.markdown(), "# Day\n\n- one\n\n- I met [[Ada]] about\n  - the engine!\n- after\n- three\n");
        assert!(session.set_focus(None));
        assert_eq!(session.text(), view.replace("met", "I met").replace("the engine", "the engine!\nafter"));

        // A row under another: its way down shown over it; a paragraph at the top stays one.
        let (mut session, _) = outline("prose [[Ada]]\n\n- a\n  - b [[Ada]]\n");
        assert_eq!(place("- a\n  - b [[Ada]]\n"), [0, 0]);
        assert!(session.focus_on_row(&[1, 0]));
        assert_eq!((session.text(), session.focus_trail()), ("b \u{FFFC}", vec!["a".to_owned()]));
        assert!(session.focus_on_row(&[0]) && session.text() == "prose \u{FFFC}");
        assert_eq!(session.markdown(), "prose [[Ada]]\n\n- a\n  - b [[Ada]]\n");
        assert!(!session.focus_on_row(&[7]) && session.focus_trail().is_empty());
    }

    #[test]
    fn a_session_focused_on_a_row_shows_and_edits_only_what_is_under_it() {
        const NOTE: &str = "# Plan\n\n- one\n- two **bold**\n  - under two\n    - deep\n      - deeper\n  - also under\n- three\n";
        let (mut session, view) = outline(NOTE);
        // A row is focused on by its name, which it is given when asked for — and keeps.
        let deep = session.anchor_row(row(&session, "deep")).unwrap();
        assert_eq!(session.anchor_row(row(&session, "deep")).as_deref(), Some(deep.as_str()));
        assert_eq!(session.text(), view, "a name is no part of a row's words");
        let named = NOTE.replace("- deep\n", &format!("- deep <!-- ^{deep} -->\n"));
        assert_eq!(session.markdown(), named);
        assert!(!session.set_focus(Some("nosuch")) && session.focus().is_none() && session.text() == view);

        assert!(session.set_focus(Some(&deep)));
        assert_eq!((session.focus().as_deref(), session.focus_title().as_deref()), (Some(deep.as_str()), Some("deep")));
        assert_eq!(session.focus_trail(), ["two bold", "under two"]);
        assert_eq!(session.text(), "deeper");
        assert_eq!(session.layout().lines[0].depth, 1, "what is under it starts at the margin");
        assert_eq!(session.markdown(), named, "and the file is the whole note's");
        // Written in, it is the note that is written in: there, and nowhere else.
        let mut view = session.text().to_owned();
        let end = view.len();
        shown(&mut view, &session.replace(end..end, "!"));
        shown(&mut view, &session.perform(end + 1..end + 1, Command::Newline).unwrap());
        let end = view.len();
        shown(&mut view, &session.replace(end..end, "new"));
        assert_eq!(view, "deeper!\nnew");
        session.set_focus_title("deep,  renamed\n");
        let written = named.replace("- deep <", "- deep, renamed <").replace("      - deeper\n", "      - deeper!\n      - new\n");
        assert_eq!(session.markdown(), written);
        // Read again, focused again: by the name, whatever was written around it.
        let mut again = Session::new(&written.replace("- one\n", "- zero\n- one\n  - under one\n"));
        assert!(again.set_focus(Some(&deep)));
        assert_eq!(again.text(), "deeper!\nnew");

        // Out a level: the row over it, named now; and from the outermost, the whole note.
        let over = session.focus_out(1).unwrap();
        assert!(session.focus_out(3).is_none() && session.focus_out(0).is_none());
        assert!(session.set_focus(Some(&over)));
        assert_eq!((session.focus_title().as_deref(), session.text()), (Some("under two"), "deep, renamed\ndeeper!\nnew"));
        let top = session.focus_out(1).unwrap();
        assert!(session.set_focus(Some(&top)) && session.focus_trail().is_empty() && session.focus_out(1).is_none());
        assert!(session.set_focus(None) && session.focus().is_none());
        assert_eq!(session.text(), "one\ntwo bold\nunder two\ndeep, renamed\ndeeper!\nnew\nalso under\nthree");
        assert_eq!(session.markdown().matches("<!-- ^").count(), 3);

        // A row with nothing under it is given a row to write in, which is no part of the note until it is.
        let (mut session, _) = outline("- alone\n- [ ] other\n");
        let alone = session.anchor_row(0).unwrap();
        let marked = format!("- alone <!-- ^{alone} -->\n- [ ] other\n");
        assert!(session.set_focus(Some(&alone)));
        assert_eq!((session.text(), session.markdown()), ("", marked.clone()));
        session.replace(0..0, "child");
        assert_eq!(session.markdown(), marked.replace("-->\n", "-->\n  - child\n"));
        // Folded and named both, a row is marked as both; a copy of a named row has no name; a paragraph's row is named as any.
        let (mut session, mut view) = outline(&format!("- a <!-- ^x1 --> {FOLDED}\n  - b\n\nprose <!-- ^p1 -->\n"));
        assert_eq!((session.text(), session.folded_rows().len()), ("a\nprose", 1));
        assert_eq!(session.anchor_row(1).as_deref(), Some("p1"));
        on(&mut session, &mut view, &["a"], 0, Command::DuplicateRows).unwrap();
        assert_eq!(session.markdown().matches("^x1").count(), 1);
    }

    /// The note's file, but for the marks of its folded rows.
    fn unmarked(session: &Session) -> String {
        session.markdown().replace(" <!-- folded -->", "")
    }

    fn outline(source: &str) -> (Session, String) {
        let session = Session::new(source);
        let view = session.text().to_owned();
        (session, view)
    }

    /// Types at the end of the view's line that starts with `line`.
    fn at_end_of(view: &str, line: &str) -> usize {
        let start = view.find(line).unwrap_or_else(|| panic!("no line {line:?} in {view:?}"));
        start + view[start..].find('\n').unwrap_or(view.len() - start)
    }

    #[test]
    fn a_first_line_is_taken_to_be_the_title() {
        let mut session = Session::new("- Plans for *spring*\n  - seeds\n  - beds\n- later\n");
        assert_eq!(session.first_line().as_deref(), Some("Plans for spring"));
        assert_eq!(session.take_first_line().as_deref(), Some("Plans for spring"));
        assert_eq!(session.text(), "seeds\nbeds\nlater");
        session.set_title("Plans for spring");
        assert_eq!(session.markdown(), "# Plans for spring\n\n- seeds\n- beds\n- later\n");

        // A line that goes on keeps what it went on to say; a heading gives its words.
        let mut text = Session::new("# A title typed\n\nAnd the rest.\n");
        // Read as its title already: nothing left to take but the rest.
        assert_eq!(text.heading().as_deref(), Some("A title typed"));
        let mut plain = Session::new("First words\nsecond line\n\nmore\n");
        assert_eq!(plain.take_first_line().as_deref(), Some("First words"));
        assert_eq!(plain.markdown(), "second line\n\nmore\n");
        // Code and pictures title nothing.
        assert_eq!(Session::new("```\ncode\n```\n").take_first_line(), None);
        assert_eq!(Session::new("![](a.png)\n").take_first_line(), None);
        assert_eq!(text.take_first_line().as_deref(), Some("And the rest."));
    }

    #[test]
    fn arrows_are_made_as_they_are_typed() {
        {
            let mut session = Session::new("");
            let mut caret = 0;
            for typed in "a -> b <- c, `x -> y`, <!-- no -->".chars() {
                caret = session.replace(caret..caret, &typed.to_string()).selection.end;
            }
            assert_eq!(session.text(), "a → b ← c, `x -> y`, <!-- no -->");
        }
        // What is pasted is left as it is.
        let mut session = Session::new("");
        session.replace(0..0, "a -> b");
        assert_eq!(session.text(), "a -> b");
    }

    #[test]
    fn a_heading_after_blank_lines_is_still_the_title() {
        let source = "---\nicon: link\n---\n\n# Cerebras on X\n\n- URL: <https://example.com>\n";
        let mut session = Session::new(source);
        assert_eq!(session.heading().as_deref(), Some("Cerebras on X"));
        assert_eq!(session.text(), "URL: https://example.com");
        assert_eq!(session.markdown(), source);
        session.set_title("Cerebras");
        assert_eq!(session.markdown(), "---\nicon: link\n---\n\n# Cerebras\n\n- URL: <https://example.com>\n");
    }

    #[test]
    fn a_note_opens_and_closes_as_it_was_in_either_mode() {
        let session = Session::new(NOTE);
        assert_eq!(session.markdown(), NOTE);
        assert_eq!(session.heading().as_deref(), Some("Project Atlas"));
        assert_eq!(Session::new("").text(), "");
        assert_eq!(Session::new("").markdown(), "");
        assert_eq!(Session::new("- a day\n").heading(), None);
    }

    #[test]
    fn an_outline_shows_a_row_a_block_and_only_its_words() {
        let session = Session::new(NOTE);
        assert_eq!(session.text(), "A paragraph\u{2028}of two lines.\nNext\nBook a room\nask \u{FFFC}\nSend invites\nFirst\ntag: Person");
        let layout = session.layout();
        let lines: Vec<_> = layout.lines.iter().map(|line| (&session.text()[line.range.clone()], line.kind.clone(), line.depth)).collect();
        use LineKind::*;
        assert_eq!(lines[1], ("Next", Heading(2), 1));
        assert_eq!(lines[2], ("Book a room", Item { ordered: None, task: None, bullet: '*' }, 1));
        assert_eq!(lines[3], ("ask \u{FFFC}", Item { ordered: None, task: None, bullet: '*' }, 2));
        assert_eq!(lines[4], ("Send invites", Item { ordered: None, task: Some(false), bullet: '+' }, 1));
        assert_eq!(lines[5], ("First", Item { ordered: Some(1), task: None, bullet: '.' }, 1));
        assert_eq!(lines[6].1, Code);
        // A link in a row is a run of the view's text.
        assert!(layout.runs.iter().any(|run| matches!(&run.kind, crate::editor::RunKind::PageLink { target, .. } if target == "Grace")));
    }

    #[test]
    fn typing_in_a_row_changes_that_block_and_no_other_byte() {
        let (mut session, mut view) = outline(NOTE);
        let at = at_end_of(&view, "Book a room");
        let change = session.replace(at..at, " today");
        shown(&mut view, &change);
        assert_eq!(view, session.text());
        assert_eq!(change.selection, at + 6..at + 6);
        assert_eq!(session.markdown(), NOTE.replace("*   Book a room", "*   Book a room today"));
        // Deleting within the row.
        let change = session.replace(at..at + 6, "");
        shown(&mut view, &change);
        assert_eq!((view.as_str(), session.markdown().as_str()), (session.text(), NOTE));
    }

    #[test]
    fn return_splits_a_row_into_two_of_its_sort() {
        let (mut session, mut view) = outline("- one\n- two\n  - under two\n+ [x] done\n");
        let at = at_end_of(&view, "one");
        let change = session.perform(at..at, Command::Newline).unwrap();
        shown(&mut view, &change);
        assert_eq!(view, "one\n\ntwo\nunder two\ndone");
        assert_eq!(change.selection, 4..4);
        assert_eq!(session.markdown(), "- one\n- \n- two\n  - under two\n+ [x] done\n");
        // Typed into, then Return in the middle of a word.
        let change = session.replace(4..4, "new");
        shown(&mut view, &change);
        let change = session.perform(5..5, Command::Newline).unwrap();
        shown(&mut view, &change);
        assert_eq!(session.markdown(), "- one\n- n\n- ew\n- two\n  - under two\n+ [x] done\n");
        // At the end of a row with rows under it: the new row is the first of them.
        let at = at_end_of(&view, "two");
        let change = session.perform(at..at, Command::Newline).unwrap();
        shown(&mut view, &change);
        // (Markdown wants a blank line before an empty item that opens a list inside another.)
        assert_eq!(session.markdown(), "- one\n- n\n- ew\n- two\n\n  - \n  - under two\n+ [x] done\n");
        // After a done task, an open one.
        let at = view.len();
        session.perform(at..at, Command::Newline).unwrap();
        let last = session.layout().lines.last().unwrap().kind.clone();
        assert_eq!(last, LineKind::Item { ordered: None, task: Some(false), bullet: '+' }, "{:?}", session.markdown());
        // A line break typed or pasted is the same thing.
        let (mut pasted, _) = outline("- one\n");
        pasted.replace(3..3, "\ntwo\nthree");
        assert_eq!(pasted.markdown(), "- one\n- two\n- three\n");
    }

    #[test]
    fn return_on_an_empty_row_makes_a_new_row_or_a_typed_one_plain() {
        // A plain empty row, however deep: a new row after it, at its level — as Bike 2, never out a level.
        let (mut session, _) = outline("- one\n\n  - \n");
        assert_eq!(session.text(), "one\n");
        let at = session.text().len();
        session.perform(at..at, Command::Newline).unwrap();
        assert_eq!(session.text(), "one\n\n");
        assert_eq!(session.layout().lines[2].depth, 2);
        // An empty task, numbered row or quote: plain, where it is.
        let (mut task, _) = outline("- one\n  - [ ] t\n");
        let at = task.text().len();
        task.replace(at - 1..at, "");
        let at = task.text().len();
        task.perform(at..at, Command::Newline).unwrap();
        assert_eq!(task.text(), "one\n");
        assert_eq!(task.layout().lines[1].kind, LineKind::Item { ordered: None, task: None, bullet: '-' });
        // A row with words in it is split, however deep.
        let (mut deep, _) = outline("- one\n  - two\n");
        deep.perform(7..7, Command::Newline).unwrap();
        assert_eq!(deep.markdown(), "- one\n  - two\n  - \n");
    }

    #[test]
    fn a_top_level_rows_mark_goes_by_delete_or_return_into_prose() {
        // Delete at the start of a top-level row: a paragraph. Again: joined to the row before.
        let (mut session, view) = outline("- one\n- two\n");
        let at = view.find("two").unwrap();
        session.perform(at..at, Command::DeleteBackward).unwrap();
        assert_eq!(session.markdown(), "- one\n\ntwo\n");
        session.perform(at..at, Command::DeleteBackward).unwrap();
        assert_eq!(session.markdown(), "- onetwo\n");
        // Under a row, or with rows under it, Delete joins as before.
        let (mut under, view) = outline("- one\n  - two\n");
        let at = view.find("two").unwrap();
        under.perform(at..at, Command::DeleteBackward).unwrap();
        assert_eq!(under.markdown(), "- onetwo\n");
        // Return on an empty top-level row: out of the list, a paragraph; on, paragraphs.
        let (mut list, _) = outline("- one\n");
        let end = list.text().len();
        list.perform(end..end, Command::Newline).unwrap();
        list.perform(end + 1..end + 1, Command::Newline).unwrap();
        list.replace(end + 1..end + 1, "Prose.");
        let end = list.text().len();
        list.perform(end..end, Command::Newline).unwrap();
        list.replace(end + 1..end + 1, "More.");
        assert_eq!(list.markdown(), "- one\n\nProse.\n\nMore.\n");
        assert!(list.reads_as_prose());
        // Under a row, an empty row stays a row: Return makes the next.
        let (mut deep, _) = outline("- one\n  - two\n");
        let end = deep.text().len();
        deep.perform(end..end, Command::Newline).unwrap();
        deep.perform(end + 1..end + 1, Command::Newline).unwrap();
        deep.replace(end + 2..end + 2, "three");
        assert_eq!(deep.markdown(), "- one\n  - two\n  - \n  - three\n");
    }

    #[test]
    fn delete_at_a_rows_start_unmakes_it_then_joins_it_to_the_row_before() {
        let (mut session, mut view) = outline("- one\n+ [ ] two\n  - under two\n");
        let at = view.find("two").unwrap();
        // First its checkbox…
        let change = session.perform(at..at, Command::DeleteBackward).unwrap();
        shown(&mut view, &change);
        assert_eq!(session.markdown(), "- one\n- two\n  - under two\n");
        // …then it joins the row before, its own rows kept under that one.
        let change = session.perform(at..at, Command::DeleteBackward).unwrap();
        shown(&mut view, &change);
        assert_eq!((view.as_str(), change.selection.clone()), ("onetwo\nunder two", 3..3));
        assert_eq!(session.markdown(), "- onetwo\n  - under two\n");
        // Inside a row, and at the very start, it is the view's own to do.
        assert_eq!(session.perform(2..2, Command::DeleteBackward), None);
        assert_eq!(session.perform(0..0, Command::DeleteBackward), None);
        // A selection across rows, deleted, joins what is left of them.
        let (mut across, _) = outline("- alpha\n- beta\n- gamma\n");
        across.replace(3..13, "");
        assert_eq!(across.markdown(), "- alpmma\n");
    }

    #[test]
    fn rows_are_indented_moved_and_removed_as_blocks_of_the_tree() {
        let (mut session, mut view) = outline("- one\n- two\n  - under two\n- three\n");
        let at = view.find("two").unwrap() + 1;
        let change = session.perform(at..at, Command::Indent).unwrap();
        shown(&mut view, &change);
        assert_eq!(session.markdown(), "- one\n  - two\n    - under two\n- three\n");
        assert_eq!((view.as_str(), change.selection.clone()), (session.text(), at..at));
        session.perform(at..at, Command::Outdent).unwrap();
        assert_eq!(session.markdown(), "- one\n- two\n  - under two\n- three\n");
        // Up, with what is under it; the caret stays in its word.
        let change = session.perform(at..at, Command::MoveUp).unwrap();
        assert_eq!(session.markdown(), "- two\n  - under two\n- one\n- three\n");
        assert_eq!(&session.text()[change.selection.start - 1..change.selection.start + 2], "two");
        let at = change.selection.start;
        session.perform(at..at, Command::MoveDown).unwrap();
        session.perform(session.text().find("two").unwrap()..session.text().find("two").unwrap(), Command::MoveDown).unwrap();
        assert_eq!(session.markdown(), "- one\n- three\n- two\n  - under two\n");
        // The first has nothing to go under, nor above.
        assert_eq!(session.perform(0..0, Command::Indent), None);
        assert_eq!(session.perform(0..0, Command::MoveUp), None);
        // Two rows at once.
        let both = 0..session.text().find("three").unwrap() + 2;
        session.perform(both.clone(), Command::DuplicateRows).unwrap();
        assert_eq!(session.markdown(), "- one\n- one\n- three\n- three\n- two\n  - under two\n");
        session.perform(0..0, Command::DeleteRows).unwrap();
        assert_eq!(session.markdown(), "- one\n- three\n- three\n- two\n  - under two\n");
    }

    #[test]
    fn delete_or_undo_straight_after_a_typed_kind_gives_the_typing_back() {
        let typed = |session: &mut Session| {
            session.replace(0..0, "#");
            session.replace(1..1, " ")
        };
        let (mut session, _) = outline("- words\n");
        typed(&mut session);
        assert_eq!(session.markdown(), "# words\n");
        let change = session.perform(0..0, Command::DeleteBackward).unwrap();
        assert_eq!((session.text(), change.selection), ("# words", 2..2));
        // Written so that it reads as words, not a heading in the list.
        assert_eq!(session.markdown(), "- \\# words\n");
        let (mut session, _) = outline("- words\n");
        typed(&mut session);
        let change = session.undo().unwrap();
        assert_eq!((session.text(), change.selection), ("# words", 2..2));
        // Once typing goes on, Delete at the start is Delete again: the kind goes, not the words.
        let (mut session, _) = outline("- words\n");
        typed(&mut session);
        session.replace(0..0, "x");
        session.replace(0..1, "");
        session.perform(0..0, Command::DeleteBackward).unwrap();
        assert_eq!(session.text(), "words");
        assert_eq!(session.layout().lines[0].kind, LineKind::Paragraph);
    }

    #[test]
    fn a_marker_typed_at_a_rows_start_makes_the_row_that_kind() {
        let typed = |source: &str, marker: &str| {
            let (mut session, mut view) = outline(source);
            let mut at = 0;
            for c in marker.chars().chain([' ']) {
                let change = session.replace(at..at, &c.to_string());
                shown(&mut view, &change);
                at = change.selection.end;
            }
            assert_eq!(view, session.text());
            session.markdown()
        };
        // `- ` and `* `: a bulleted row — Bike's unordered — written `*`; a `-` row is a body row.
        assert_eq!(typed("plain\n", "-"), "* plain\n");
        assert_eq!(typed("- item\n", "-"), "* item\n");
        assert_eq!(typed("- item\n", "*"), "* item\n");
        assert_eq!(typed("plain\n", "##"), "## plain\n");
        assert_eq!(typed("plain\n", ">"), "> plain\n");
        assert_eq!(typed("plain\n", "1."), "1. plain\n");
        assert_eq!(typed("- item\n", "[]"), "- [ ] item\n");
        assert_eq!(typed("- item\n", "+"), "- [ ] item\n");
        assert_eq!(typed("- item\n", "[x]"), "- [x] item\n");
        // In a row that is already something, and inside a line, it is only typed.
        assert_eq!(typed("## Title\n", "-"), "## - Title\n");
        let (mut session, _) = outline("- ab\n");
        session.replace(1..1, " -");
        session.replace(3..3, " ");
        assert_eq!(session.markdown(), "- a - b\n");
    }

    #[test]
    fn commands_turn_rows_into_other_kinds_of_row() {
        let (mut session, _) = outline("plain\n- item\n");
        session.perform(0..0, Command::CycleChecklist).unwrap();
        assert_eq!(session.markdown(), "- [ ] plain\n- item\n");
        session.perform(0..0, Command::CycleChecklist).unwrap();
        session.perform(0..0, Command::CycleChecklist).unwrap();
        assert_eq!(session.markdown(), "- plain\n- item\n");
        session.perform(0..0, Command::ToggleTask).unwrap();
        assert_eq!(session.markdown(), "- [ ] plain\n- item\n");
        session.perform(0..0, Command::ToggleCheckbox).unwrap();
        assert_eq!(session.markdown(), "- [x] plain\n- item\n");
        session.perform(0..0, Command::ToggleTask).unwrap();
        assert_eq!(session.markdown(), "- plain\n- item\n", "a box off again, done or not");
        session.perform(0..0, Command::ToggleTask).unwrap();
        // Both rows at once.
        session.perform(0..session.text().len(), Command::Heading(2)).unwrap();
        assert_eq!(session.markdown(), "## plain\n## item\n");
        session.perform(0..0, Command::Heading(2)).unwrap();
        assert_eq!(session.markdown(), "plain\n## item\n");
        // Words emboldened within their row.
        let change = session.perform(0..5, Command::Toggle(Style::Strong)).unwrap();
        assert_eq!((session.markdown().as_str(), change.selection), ("**plain**\n## item\n", 0..5));
    }

    #[test]
    fn return_after_a_fence_makes_the_row_a_code_block() {
        let (mut session, mut view) = outline("- one\n- two\n");
        let end = view.len();
        shown(&mut view, &session.replace(end..end, "\n"));
        let end = view.len();
        shown(&mut view, &session.replace(end..end, "```rust"));
        let end = view.len();
        let change = session.perform(end..end, Command::Newline).unwrap();
        shown(&mut view, &change);
        // The row is code, and shows none of its fences: only the code, none yet.
        assert_eq!(view, "one\ntwo\n");
        let caret = change.selection.start;
        assert_eq!(caret, view.len());
        shown(&mut view, &session.replace(caret..caret, "let x = 1;"));
        assert_eq!(session.markdown(), "- one\n- two\n```rust\nlet x = 1;\n```\n");
        assert_eq!(session.layout().lines.last().map(|line| line.kind.clone()), Some(LineKind::Code));
        // A fence with words after it on its line is only words.
        let (mut session, view) = outline("- ``` and `more`\n");
        assert!(!session.perform(view.len()..view.len(), Command::Newline).is_some_and(|_| session.markdown().contains("```\n")));
    }

    #[test]
    fn a_link_shown_as_its_card_is_marked_so_in_the_note() {
        const NOTE: &str = "- [A page](https://a.example) <!-- card -->\n- plain\n";
        let (mut session, view) = outline(NOTE);
        // The mark is no part of the row's words, and the note is written as it was read.
        assert_eq!(view, "A page\nplain");
        assert_eq!(session.row_cards(), [true, false]);
        assert_eq!(session.markdown(), NOTE);
        // Toggled: written without the mark, and back.
        session.perform_on(&[0], 0..0, Command::ToggleCard).unwrap();
        assert_eq!((session.markdown().as_str(), session.row_cards()), ("- [A page](https://a.example)\n- plain\n", vec![false, false]));
        session.perform_on(&[0, 1], 0..0, Command::ToggleCard).unwrap();
        assert_eq!(session.markdown(), "- [A page](https://a.example) <!-- card -->\n- plain <!-- card -->\n");
        session.undo().unwrap();
        assert_eq!(session.markdown(), "- [A page](https://a.example)\n- plain\n");
        // Beside a name and a fold, each read back as itself.
        const BOTH: &str = "- [A](https://a.example) <!-- ^k3f9 --> <!-- card --> <!-- folded -->\n  - under\n";
        let (session, _) = outline(BOTH);
        assert_eq!((session.row_cards(), session.markdown()), (vec![true], BOTH.to_owned()));
    }

    #[test]
    fn return_on_a_code_blocks_last_line_leaves_it() {
        let (mut session, mut view) = outline("- one\n");
        let end = view.len();
        shown(&mut view, &session.replace(end..end, "\n```"));
        let end = view.len();
        let change = session.perform(end..end, Command::Newline).unwrap();
        shown(&mut view, &change);
        let caret = change.selection.start;
        shown(&mut view, &session.replace(caret..caret, "foobar"));
        // A line break in the code, then Return on that empty last line: out.
        let at = caret + "foobar".len();
        let change = session.perform(at..at, Command::Newline).unwrap();
        shown(&mut view, &change);
        let change = session.perform(change.selection.clone(), Command::Newline).unwrap();
        shown(&mut view, &change);
        shown(&mut view, &session.replace(change.selection.clone(), "after"));
        assert_eq!(session.markdown(), "- one\n```\nfoobar\n```\n- after\n");
        // Return at the end of a line with code on it is a line of the code.
        let at = view.find("after").unwrap() - 1;
        let change = session.perform(at..at, Command::Newline).unwrap();
        shown(&mut view, &change);
        assert_eq!(session.markdown(), "- one\n```\nfoobar\n\n```\n- after\n");
        assert_eq!(view, session.text());
    }

    #[test]
    fn delete_at_an_empty_code_blocks_start_makes_it_its_fence_again() {
        let (mut session, mut view) = outline("- one\n");
        let end = view.len();
        shown(&mut view, &session.replace(end..end, "\n```rust"));
        let end = view.len();
        shown(&mut view, &session.perform(end..end, Command::Newline).unwrap());
        // The empty code row, at the end: Delete at its start.
        let start = view.len();
        let change = session.perform(start..start, Command::DeleteBackward).unwrap();
        shown(&mut view, &change);
        assert_eq!(session.markdown(), "- one\n- ```rust\n");
        assert_eq!(change.selection, view.len()..view.len());
    }

    #[test]
    fn a_row_after_a_quote_goes_in_under_it() {
        let (mut session, mut view) = outline("- note\n  > a long quote\n  - not sure I agree\n");
        let at = view.find("not sure").unwrap();
        let change = session.perform(at..at, Command::Indent).unwrap();
        shown(&mut view, &change);
        assert_eq!(view, session.text());
        assert_eq!(session.markdown(), "- note\n  - > a long quote\n    - not sure I agree\n");
        // And out again: the quote is a quote.
        let at = view.find("not sure").unwrap();
        session.perform(at..at, Command::Outdent).unwrap();
        assert!(session.markdown().contains("> a long quote"), "{}", session.markdown());
    }

    #[test]
    fn code_is_one_row_and_a_line_break_in_it_stays_in_it() {
        let (mut session, mut view) = outline("- before\n\n```\nlet x = 1;\n```\n");
        let at = view.find("let x = 1;").unwrap() + "let x = 1;".len();
        let change = session.perform(at..at, Command::Newline).unwrap();
        shown(&mut view, &change);
        let change = session.replace(change.selection.clone(), "let y = 2;");
        shown(&mut view, &change);
        assert_eq!(view, session.text());
        assert_eq!(session.markdown(), "- before\n\n```\nlet x = 1;\nlet y = 2;\n```\n");
    }

    #[test]
    fn the_first_words_in_an_empty_note_make_its_first_row() {
        let (mut session, mut view) = outline("---\ntags: [a]\n---\n# Title\n\n");
        let change = session.replace(0..0, "hello");
        shown(&mut view, &change);
        assert_eq!((view.as_str(), change.selection), ("hello", 5..5));
        assert_eq!(session.markdown(), "---\ntags: [a]\n---\n# Title\n\n- hello\n");
    }

    #[test]
    fn a_title_and_fields_are_the_notes_own() {
        let mut session = Session::new("- no title yet\n");
        session.set_title("  Atlas ");
        session.frontmatter_mut().set("pinned", "true");
        assert_eq!(session.markdown(), "---\npinned: true\n---\n# Atlas\n\n- no title yet\n");
        session.set_title("Atlas Reborn");
        session.frontmatter_mut().remove("pinned");
        session.drop_empty_frontmatter();
        assert_eq!(session.markdown(), "# Atlas Reborn\n\n- no title yet\n");
        assert_eq!(session.heading().as_deref(), Some("Atlas Reborn"));
    }

    #[test]
    fn the_least_change_is_what_a_view_is_asked_to_make() {
        assert_eq!(difference("one\ntwo", "one\nnew\ntwo"), (4..4, "new\n".into()));
        assert_eq!(difference("café au lait", "café noir"), (6..13, "noir".into()));
        assert_eq!(difference("same", "same"), (4..4, String::new()));
        assert_eq!(difference("", "all new"), (0..0, "all new".into()));
        assert_eq!(difference("é", "è"), (0..2, "è".into()));
    }

    #[test]
    fn undo_puts_the_tree_back_structure_and_all() {
        let (mut session, mut view) = outline("- one\n- two\n");
        // Indenting moves no word of the view, and is undone all the same.
        let change = session.perform(5..5, Command::Indent).unwrap();
        shown(&mut view, &change);
        assert_eq!(session.markdown(), "- one\n  - two\n");
        let change = session.undo().unwrap();
        shown(&mut view, &change);
        assert_eq!((session.markdown().as_str(), change.selection), ("- one\n- two\n", 5..5));
        let change = session.redo().unwrap();
        shown(&mut view, &change);
        assert_eq!(session.markdown(), "- one\n  - two\n");
        // A word typed is one change; the space before the next begins another.
        for (at, c) in "new".chars().enumerate() {
            let change = session.replace(3 + at..3 + at, &c.to_string());
            shown(&mut view, &change);
        }
        session.replace(6..6, " ");
        session.replace(7..7, "x");
        assert_eq!(session.text(), "onenew x\ntwo");
        session.undo();
        session.undo();
        assert_eq!(session.text(), "onenew\ntwo");
        session.undo();
        assert_eq!(session.text(), "one\ntwo");
        assert!(session.can_redo());
        // A command that does nothing leaves nothing to undo; a new change forgets what was undone.
        assert_eq!(session.perform(0..0, Command::Indent), None);
        session.replace(0..0, "z");
        assert!(!session.can_redo());
        while session.undo().is_some() {}
        assert_eq!(session.markdown(), "- one\n- two\n");
    }
    const TREE: &str = "- one\n- two\n  - under two\n    - deep\n  - also under\n- three\n";

    /// The index of the row shown that starts with these words.
    fn row(session: &Session, words: &str) -> usize {
        session.text().split('\n').position(|line| line.starts_with(words)).unwrap_or_else(|| panic!("no row {words:?} in {:?}", session.text()))
    }

    /// Does a command to the rows that start with these words, the caret where it is.
    fn on(session: &mut Session, view: &mut String, rows: &[&str], caret: usize, command: Command) -> Option<Change> {
        let rows: Vec<usize> = rows.iter().map(|words| row(session, words)).collect();
        let change = session.perform_on(&rows, caret..caret, command)?;
        shown(view, &change);
        assert_eq!(view, session.text());
        Some(change)
    }

    #[test]
    fn a_folded_row_counts_the_tasks_hidden_under_it() {
        let (session, _) = outline("- list <!-- folded -->\n    - [x] a\n    - [ ] b\n        - [x] c\n    - note\n- open\n    - [ ] d\n");
        assert_eq!(session.row_hidden_tasks(), [(2, 3), (0, 0), (0, 0)], "only a folded row counts, and all the way down");
    }

    #[test]
    fn a_folded_row_shows_none_of_what_is_under_it() {
        let (mut session, mut view) = outline(TREE);
        // The caret is under the row folded: it goes to that row.
        let caret = view.find("deep").unwrap() + 2;
        let change = on(&mut session, &mut view, &["two"], caret, Command::Fold).unwrap();
        assert_eq!(view, "one\ntwo\nthree");
        assert_eq!(change.selection, 4..4);
        assert_eq!(session.markdown(), TREE.replace("- two\n", "- two <!-- folded -->\n"), "a fold is the note's to remember");
        assert_eq!(session.row_folds(), [(false, false), (true, true), (false, false)]);
        assert_eq!(session.folded_rows(), [FoldedRow { index: 1, text: "two".into() }]);
        let info = session.row_info(1).unwrap();
        assert_eq!((info.folded, info.hidden, info.shown, info.has_children, info.can_move_up, info.can_move_down), (true, 3, 0, true, true, true));
        // A row with nothing under it does not fold; a fold is undone as any change is.
        assert_eq!(session.perform(0..0, Command::Fold), None);
        shown(&mut view, &session.undo().unwrap());
        assert_eq!((view.as_str(), session.folded_rows().len()), ("one\ntwo\nunder two\ndeep\nalso under\nthree", 0));
        shown(&mut view, &session.redo().unwrap());
        assert_eq!(view, "one\ntwo\nthree");
        // Unfolded by the same command given again, or by its own.
        on(&mut session, &mut view, &["two"], 0, Command::ToggleFold).unwrap();
        assert_eq!(view, "one\ntwo\nunder two\ndeep\nalso under\nthree");
        assert_eq!(session.perform(4..4, Command::Unfold), None);
    }

    #[test]
    fn rows_fold_completely_and_all_at_once() {
        let (mut session, mut view) = outline(TREE);
        let info = session.row_info(1).unwrap();
        assert!(info.open_inside && !info.folds_inside && info.shown == 3);
        on(&mut session, &mut view, &["two"], 0, Command::FoldCompletely).unwrap();
        assert_eq!(view, "one\ntwo\nthree");
        // Unfolded, the row under it that was folded with it still is.
        on(&mut session, &mut view, &["two"], 0, Command::Unfold).unwrap();
        assert_eq!(view, "one\ntwo\nunder two\nalso under\nthree");
        assert!(session.row_info(1).unwrap().folds_inside);
        on(&mut session, &mut view, &["two"], 0, Command::UnfoldCompletely).unwrap();
        assert_eq!(view, "one\ntwo\nunder two\ndeep\nalso under\nthree");
        shown(&mut view, &session.perform(0..0, Command::FoldAll).unwrap());
        assert_eq!((view.as_str(), session.folded_rows().len()), ("one\ntwo\nthree", 2));
        shown(&mut view, &session.perform(0..0, Command::UnfoldAll).unwrap());
        assert_eq!(view, "one\ntwo\nunder two\ndeep\nalso under\nthree");
        assert_eq!(session.perform(0..0, Command::UnfoldAll), None);
    }

    #[test]
    fn folds_are_kept_by_place_and_words_and_found_again() {
        let (mut session, _) = outline(TREE);
        assert!(session.set_folded_rows(&[FoldedRow { index: 1, text: "two".into() }]));
        assert_eq!(session.text(), "one\ntwo\nthree");
        // The same again changes nothing.
        assert!(!session.set_folded_rows(&[FoldedRow { index: 1, text: "two".into() }]));
        // The note changed underneath: a row added above. The row is known by its words.
        let mut moved = Session::new(&format!("- new\n{TREE}"));
        assert!(moved.set_folded_rows(&[FoldedRow { index: 1, text: "two".into() }, FoldedRow { index: 9, text: "gone".into() }]));
        assert_eq!(moved.text(), "new\none\ntwo\nthree");
        assert_eq!(moved.folded_rows(), [FoldedRow { index: 2, text: "two".into() }]);
        // Of two rows that say the same, the nearer; and a row with nothing under it is not folded.
        let mut twins = Session::new("- a\n  - x\n- b\n- a\n  - y\n");
        twins.set_folded_rows(&[FoldedRow { index: 2, text: "a".into() }, FoldedRow { index: 2, text: "b".into() }]);
        assert_eq!(twins.text(), "a\nx\nb\na");
        // None: all unfolded.
        assert!(twins.set_folded_rows(&[]));
        assert_eq!(twins.text(), "a\nx\nb\na\ny");
    }

    #[test]
    fn writing_goes_on_around_what_is_folded() {
        let (mut session, mut view) = outline(TREE);
        on(&mut session, &mut view, &["two"], 0, Command::Fold).unwrap();
        // Typed in the folded row: its words change, and nothing under it.
        let at = at_end_of(&view, "two");
        shown(&mut view, &session.replace(at..at, "!"));
        assert_eq!(unmarked(&session), TREE.replace("- two", "- two!"));
        // Return at its end: the new row comes after all it hides, not among them.
        let change = session.perform(at + 1..at + 1, Command::Newline).unwrap();
        shown(&mut view, &change);
        assert_eq!((view.as_str(), change.selection), ("one\ntwo!\n\nthree", 9..9));
        assert_eq!(unmarked(&session), "- one\n- two!\n  - under two\n    - deep\n  - also under\n- \n- three\n");
        shown(&mut view, &session.undo().unwrap());
        // Return in the middle of it: what it hides stays with its first half.
        shown(&mut view, &session.perform(at - 1..at - 1, Command::Newline).unwrap());
        assert_eq!(view, "one\ntw\no!\nthree");
        assert_eq!(unmarked(&session), "- one\n- tw\n  - under two\n    - deep\n  - also under\n- o!\n- three\n");
        shown(&mut view, &session.undo().unwrap());
        assert_eq!(view, "one\ntwo!\nthree");
        // Lines pasted at its end are rows after it.
        shown(&mut view, &session.replace(at + 1..at + 1, "\npasted"));
        assert_eq!(view, "one\ntwo!\npasted\nthree");
        assert!(session.markdown().contains("  - also under\n- pasted\n- three\n"));
        shown(&mut view, &session.undo().unwrap());
        // Delete at the start of the row after it: first its mark off, then joined onto
        // the folded row, not onto a row out of sight.
        let three = view.find("three").unwrap();
        session.perform(three..three, Command::DeleteBackward).unwrap();
        assert!(unmarked(&session).ends_with("\n\nthree\n"), "a paragraph first");
        let change = session.perform(three..three, Command::DeleteBackward).unwrap();
        shown(&mut view, &change);
        assert_eq!((view.as_str(), change.selection), ("one\ntwo!three", 8..8));
        assert_eq!(unmarked(&session), "- one\n- two!three\n  - under two\n    - deep\n  - also under\n");
    }

    #[test]
    fn return_at_a_rows_start_opens_a_row_above_it() {
        let (mut session, mut view) = outline("- one\n1. first\n   - under\n+ [x] done\n");
        let at = view.find("first").unwrap();
        let change = session.perform(at..at, Command::Newline).unwrap();
        shown(&mut view, &change);
        // The caret stays with the words, and what is under them with them.
        assert_eq!((view.as_str(), &view[change.selection.start..change.selection.start + 5]), ("one\n\nfirst\nunder\ndone", "first"));
        assert_eq!(session.markdown(), "- one\n1. \n2. first\n   - under\n+ [x] done\n");
        let at = view.find("done").unwrap();
        session.perform(at..at, Command::Newline).unwrap();
        assert!(session.markdown().ends_with("+ [ ]\n+ [x] done\n"), "{:?}", session.markdown());
    }

    #[test]
    fn a_folded_row_takes_what_it_hides_wherever_it_goes() {
        let (mut session, mut view) = outline(TREE);
        on(&mut session, &mut view, &["two"], 0, Command::Fold).unwrap();
        let caret = view.find("two").unwrap() + 1;
        // Down, in, out and up again: its rows go with it, and it stays folded.
        let change = session.perform(caret..caret, Command::MoveDown).unwrap();
        shown(&mut view, &change);
        assert_eq!(view, "one\nthree\ntwo");
        assert_eq!(session.markdown(), "- one\n- three\n- two <!-- folded -->\n  - under two\n    - deep\n  - also under\n");
        let caret = change.selection.start;
        shown(&mut view, &session.perform(caret..caret, Command::Indent).unwrap());
        assert_eq!(unmarked(&session), "- one\n- three\n  - two\n    - under two\n      - deep\n    - also under\n");
        assert_eq!(view, "one\nthree\ntwo");
        shown(&mut view, &session.perform(caret..caret, Command::Outdent).unwrap());
        shown(&mut view, &session.perform(caret..caret, Command::MoveToTop).unwrap());
        assert_eq!(view, "two\none\nthree");
        assert_eq!(session.folded_rows(), [FoldedRow { index: 0, text: "two".into() }]);
        // A row set in under a folded row is not put out of sight: the row is unfolded.
        on(&mut session, &mut view, &["one"], 0, Command::Indent).unwrap();
        assert_eq!(view, "two\nunder two\ndeep\nalso under\none\nthree");
        shown(&mut view, &session.undo().unwrap());
        assert_eq!(view, "two\none\nthree");
        // Duplicated, and deleted, with all it hides.
        shown(&mut view, &session.perform(0..0, Command::DuplicateRows).unwrap());
        assert_eq!((view.as_str(), session.body().rows().len()), ("two\ntwo\none\nthree", 10));
        shown(&mut view, &session.perform(0..0, Command::DeleteRows).unwrap());
        shown(&mut view, &session.perform(0..0, Command::DeleteRows).unwrap());
        assert_eq!(session.markdown(), "- one\n- three\n");
    }

    #[test]
    fn a_selection_deleted_across_a_folded_row_takes_what_it_hid() {
        let (mut session, mut view) = outline(TREE);
        on(&mut session, &mut view, &["two"], 0, Command::Fold).unwrap();
        // From inside "one" to inside "three": "two" is taken whole.
        let end = view.len() - 3;
        shown(&mut view, &session.replace(2..end, ""));
        assert_eq!((view.as_str(), session.markdown().as_str()), ("onree", "- onree\n"));
        // Only into the folded row: it is joined, and what it hid is kept, in sight.
        let (mut session, mut view) = outline(TREE);
        on(&mut session, &mut view, &["two"], 0, Command::Fold).unwrap();
        shown(&mut view, &session.replace(2..5, ""));
        assert_eq!(view, "onwo\nunder two\ndeep\nalso under\nthree");
        assert_eq!(session.markdown(), "- onwo\n  - under two\n    - deep\n  - also under\n- three\n");
    }

    #[test]
    fn rows_put_in_joined_grouped_and_moved_as_bike_does() {
        // ⌘↩ on a parent: a row after its branch, the caret in it, the row not split.
        let (mut session, view) = outline("- alpha\n  - beta\n- delta\n");
        let change = session.perform(2..2, Command::InsertBelow).unwrap();
        assert_eq!(session.markdown(), "- alpha\n  - beta\n- \n- delta\n");
        assert_eq!(change.selection, 11..11);
        // ⇧⌘↩ and ⌥⌘↩: above, and a first child.
        let (mut session, _) = outline("- alpha\n  - beta\n");
        session.perform(2..2, Command::InsertChild).unwrap();
        assert_eq!(session.text(), "alpha\n\nbeta");
        let (mut session, _) = outline("- alpha\n  - beta\n");
        session.perform(8..8, Command::InsertAbove).unwrap();
        assert_eq!(session.text(), "alpha\n\nbeta");
        let _ = view;
        // ⌃⌘⌫: the next row joined in, with a space; the caret stays.
        let (mut session, _) = outline("- one\n- two\n  - kid\n");
        let change = session.perform(1..1, Command::JoinRows).unwrap();
        assert_eq!(session.markdown(), "- one two\n  - kid\n");
        assert_eq!(change.selection, 1..1);
        // ⌥⌘G: the rows under a new row, writing in it.
        let (mut session, _) = outline("- one\n- two\n- three\n");
        let change = session.perform(4..9, Command::Group).unwrap();
        assert_eq!(session.text(), "one\n\ntwo\nthree");
        assert_eq!(session.layout().lines[2].depth, 2);
        assert_eq!(change.selection, 4..4);
        // ⌃⌘↑ on a first child: out of its parent, above it; the caret goes with it.
        let (mut session, _) = outline("- one\n  - two\n  - three\n- four\n");
        let change = session.perform(5..5, Command::MoveUp).unwrap();
        assert_eq!(session.markdown(), "- two\n- one\n  - three\n- four\n");
        assert_eq!(change.selection, 1..1);
        // ⇧Tab: after the parent's branch; the siblings after stay under it.
        let (mut session, _) = outline("- a\n  - b\n  - c\n  - d\n");
        session.perform(4..4, Command::Outdent).unwrap();
        assert_eq!(session.markdown(), "- a\n  - b\n  - d\n- c\n");
    }

    #[test]
    fn folding_by_level_goes_a_level_at_a_time() {
        let (mut session, _) = outline("- a1\n  - b1\n    - c1\n  - b2\n- a2\n  - b3\n");
        // Row by level: within a1, b1 first; then a1 itself.
        session.perform(0..0, Command::FoldByLevel).unwrap();
        assert_eq!(session.text(), "a1\nb1\nb2\na2\nb3");
        session.perform(0..0, Command::FoldByLevel).unwrap();
        assert_eq!(session.text(), "a1\na2\nb3");
        // And back, a level at a time.
        session.perform(0..0, Command::UnfoldByLevel).unwrap();
        assert_eq!(session.text(), "a1\nb1\nb2\na2\nb3");
        // All by level: the deepest shown — b1 and a2 — then the rest.
        let (mut all, _) = outline("- a1\n  - b1\n    - c1\n- a2\n  - b3\n");
        all.perform(0..0, Command::FoldAllByLevel).unwrap();
        assert_eq!(all.text(), "a1\nb1\na2\nb3");
        all.perform(0..0, Command::FoldAllByLevel).unwrap();
        assert_eq!(all.text(), "a1\na2");
        all.perform(0..0, Command::UnfoldAllByLevel).unwrap();
        assert_eq!(all.text(), "a1\nb1\na2\nb3");
    }

    #[test]
    fn commands_are_done_to_rows_wherever_the_caret_is() {
        let (mut session, mut view) = outline("- one\n- two\n- three\n- four\n");
        // The caret is in "four"; the rows above it are set in, moved and taken out, and it stays in its word.
        let caret = |view: &str| view.find("four").unwrap() + 2;
        let stays = |view: &str, change: &Change| assert_eq!(&view[change.selection.start - 2..change.selection.start + 2], "four");
        let at = caret(&view);
        let change = on(&mut session, &mut view, &["two", "three"], at, Command::Indent).unwrap();
        assert_eq!(session.markdown(), "- one\n  - two\n  - three\n- four\n");
        stays(&view, &change);
        let at = caret(&view);
        let change = on(&mut session, &mut view, &["one"], at, Command::MoveDown).unwrap();
        assert_eq!(session.markdown(), "- four\n- one\n  - two\n  - three\n");
        stays(&view, &change);
        let at = caret(&view);
        let change = on(&mut session, &mut view, &["two", "three"], at, Command::Outdent).unwrap();
        assert_eq!(session.markdown(), "- four\n- one\n- two\n- three\n");
        stays(&view, &change);
        // Two rows not side by side, to the top and to the bottom, in their order.
        on(&mut session, &mut view, &["one", "three"], 0, Command::MoveToTop).unwrap();
        assert_eq!(view, "one\nthree\nfour\ntwo");
        on(&mut session, &mut view, &["one", "three"], 0, Command::MoveToBottom).unwrap();
        assert_eq!(view, "four\ntwo\none\nthree");
        assert_eq!(on(&mut session, &mut view, &["one", "three"], 0, Command::MoveToBottom), None);
        // Deleted: the caret, in a row that went, goes to where the first of them was.
        let at = view.find("two").unwrap() + 1;
        let change = on(&mut session, &mut view, &["two", "three"], at, Command::DeleteRows).unwrap();
        assert_eq!((view.as_str(), change.selection), ("four\none", 5..5));
        // At the caret's own commands there are no rows to give.
        assert_eq!(session.perform_on(&[0], 0..0, Command::Newline), None);
    }

    #[test]
    fn rows_are_turned_and_checked_together() {
        let (mut session, mut view) = outline("- plain\n+ [ ] task\n- [x] ticked\n## Head\n- list\n  - [x] a\n  - [ ] b\n\n  - [x] c\n  - d\n");
        on(&mut session, &mut view, &["plain", "task", "ticked"], 0, Command::MarkDone).unwrap();
        assert!(session.markdown().starts_with("- plain\n+ [x] task\n- [x] ticked\n"));
        assert_eq!(on(&mut session, &mut view, &["plain", "ticked"], 0, Command::MarkDone), None);
        // The checked rows under a row, below the rest: the blank line stays where it was.
        let info = session.row_info(row(&session, "list")).unwrap();
        assert!(info.has_checklist && info.done_to_move && info.task.is_none());
        on(&mut session, &mut view, &["list"], 0, Command::MoveDoneToBottom).unwrap();
        assert!(session.markdown().ends_with("- list\n  - [ ] b\n  - d\n\n  - [x] a\n  - [x] c\n"), "{:?}", session.markdown());
        assert!(!session.row_info(row(&session, "list")).unwrap().done_to_move);
        assert_eq!(on(&mut session, &mut view, &["list"], 0, Command::MoveDoneToBottom), None);
        // Turned into other kinds; a box keeps its tick, and numbers count on.
        on(&mut session, &mut view, &["task"], 0, Command::Turn(RowKind::Checkbox)).unwrap();
        on(&mut session, &mut view, &["ticked"], 0, Command::Turn(RowKind::Task)).unwrap();
        on(&mut session, &mut view, &["Head"], 0, Command::Turn(RowKind::Quote)).unwrap();
        assert!(session.markdown().starts_with("- plain\n- [x] task\n+ [x] ticked\n> Head\n"), "{:?}", session.markdown());
        on(&mut session, &mut view, &["plain", "task"], 0, Command::Turn(RowKind::Numbered)).unwrap();
        on(&mut session, &mut view, &["ticked"], 0, Command::Turn(RowKind::Heading(2))).unwrap();
        on(&mut session, &mut view, &["Head"], 0, Command::Turn(RowKind::Paragraph)).unwrap();
        assert!(session.markdown().starts_with("1. plain\n2. task\n## ticked\nHead\n"), "{:?}", session.markdown());
        // What it already is, is nothing to do.
        assert_eq!(on(&mut session, &mut view, &["plain"], 0, Command::Turn(RowKind::Numbered)), None);
        assert!(!session.can_redo());
    }

    #[test]
    fn rows_are_carried_and_put_down_at_a_depth() {
        let (mut session, mut view) = outline(TREE);
        let rows = |session: &Session, words: &str| vec![row(session, words)];
        let carry = |session: &mut Session, view: &mut String, words: &str, before: &str, depth: usize| {
            let (rows, before) = (rows(session, words), if before.is_empty() { session.layout().lines.len() } else { row(session, before) });
            let change = session.move_rows(&rows, before, depth, 0..0)?;
            shown(view, &change);
            assert_eq!(view, session.text());
            Some(unmarked(session))
        };
        // "three", before "also under": no shallower than that row, no deeper than under the row above.
        let (three, also) = (row(&session, "three"), row(&session, "also under"));
        assert_eq!((session.drop_depth(&[three], also, 0), session.drop_depth(&[three], also, 9)), (Some(1), Some(3)));
        assert_eq!(carry(&mut session, &mut view, "three", "also under", 0).unwrap(), "- one\n- two\n  - under two\n    - deep\n  - three\n  - also under\n");
        // To the end: as deep as under the last row, or anywhere out to the margin.
        let (three, end) = (row(&session, "three"), session.layout().lines.len());
        assert_eq!((session.drop_depth(&[three], end, 9), session.drop_depth(&[three], end, 0)), (Some(2), Some(0)));
        assert_eq!(carry(&mut session, &mut view, "three", "", 2).unwrap(), "- one\n- two\n  - under two\n    - deep\n  - also under\n    - three\n");
        assert_eq!(carry(&mut session, &mut view, "three", "", 0).unwrap(), TREE);
        // A row with rows under it goes with them — and nowhere, put down among them or where it is.
        assert_eq!(session.drop_depth(&[row(&session, "two")], row(&session, "deep"), 1), None);
        assert_eq!(carry(&mut session, &mut view, "two", "deep", 1), None);
        assert_eq!(carry(&mut session, &mut view, "two", "three", 0), None);
        assert_eq!(carry(&mut session, &mut view, "two", "one", 0).unwrap(), "- two\n  - under two\n    - deep\n  - also under\n- one\n- three\n");
        // Under a row above it: its first row, when it has rows; and not under a folded one.
        assert_eq!(carry(&mut session, &mut view, "three", "under two", 5).unwrap(), "- two\n  - three\n  - under two\n    - deep\n  - also under\n- one\n");
        session.perform_on(&[0], 0..0, Command::Fold).unwrap();
        view = session.text().to_owned();
        assert_eq!(session.drop_depth(&[1], 2, 5), Some(0));
        assert_eq!(session.drop_depth(&[0], 9, 0), Some(0));
        assert_eq!(carry(&mut session, &mut view, "one", "", 5), None);
        assert_eq!(carry(&mut session, &mut view, "one", "two", 3).unwrap(), "- one\n- two\n  - three\n  - under two\n    - deep\n  - also under\n");
        // The blank lines of the page stay where they were; undone in one.
        let (mut gaps, mut view) = outline("- a\n\n- b\n- c\n");
        let change = gaps.move_rows(&[1], 3, 0, 2..2).unwrap();
        shown(&mut view, &change);
        assert_eq!((gaps.markdown().as_str(), &view[change.selection.start..]), ("- a\n\n- c\n- b\n", "b"));
        gaps.undo().unwrap();
        assert_eq!(gaps.markdown(), "- a\n\n- b\n- c\n");
    }

    #[test]
    fn rows_from_elsewhere_are_put_down_at_a_place() {
        let (mut session, mut view) = outline("- one\n  - under one\n- two\n");
        // Before "two", as deep as under "one": the last under it.
        let two = row(&session, "two");
        assert_eq!((session.drop_depth(&[], two, 5), session.drop_depth(&[], two, 1)), (Some(2), Some(1)));
        let change = session.insert_rows("- [ ] carried <!-- ^c1 -->\n  - with it\n- and another\n", two, 1, 0..0).unwrap();
        shown(&mut view, &change);
        assert_eq!(view, "one\nunder one\ncarried\nwith it\nand another\ntwo");
        assert_eq!(change.selection, view.find("carried").unwrap()..view.find("carried").unwrap());
        assert_eq!(session.markdown(), "- one\n  - under one\n  - [ ] carried <!-- ^c1 -->\n    - with it\n  - and another\n- two\n");
        // At the end, at the top; and a name already here is not brought twice.
        let end = session.layout().lines.len();
        shown(&mut view, &session.insert_rows("- last <!-- ^c1 -->\n", end, 0, 0..0).unwrap());
        assert!(session.markdown().ends_with("- two\n- last\n"));
        // Into a note with nothing in it; and one undo takes them out again.
        let (mut empty, _) = outline("");
        empty.insert_rows("- a\n- b\n", 0, 0, 0..0).unwrap();
        assert_eq!(empty.markdown(), "- a\n- b\n");
        empty.undo().unwrap();
        assert_eq!(empty.markdown(), "");
    }

    #[test]
    fn rows_are_copied_as_markdown_of_their_own() {
        let (mut session, _) = outline(TREE);
        assert_eq!(session.markdown_of(&[2, 3, 5]), "- under two\n  - deep\n- three\n");
        // Folded, a row is copied with what it hides.
        session.perform_on(&[1], 0..0, Command::Fold).unwrap();
        assert_eq!(session.markdown_of(&[1]), "- two\n  - under two\n    - deep\n  - also under\n");
        assert_eq!(session.markdown_of(&[]), "");
    }

    #[test]
    fn a_picture_is_one_character_and_an_address_links_words() {
        let (mut session, view) = outline("- see ![cat](assets/cat.png) <!-- {\"width\":40} --> there\n- ![](a.png) ![](b.png)\n");
        // A picture, with the size noted after it, is one character of the view: deleted, it goes whole.
        assert_eq!(view.lines().next().unwrap().matches('\u{FFFC}').count(), 1);
        let at = view.find('\u{FFFC}').unwrap();
        session.replace(at..at + '\u{FFFC}'.len_utf8(), "");
        assert!(!session.markdown().contains("cat.png") && !session.markdown().contains("width"), "{:?}", session.markdown());
        assert_eq!(session.perform(2..2, Command::DeleteBackward), None, "inside a row, Delete is the view's own");
        // An address, on words selected: they link to it; on a link's words, it goes there instead.
        let change = session.link(0..3, " https://example.com/a(b)\n").unwrap();
        assert!(session.markdown().starts_with("- [see](https://example.com/a%28b%29)"), "{:?}", session.markdown());
        assert!(session.text().starts_with("see "), "the view shows the words, not the link");
        assert_eq!(change.selection, 3..3);
        session.link(1..2, "mailto:ada@example.com").unwrap();
        assert!(session.markdown().starts_with("- [see](mailto:ada@example.com)"));
        assert_eq!(session.link(0..session.text().len(), "https://example.com"), None, "not across rows");
        assert_eq!(session.link(0..2, "not an address"), None);
        assert_eq!(session.link(3..3, "https://example.com"), None);
        session.undo().unwrap();
        assert!(session.markdown().starts_with("- [see](https://example.com/a%28b%29)"));
    }

    /// A row as the outline has it, the body row's two forms one.
    fn shape(session: &Session) -> Vec<(usize, String, String)> {
        let class = |block: &Block| match &block.kind {
            _ if block.is_body_row() => "body".to_owned(),
            BlockKind::Item(item) => format!("item {:?} {}", std::mem::discriminant(&item.marker), item.task.is_some()),
            other => format!("{other:?}"),
        };
        session.body().rows().iter().map(|row| (row.depth, class(row.block), words_of(row.block).text)).collect()
    }

    #[test]
    fn a_paragraph_and_a_dash_are_one_row_written_two_ways() {
        // Read back from what is written, any note edited any way is the rows it was —
        // shown as prose or not, whichever way each body row is written.
        let sources = [
            "",
            "Para one\n\nPara two\n",
            "# H\n\nPara\n\n- a\n  - b\n- c\n\nEnd.\n",
            "- one\n\n  more of one\n- two\n",
            "Para\n\n1. x\n2. y\n",
            "- [ ] task\n  + [x] done\n\nPara\n\n## Sub\n\nLast words.\n",
            "> quoted\n\nPara\n\n```rust\nlet x = 1;\n```\n\n- after\n",
        ];
        let commands = [
            Command::Newline,
            Command::Indent,
            Command::Outdent,
            Command::InsertBelow,
            Command::InsertAbove,
            Command::InsertChild,
            Command::DeleteBackward,
            Command::MoveUp,
            Command::MoveDown,
            Command::JoinRows,
            Command::PromoteChildren,
        ];
        let mut seed: u64 = 7;
        let mut next = |below: usize| {
            seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
            (seed >> 33) as usize % below.max(1)
        };
        for source in sources {
            for prose in [false, true] {
                for _ in 0..150 {
                    let mut session = Session::new(source);
                    session.set_prose(prose);
                    for _ in 0..20 {
                        let at = next(session.text().len() + 1);
                        let at = (0..=at).rev().find(|at| session.text().is_char_boundary(*at)).unwrap_or(0);
                        if next(3) == 0 {
                            session.replace(at..at, ["w", " ", "w "][next(3)]);
                        } else {
                            session.perform(at..at, commands[next(commands.len())].clone());
                        }
                    }
                    let written = session.markdown();
                    let again = Session::new(&written);
                    assert_eq!(shape(&again), shape(&session), "{source:?} prose {prose}, written:\n{written}");
                    assert_eq!(again.markdown(), written);
                }
            }
        }
    }

    #[test]
    fn prose_is_how_a_note_is_shown_and_what_rows_are_written_as() {
        // Written as paragraphs, a note reads as prose; as a list, not.
        assert!(Session::new("# Essay\n\nOne thought.\n\nAnother.\n\n- a point\n").reads_as_prose());
        assert!(!Session::new("- one\n- two\n\nA line.\n").reads_as_prose());
        assert!(!Session::new("").reads_as_prose());

        // Shown as prose, Return at the top level makes a paragraph — even after a `- ` row.
        let mut session = Session::new("First.\n\n- listed\n");
        session.set_prose(true);
        session.perform(6..6, Command::Newline).unwrap();
        session.replace(7..7, "Second.");
        let end = session.text().len();
        session.perform(end..end, Command::Newline).unwrap();
        session.replace(end + 1..end + 1, "Third.");
        assert_eq!(session.markdown(), "First.\n\nSecond.\n\n- listed\n\nThird.\n");
        // Shown as an outline, the same Return after a `- ` row makes a `- ` row.
        session.set_prose(false);
        let end = session.text().len();
        session.perform(end..end, Command::Newline).unwrap();
        session.replace(end + 1..end + 1, "Fourth.");
        assert!(session.markdown().ends_with("Third.\n\nFourth.\n"));

        // A paragraph takes rows under it, as any row: it is written as `- ` while it has
        // them, and the row put under it is written as a list's. Out again, as prose: paragraphs.
        let mut session = Session::new("Para\n\nNext\n");
        session.set_prose(true);
        session.perform(5..5, Command::Indent).unwrap();
        assert_eq!(session.markdown(), "- Para\n  - Next\n");
        assert_eq!(Session::new(&session.markdown()).text(), session.text());
        session.perform(5..5, Command::Outdent).unwrap();
        assert_eq!(session.markdown(), "Para\n\nNext\n");
    }

    /// Pastes at a place marked `|` in what the note shows, and gives the note, with the caret marked.
    fn pasted(note: &str, prose: bool, at: usize, text: &str) -> String {
        let mut session = Session::new(note);
        session.set_prose(prose);
        let shown = session.text().to_owned();
        let change = session.paste(at..at, text);
        let mut view = shown.clone();
        view.replace_range(change.range.clone(), &change.replacement);
        assert_eq!(view, session.text(), "the view is told of all that changed");
        let after = session.markdown();
        assert_eq!(Session::new(&after).markdown(), after, "it reads back as it was written");
        assert!(session.undo().is_some());
        assert_eq!(session.text(), shown, "one change, undone as one");
        after
    }

    const FEEDBACK: &str = "Stronger than the phone.\n\n1. Cap the prose.\n2. Keep the sidebar.\n\nOne small tell.\n\nThe last.";

    #[test]
    fn pasted_paragraphs_stay_paragraphs_and_lists_lists() {
        // Where nothing is written yet, whichever way the note is shown.
        for prose in [false, true] {
            assert_eq!(pasted("", prose, 0, FEEDBACK), format!("{FEEDBACK}\n"));
        }
        assert!(Session::new(&pasted("", false, 0, FEEDBACK)).reads_as_prose());
        // In prose: after a paragraph, on an empty row, and in the middle of one.
        assert_eq!(pasted("One.\n", true, 4, " Two.\n\nThree."), "One. Two.\n\nThree.\n");
        assert_eq!(pasted("One.\n\n- \n", true, 5, "Two.\n\nThree."), "One.\n\nTwo.\n\nThree.\n");
        assert_eq!(pasted("Onetwo\n", true, 3, " a\n\nb "), "One a\n\nb two\n");
    }

    #[test]
    fn pasted_into_an_outline_each_paragraph_is_a_row() {
        let rows = "- Stronger than the phone.\n1. Cap the prose.\n2. Keep the sidebar.\n- One small tell.\n- The last.\n";
        assert_eq!(pasted("- feedback\n- \n", false, 9, FEEDBACK), format!("- feedback\n{rows}"));
        // Going on from a row's words; and a row's own rows are still its.
        assert_eq!(pasted("- a\n- z\n", false, 1, "b\n\nc"), "- ab\n- c\n- z\n");
        assert_eq!(pasted("- a\n  - under\n", false, 1, "b\n\nc"), "- ab\n  - c\n  - under\n");
        assert_eq!(pasted("- \n  - x\n", false, 1, "b\nc"), "- \n  - b\n  - cx\n");
        // Lines with none blank between them are rows, in a note with nothing in it too.
        assert_eq!(pasted("", false, 0, "milk\r\neggs\r\nbread\r\n"), "- milk\n- eggs\n- bread\n");
        // A box with nothing in it takes the first line.
        assert_eq!(pasted("- [ ]\n", false, 0, "one\n\ntwo"), "- [ ] one\n- two\n");
    }

    #[test]
    fn rows_copied_are_pasted_as_rows() {
        let rows = "- one\n  - [x] two\n- three";
        assert_eq!(pasted("- \n", false, 0, rows), format!("{rows}\n"));
        assert_eq!(pasted("- a\n- z\n", false, 1, rows), format!("- a\n{rows}\n- z\n"));
        // Before a row's words, before the row; among them, between.
        assert_eq!(pasted("- a\n", false, 0, rows), format!("{rows}\n- a\n"));
        assert_eq!(pasted("- ab\n", false, 1, rows), format!("- a\n{rows}\n- b\n"));
        // One, alone: the row it was, or only words.
        assert_eq!(pasted("- \n", false, 0, "- [ ] one\n"), "- [ ] one\n");
        assert_eq!(pasted("- a \n- b\n", false, 1, " more\n"), "- a more\n- b\n");
    }

    #[test]
    fn pasted_over_what_is_chosen_and_into_code() {
        let mut session = Session::new("- one\n- two\n- three\n");
        let change = session.paste(0..7, "a\n\nb");
        assert_eq!(session.markdown(), "- a\n- b\n- three\n");
        assert_eq!(change.selection, 3..3);
        let mut code = Session::new("```\nlet a;\n```\n");
        let end = code.text().len();
        code.paste(end..end, "\n\n1. b");
        assert_eq!(code.markdown(), "```\nlet a;\n\n1. b\n```\n");
    }

}
