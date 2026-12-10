#!/usr/bin/env python3
"""Brings a graph's notes up to Weft's pared model (docs/weft-model.md).

    scripts/migrate-model.py <graph> [--today YYYY-MM-DD] [--dry-run]

Changes, each said as it is made:

- `river: X` (a note's home river): the note is put in rivers/X.md, as a
  link at its end, if that river does not hold it already; the field goes.
- `topic: true`: the field goes. Open as River is how any note is a river.
- `task: todo` (a note that was a to-do): a row `- [ ] [[note]]` at the top
  of today's page, and the field goes. `task: done`, and the `done:` day
  beside it, go too: a to-do is a checkbox row, and nothing else.
- `snoozed_until:`: past, the field goes; to come, it becomes
  `returns: <day>` and `returns_to: Inbox`.
- `id:`, `created:`, `modified:` (left by the Reflect import): gone. Git
  knows when a note was made and changed.
- wiki/ (three TiddlyWiki test notes): removed.

Run it on a copy first, and read `git diff` there. It writes files only;
it commits nothing.
"""
import argparse
import datetime
import os
import re
import shutil
import sys

DROP = ("id", "created", "modified", "topic")


def split(text):
    """The frontmatter's lines, and the rest; no frontmatter, none."""
    if not text.startswith("---\n"):
        return None, text
    end = text.find("\n---\n", 3)
    if end < 0:
        if text.endswith("\n---"):
            end = len(text) - 4
        else:
            return None, text
    return text[4:end].split("\n") if end > 3 else [], text[end + 5:]


def join(fields, body):
    fields = [line for line in fields if line != ""]
    return ("---\n" + "\n".join(fields) + "\n---\n" if fields else "") + body


def entries(fields):
    """Each key with its lines: [(key, [lines])], continuation lines kept with their key."""
    out = []
    for line in fields:
        match = re.match(r"([A-Za-z_][\w-]*):", line)
        if match and not line.startswith((" ", "\t", "-")):
            out.append((match.group(1), [line]))
        elif out:
            out[-1][1].append(line)
        else:
            out.append((None, [line]))
    return out


def value(lines):
    return lines[0].split(":", 1)[1].strip().strip("'\"")


def key(name):
    """A name as links are matched: case, dashes and spaces aside."""
    return re.sub(r"[\s_-]+", " ", name.strip().lower())


def names(path, text):
    """Every name a note answers to: its file's, its title, its aliases."""
    found = {key(os.path.splitext(os.path.basename(path))[0])}
    fields, body = split(text)
    for name, lines in entries(fields or []):
        if name == "title":
            found.add(key(value(lines)))
        if name == "aliases":
            inline = value(lines)
            for alias in re.findall(r"[^,\[\]]+", inline) if inline else [l.strip()[1:].strip() for l in lines[1:] if l.strip().startswith("-")]:
                found.add(key(alias.strip("'\" ")))
    heading = re.search(r"^# (.+)$", body, re.M)
    if heading:
        found.add(key(heading.group(1)))
    return found


def held(river_text):
    return {key(link.split("|")[0].split("#")[0].split("^")[0]) for link in re.findall(r"\[\[([^\]]+)\]\]", river_text)}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("graph")
    parser.add_argument("--today", default=datetime.date.today().isoformat())
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    root = os.path.abspath(args.graph)
    if not os.path.isdir(os.path.join(root, "rivers")):
        sys.exit(f"{root} has no rivers/: not a graph")
    today = args.today
    now = datetime.datetime.now()

    def read(path):
        with open(os.path.join(root, path), encoding="utf-8") as f:
            return f.read()

    def write(path, text, said):
        print(f"{path}: {said}")
        if not args.dry_run:
            full = os.path.join(root, path)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w", encoding="utf-8") as f:
                f.write(text)

    rivers = {}
    for name in sorted(os.listdir(os.path.join(root, "rivers"))):
        if name.endswith(".md"):
            rivers[key(name[:-3])] = "rivers/" + name
    river_texts = {path: read(path) for path in rivers.values()}
    added = {path: [] for path in rivers.values()}
    todos = []
    counts = {}

    def count(what):
        counts[what] = counts.get(what, 0) + 1

    notes = []
    for folder in ("notes", "daily", "weekly", "templates"):
        base = os.path.join(root, folder)
        if not os.path.isdir(base):
            continue
        for dirpath, _, files in os.walk(base):
            for name in sorted(files):
                if name.endswith(".md"):
                    notes.append(os.path.relpath(os.path.join(dirpath, name), root))

    for path in sorted(notes):
        text = read(path)
        fields, body = split(text)
        if fields is None:
            continue
        kept, said = [], []
        stem = os.path.splitext(os.path.basename(path))[0]
        was_task = any(name == "task" for name, _ in entries(fields))
        for name, lines in entries(fields):
            if name in DROP:
                count(name)
                if name == "topic":
                    said.append("topic: taken out")
                continue
            if name == "river":
                home = value(lines)
                river = rivers.get(key(home))
                count("river")
                if river is None:
                    said.append(f"river: {home} taken out (no such river)")
                elif names(path, text) & (held(river_texts[river]) | {key(n) for n in added[river]}):
                    said.append(f"river: {home} taken out (already held there)")
                else:
                    added[river].append(stem)
                    said.append(f"river: {home} taken out, held in {river}")
                continue
            if name == "task" and value(lines) == "todo":
                todos.append(stem)
                count("task")
                said.append(f"task: todo taken out, a row on daily/{today}.md")
                continue
            if name == "task":
                count("task done")
                said.append(f"task: {value(lines)} taken out")
                continue
            if name == "done" and was_task:
                said.append(f"done: {value(lines)} taken out")
                continue
            if name == "snoozed_until":
                count("snoozed_until")
                when = value(lines)
                try:
                    until = datetime.datetime.fromisoformat(when)
                except ValueError:
                    until = None
                if until and until > now:
                    kept += [f"returns: {until.date().isoformat()}", "returns_to: Inbox"]
                    said.append(f"snoozed_until: {when} now returns: {until.date().isoformat()} to Inbox")
                else:
                    said.append(f"snoozed_until: {when} taken out (past)")
                continue
            kept += lines
        new = join(kept, body)
        if new != text:
            write(path, new, "; ".join(said) or "import fields taken out")

    for river, stems in added.items():
        if not stems:
            continue
        text = river_texts[river]
        if text and not text.endswith("\n"):
            text += "\n"
        write(river, text + "".join(f"- [[{stem}]]\n" for stem in stems), f"holds {len(stems)} more: {', '.join(stems)}")

    if todos:
        day = f"daily/{today}.md"
        existing = read(day) if os.path.exists(os.path.join(root, day)) else ""
        fields, body = split(existing)
        rows = "".join(f"- [ ] [[{stem}]]\n" for stem in todos)
        new = join(fields, rows + body) if fields is not None else rows + existing
        write(day, new, f"{len(todos)} to-do notes as rows")

    wiki = os.path.join(root, "wiki")
    if os.path.isdir(wiki):
        print(f"wiki/: removed ({len(os.listdir(wiki))} files)")
        if not args.dry_run:
            shutil.rmtree(wiki)

    print("fields: " + ", ".join(f"{k} {v}" for k, v in sorted(counts.items())))


if __name__ == "__main__":
    main()
