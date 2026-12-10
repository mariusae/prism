# Weft, pared to its model

A second pass after `weft-simpler.md`, which pared the screens. This one looks at the data model: what Weft writes into notes and rivers, and which features could become patterns of use instead of things the app knows about.

The counts come from a copy of the graph (1,683 notes, 663 days, 28 rivers).

## The core

Everything below is measured against this, which stays:

- **Notes** are Markdown files: outlines, links, `#tags`.
- **Days** are notes named by a date.
- **Rivers** are files that hold a list of links, a query, or both.
- **Cards** are notes open in a river, written in where they stand.

Tabs, the sidebar, ⌘K, the cards and tab overviews, and the Bike editor also stay.

## Where a note belongs: four ways become one

A note can now be "in" a river four ways:

1. held in the river's file, as a link;
2. its `river:` field, a "home" (53 notes);
3. found by a river's query;
4. related to a topic, through `topic: true` and `related:` (6 topic notes).

**Proposal:** a note is in the rivers whose files hold it, or whose query finds it. That's all.

- **Drop `river:`.** "Go to this note's river" becomes "the first river holding it"; the engine already answers `listed in:`. Making a note in a river already writes it into the file, and Move to River already moves the link.
  - Migration: put each of the 53 homed notes into its river's file if it isn't there, then remove the field.
- **Drop `topic:` and the special mentions river.** "Open as River" makes an ordinary query river, `links to: [[Note]]`, with the note held at the top. The lens showing the row that mentions the note stays, tied to `links to`.
  - The two ways of opening a note's river ("Open as River" and the names in "Linked from") become one.
- **`related:` stays for two things:** the day a note was made, and the note whose river it was made in (so it stays in that river's query).

## Features that become patterns

| Today | Becomes |
|---|---|
| Card pin (kept at a river's top) | The river's order: drag it to the top. `Card.pin` goes. |
| Pin / Pinned | Pinned is just a river you keep. Pin stays as a shortcut for "Add to Pinned", with no special code. |
| Task notes, `task: todo/done` (12 open, 28 done) | `- [ ]` rows, as New To-Do already writes. Migration: each open task note becomes `- [ ] [[Note]]` on today. Done ones keep their field, unread. |
| `snoozed_until:` (2 notes) | `returns:` (Move to River on a Date). Migrate both, then drop the reading code. |
| Reading queue and the Weft Reader app | The Inbox river, read top to bottom. The reader view is a way to show any card with a link. "Put off" is Move to River on a Date. The `WeftReader` target and `ReaderApp.swift` go. |
| Weekly pages (10) | *Kept.* Weeks are the engine's, shared with Prism; Weft's own special cases are a handful of single conditions, so dropping them saves next to nothing. |
| "Written in today" and stamped notes | One line at the foot of a day, "On this day", listing both without repeats. |
| Go to Row (⌥⌘P) | A ⌘K scope, "in this river". `GoToRow.swift` goes; `RiverOutline` stays for the cards overview. |
| Focus cards (a card of one row) | *Kept.* This is Bike's Focus In (⌘.), which the editor matches; it is rarely saved into a river file, which is why none holds one. |

## What stays, considered

- **`archived: true`**: one flag that queries understand; simpler than any pattern standing in for it.
- **Icons and colours** on rivers and notes (35 notes): small, and the look depends on them.
- **`cover:`** on link notes (61), **aliases** (81): links and link cards need them.
- **Query rivers' `hidden` and `opened`** lists: they're what lets a query river be curated by hand.
- **Conflicts, sync, widgets, dictation, pictures, the calendar**: platform needs, not concepts.

## Leftovers from the import

These aren't Weft's, but they sit in the notes:

- `id:` in 1,461 notes, from Reflect.
- `created:` and `modified:` in 38 notes; git already knows.
- `templates/` and `wiki/`, three files each.

A one-time tidy could remove them. It changes your notes, so it would run on a copy first, with the diff reviewed before it touches the real graph.

## After this

A note's frontmatter would hold at most `related:`, `archived:`, `returns:`, `icon:`/`color:`, `cover:`, and `aliases:`. Each has one meaning.

A river file would hold links, an optional query, and its icon, colour, folds, and place.

## Order

Steps 1–4 are done (c5dcdf8, 38e91cd, ec9a602, 508173f, 9ec3ba0):

1. Unused code: Show As, Stamp with Today, and Reflect's mark converter.
2. Card pin and Go to Row (now ⌘K's "In This River").
3. Topic notes; one way to open a note's river; "On this day" on today's card.
4. The reading queue is the Inbox river; Weft Reader is gone.

Still to do, and it changes the notes, so it runs on a copy first, then the real graph with a yes:

5. Migrations: `river:` into river files, open task notes into rows, `snoozed_until:` into `returns:`, `topic: true` taken out, and the import tidy.
