# Weft Light: a proposal

A new Weft shell with Reflect's lightness on Weft's data model. Rivers, cards,
saved rivers, queries, days, links and tags stay exactly as
[data-model.md](data-model.md) has them. What changes is everything the user
sees, and how fast it shows.

## What we learned

### Why Reflect feels light

Read from `team-reflect/reflect-open`: its UI, editor, design tokens, and
`docs/reflect-open-product-vision.md`.

1. **It opens on a writable today.** The caret is already in today's note. The
   file is made on the first keystroke, and the index catches up in the
   background (`reconciling → live`) while you type.
2. **The document is the chrome.** There is no header bar. A sunken left
   sidebar holds:
   - back/forward;
   - a search pill (⌘K);
   - four rows: Daily, All notes, Tasks, Chat;
   - the pinned notes.

   The centre is a column of about 42rem. ⌘\ hides the sidebar, leaving only
   the text.
3. **There are no tabs, no split panes and no inspector.** Navigation is one
   history stack that keeps each place's scroll and focus (⌘[ ⌘]).
4. **One box does everything.** ⌘K finds notes, shows a live preview of the
   one highlighted, and runs commands (`>`). Filters are typed into it (`#tag`,
   `is:pinned`, `links:`). Anything that isn't worth a shortcut lives in the
   palette, not in a menu.
5. **About seven concepts:** day, note, link and backlink, tag, pinned,
   private, task. It says outright that it has no folders, plugins, graph view,
   task statuses, or git vocabulary ("Backed up").
6. **Days are one stream.** Past days sit above, future days below, in one
   virtualised scroll. Each day is a virtual note whose editor mounts only when
   it comes into view. Off-screen days unmount and save.
7. **Backlinks sit under the note**, quietly: "Incoming backlinks (N)",
   grouped by note, folded, loaded lazily.
8. **Its look is calm:**
   - one family (Inter), one accent (indigo), cool greys;
   - chrome text at 12–14 px, prose at 16 px, line height 1.7;
   - hairlines rather than shadows;
   - motion of 100–300 ms with no bounce.
9. **It has speed budgets** (cold open to today, ⌘K latency, typing latency,
   10k-note rebuild) and a performance HUD.

### Why Weft feels heavy

The data model is not the problem. The surface around it is:

- **About 30 user-facing concepts.** Among them:
  - river, tab, saved river, query river, topic river, mentions river;
  - card, folded card, card kept at top, focused-row card, lens card, held card versus found card;
  - inbox, pinned, archive, snooze, home river, topic, stamp, related;
  - prose versus outline;
  - three kinds of to-do;
  - two back/forward stacks.
- **Three overlapping navigators.** The sidebar has 6 lenses, Quick Open has 5 and the phone has 6 tabs, and each set is slightly different.
- **A lot of commands.** There are about 85 menu items, a card menu of about 30 items, 4 card popovers, 7 overlays, and tabs on top of rivers.
- **Startup does a lot of work before the first frame,** all of it synchronously on the main thread:
  - `settle`;
  - counting every page;
  - five field scans;
  - reading every saved river and running every query river.
- **Every index update repeats that work** (`refreshCounts`), and every visible card refetches its backlinks with one `page()` per backlink.
- **Each card is a SwiftUI view** inside a `LazyVStack`, wrapping a TextKit-1 text view, with an `NSHostingView` for each picture or query block. Its height is cached to stop the view from jumping.

## The proposal

### 1. Seven things to learn

| The user meets | Weft model underneath |
|---|---|
| **Today** | the day river: days as cards, in one stream |
| **Note** | a page; a day is a note named by its date |
| **River** | a saved river: hand-held cards, or a query, or both |
| **Card** | a note shown in a river: open or folded, nothing else |
| **Link** | `[[x]]`; under every card, what links to it |
| **Tag** | `#x` and `tags:` |
| **Task** | `+ [ ]` (a `- [ ]` is only a checklist) |

Everything else is still in the model and the files, but not in the user's
way. Each one is reached from the palette, or happens on its own:

- **Inbox and Pinned** are rivers like any other. They simply come first in
  the sidebar.
- **A topic** is "Open as river" on any note: a river of the links to it,
  with the note at the top. It needs no flag the user has to learn. The
  `topic:` field is still read.
- **Focus, lens and mentions cards** are how a backlink opens: the card shows
  the row that mentions the note. That is a behaviour, not a kind of card.
- **Held versus found** is shown, not explained. Cards a query found have no
  ✕, and dragging one in holds it.
- **Archive and private** are palette commands and fields. Snooze, the reading
  queue, stamps, related, home river, and prose versus outline are left out of
  v1.
- **History has one back/forward stack**, across rivers and places.

### 2. One window, no tabs

```
┌────────────┬─────────────────────────────────────────────┐
│ ‹ ›        │                                             │
│ ⌕ Search ⌘K│         Wed, December 9                     │  ← a card: title
│            │         • words, as an outline              │
│ ◉ Today    │         • …                                 │
│   Inbox  3 │         Linked from Garden Plan, 2 more ▸   │  ← backlinks, folded
│   Pinned   │  ─────────────────────────────────────────  │  ← hairline, no box
│ ─ Rivers   │         Tue, December 8                     │
│   Work     │         • …                                 │
│   Reading  │                                             │
│   Garden ◌ │                                             │
│            │                                             │
│ ⟳ Backed up│                                             │
└────────────┴─────────────────────────────────────────────┘
```

**Sidebar:**
- back/forward;
- the ⌘K pill;
- Today, Inbox and Pinned;
- the saved rivers, drag-sortable, each with its icon and a quiet count;
- a single sync line in plain words ("Backed up", "3 to review").

The sidebar is the list of rivers. It replaces tabs, tab overview, start page
and lenses.

**The river** is the centre column (about 42rem). Its cards are flat, with
only a hairline between them:
- no card chrome;
- the title as the first heading;
- backlinks folded at the foot.

On hover, a card shows two quiet controls: fold, and ✕ if the card was held by
hand. Everything else is in the palette, or in a short context menu with about
8 items.

**Today** is the day river as Reflect's stream: past above, future below,
anchored on today. Days are created on the first keystroke. ⌘D comes back to it
from anywhere.

**Opening a link** pushes a place onto the history stack:
- with ⌘ held, it adds the card to the current river;
- plain, it opens the note alone, as a one-card river.

There is no tab to manage.

**⌘\\** hides the sidebar. Nothing else is chrome.

### 3. One palette: ⌘K

⌘K replaces Quick Open and its lenses, find in river, go to row, the
move-to-river picker and the query river editor. It shows a preview beside the
results.

| Typed | Does |
|---|---|
| nothing | recent notes and rivers |
| words | notes and rivers; ↩ opens, ⌘↩ adds to this river |
| `>` | commands: Archive, Private, Move to River, New Query River… |
| `#tag`, `in:Work`, `links to:x`, `is:task` | the engine's query clauses, as filters |
| `/` | rows in this river (go to row) |

Saving a filtered result as a river (⌘S in the palette) is how a query river
is made: no sheet, the query is what you typed.

**Shortcuts: about 20.** For example:

| Key | Command |
|---|---|
| ⌘D | Today |
| ⌘N | new note |
| ⌘K | palette |
| ⌘[ ⌘] | back, forward |
| ⌘\\ | sidebar |
| ⌘F | find |
| ⌘W | close card |
| ⌘1–9 | rivers |
| ⌘, | settings |

The editor keeps its own outline keys.

### 4. The editor: PrismEditor, quieter

We keep PrismEditor. It is native TextKit, already fast, and shared with the
phone. We give it the list look that the Prism port is adding now
(`EditorTheme.marks = .dots`, inked links, rows in ems):
- dots in place of Bike's handles;
- a ring round a dot that has tasks under it;
- no guide lines;
- the Bike handle shown only under the pointer.

The outline commands stay, on their keys and in the palette, not in four
menus.

**Look:**
- one text family, with the label face for chrome at 12–13 pt and prose at
  15–16 pt with a line height of about 1.6;
- one accent;
- a paper background, hairline rules, no shadows except on the palette.

### 5. Fast by construction

**Budgets**, measured by `WEFT_BENCH` and failed in CI on regression:

| What | Budget |
|---|---|
| Cold launch to a caret in today | < 250 ms |
| Keystroke to glyph | < 8 ms |
| ⌘K, each keystroke to results | < 30 ms |
| Opening a saved river of 200 cards | < 50 ms to first paint |
| Scrolling a river | 120 fps, no height jumps |

**Engine work** (logic in Rust, not Swift):
- **Opening:** open, then draw today, then `settle` and `watch` off the main
  thread. The sidebar counts come later and are allowed to arrive late.
- **One call per card foot:** `linkedFrom(path)` returns each linking page
  with its links, replacing `backlinks` plus N × `page()`.
- **One call per river:** `riverPages(name)` returns the held cards resolved
  to pages and what the query finds; `riverShelf()` gives the sidebar its
  rivers and counts.
- **Index events already name the paths they touch** (`indexUpdated(paths)`).
  The app refreshes only those cards and counts; there is no global
  `indexRevision`.

**View work:**
- **The river is AppKit.** One `NSScrollView` recycles card views (an
  `NSCollectionView`, or our own tiling as the TickStrip already does) and
  measures each height once from the engine's layout.
- **Text views are created only for visible cards**, and are pooled.
- **Off-screen cards draw from a cached layout**, or are only reserved space.
- **Pictures and queries inside a note** are layers, not `NSHostingView`s.
- **SwiftUI only where nothing scrolls:** settings and the welcome screen.
- **A perf HUD** (⌥⌘P in debug) shows frame time, layout passes and engine
  calls.

### 6. iPhone

Following Reflect's phone design, but on the same rivers:
- **Tabs:** Today, Rivers, Search.
- **Today** is a week strip over a horizontal carousel of days, one day per
  page.
- **A river** is a vertical stream of the same flat cards.
- **A floating +** gives a new note, a task, or dictation into today.
- **Swipe a card** to fold, close, or archive it. There are no full-screen
  covers.

The widgets, share extension and intents keep their targets, slimmed to Today
and Capture.

### 7. Technology: native, on the engine

Swift, AppKit on the Mac and UIKit on the phone, on the Prism engine (Rust,
through UniFFI) and PrismEditor. SwiftUI only where nothing scrolls.

**Not reflect-open's stack.** Reflect is Tauri with a React and ProseMirror
web view; its iOS app is a Swift shell around one web view. Its lightness is
its design: few concepts, no chrome, lazy and virtualised rendering. The web
view is a cost it works around ("must beat Electron" is one of its budgets).
Taking its stack would mean writing the editor again in ProseMirror, losing
the Bike-parity outline, and putting a web bridge in front of the engine.

**Not gpui.** Zed's GPU toolkit is fast, and its UI would be Rust beside the
core. But it doesn't run on iOS, and it has no rich-text system: an outline
editor would have to be written on its own text layout, without the input
methods, dictation, spelling, accessibility and Services that TextKit gives.
It doesn't look like a Mac app, and its API still moves.

**Why native is enough.** Weft's slowness is in how it's built, and none of
it is the platform's:
- work on the main thread before the first frame;
- a global refresh on every index update;
- one engine call per backlink;
- a SwiftUI view around every card's text view.

An AppKit river that recycles its card views, with the engine answering in
one call, can meet the budgets above. If Windows or Linux are ever wanted,
gpui could be a separate shell over the same engine, beside the native Apple
apps.

## What we give up, on purpose

These stay in the files and the engine. Weft (the full app) still has them:

- tabs and the tab overview;
- the river overview (pinch);
- the tick-strip rail;
- the start page;
- the six lenses;
- the query river sheet;
- the four card popovers (linker, tag adder, day stamper, emblem picker) — the
  palette and typing `#` and `[[` cover them;
- the reading queue and reader, snooze, stamps, related and home river, until
  they earn their place back;
- prose versus outline. The outline is the editor; a note reads as prose when
  it has no list rows.

## Where it lives, and how we build it

`apps/weft-light`, beside `apps/weft`, on the same `apple/` packages. Weft stays
as it is until the light app replaces it, or doesn't.

It is built in slices, each matched by snapshots and benchmarks:

1. **Engine:** non-blocking open, `linkedFrom`, `riverPages` and
   `riverShelf`. Weft gains from these too.
2. **Mac shell:** the sidebar, the Today stream, a saved river, ⌘K with its
   preview, and history.
3. **Card feet** (backlinks) and the context menu; the palette commands; sync
   in plain words; conflicts in the card (the resolver as in Weft).
4. **iPhone:** Today carousel, rivers, search, capture.
5. **The perf HUD and budgets in CI.**

## Open questions

- **Name**, and whether it is to replace Weft or live beside it.
- **The handle under the pointer:** does it stay as a fold control, or do dots
  fold on click as Reflect's do?
- **A right-hand context column.** Reflect has a calendar and similar notes
  there. We could have none, which I prefer; or one at wide widths, for the
  calendar and related notes.
