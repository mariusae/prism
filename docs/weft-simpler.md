# Weft, simpler

Weft Light was an experiment: Reflect's lightness laid over Weft's model.
What it showed is that the model and the feel of Weft — rivers of cards,
the day river, tabs, the outline editor, carrying cards between rivers —
is the thing worth keeping. What it also showed is how much of Weft's
weight is *around* that core rather than in it.

So: keep the core intact, and take away what is around it. Bring back
from Weft Light the few ideas that made it feel light.

## What stays exactly as it is

- **Rivers of cards**, the day river, saved rivers, rivers found by a query.
- **Tabs**: a river per tab, ⌘1–9, the tab overview.
- **Cards**: a note's outline in a card, carried between rivers, folded, closed.
- **The editor**, Bike's, Mac and phone.
- **The phone app**, the Reader, sharing into Weft, widgets.
- **Files and sync**: Markdown in git, GitHub, the relay.

## What weighs, today

Counted from the code:

| Surface | Today |
|---|---|
| Things to learn | ~30 (river kinds ×6, card states ×6, three to-dos, topic, stamp, snooze, lens, …) |
| Menu bar commands | ~60 |
| Ways to browse notes | sidebar's 6 lenses, Quick Open's 5, the phone's own — each a little different |
| Ways to see a river whole | tab overview, cards overview, tick strip, Go to Row, Find in River, river outline |
| Back and forward | per tab, and per card |
| Startup | settle, count every page, five field scans, read every river, run every query — on the main thread, before the first frame |
| An index update | all of that again (`refreshCounts`), and one `page()` per backlink per card |

None of it is wrong on its own. Together it is a lot to hold.

## The proposal

### 1. One kind of river

Saved, query, topic and mentions rivers are one thing to the user: **a
river**, which holds cards by hand, finds them by a query, or both. What
the file keeps — `cards`, `placed`, `hidden` — stays the engine's business.

- **Topics go.** "Open as River" on any note gives its river: the note,
  and under it every note that links to it (Weft Light's `.linksTo`). Saved,
  it is a river like any other. `topic: true` is still read, so nothing in
  the files breaks; it only stops being a separate idea.
- **Held versus found** is never said. A card is dragged where it should
  be, or closed; Weft decides whether that is "held", "placed" or "hidden".
- **Inbox and Pinned** are rivers that come first. Pinning a note is adding
  it to Pinned.

### 2. One place to find things: ⌘K

The sidebar's lenses, Quick Open's lenses and Go to Row become **one
palette**, Weft Light's: type to find notes and rivers with a preview of
the one highlighted; `#tag` to narrow; `>` for commands. Recent, Tags,
Tasks and Topics are what the palette shows before you type, not lenses.

The sidebar becomes **the list of rivers**, in an order dragged by hand
(as in Weft Light): Today, Inbox, Pinned, then yours with their counts, and
the backup line at its foot. Tasks are neither a lens nor a river: open
tasks are what ⌘K shows for `is:task`.

### 3. A card is open or folded

Card states today: open, folded, kept at top, focused on a row, shown as
prose or outline, a lens card. Proposed:

- **Open or folded.** That is all the card itself shows.
- **Kept at top** goes: dragging a card to the top does it (Weft Light's grip).
- **Focused on a row** stays — it is how a row becomes a card — but has no
  separate look beyond its breadcrumb.
- **Prose or outline** is decided by the note (as Automatic does now); the
  toggle goes from the menus.
- **Untitled cards show no title**, as in Weft Light.
- **Linked from** sits at the card's foot in one quiet line, as now — fetched
  in one question (`linkedFrom`), not one per backlink.

### 4. One to-do

Three kinds today (`- [ ]` checklist, `+ [ ]` task, `task: todo` note).
Proposed: what is shown and made is **one to-do**, `- [ ]`. Tasks found by
the Tasks river are every unticked box. The other two are still read and
shown the same, never made.

### 5. Fewer ways to see a river whole

Keep the **tab overview** (rivers at once), the **cards overview** (a
river at a glance) and **folding all cards**. Retire the tick strip, the
river outline and Find in River; ⌘K's `>` and Go to Row (in the palette)
cover what they did.

### 6. States that move themselves

- **Archive** stays: one menu item, the note dimmed and found last.
- **Snooze** becomes **Move to River on a date**: the card leaves its river
  and comes back in the one chosen, on the day chosen.
- **Stamp with Today** happens by itself: writing in a note links it from
  today's card's foot ("Written in today: …"), with no stamp to remember.

### 7. Fewer menu items

About 60 commands down to about 30, each with a key or a clear reason; the
rest are in ⌘K under `>`. The card's menu down to about eight: Open as
River, Add to River ▸, Fold, Close, Archive, Copy Link, Show in Finder,
Delete.

### 8. Fast by construction (from Weft Light, measured there)

- **The window first.** The engine opens and settles off the main thread;
  counts come later. Weft Light: 160–190 ms to today laid out on a copy of
  the real graph.
- **Only what changed.** `indexUpdated(paths)` refreshes the cards and
  counts that show those paths, not everything.
- **One question per thing shown**: `riverPages`, `riverShelf`, `linkedFrom`
  (already in the engine).
- **Budgets and a bench** (`WEFT_BENCH=1`) as Weft Light has, so it stays fast.
- Later, and only if the bench says so: cards in an AppKit column that makes
  only what is near the screen, instead of SwiftUI's `LazyVStack`.

## How to get there

Each step ships on its own, Weft working throughout:

1. **Speed**: open off the main thread, incremental refresh, one-question
   feet and rivers, the bench. No visible change but speed.
2. **⌘K**: the palette with preview and `>`; Quick Open and Go to Row folded
   into it.
3. **The sidebar as the list of rivers**, dragged into order; lenses go.
4. **One kind of river**: Open as River for any note; topics retired from
   the interface.
5. **Cards and to-dos**: open or folded; one to-do; untitled cards untitled;
   the card menu cut down.
6. **Menus and overviews** pared to the list above.

## Decided

1. **Snooze** becomes Move to River on a date.
2. **Tasks** are only in ⌘K, not in the sidebar.
3. **Overviews**: the cards overview stays; the tick strip goes.
4. **Weft Light** (`apps/weft-light`) is deleted once its ideas are in Weft — done; its design is kept in
   `docs/weft-light.md`, and the code in git history.
