import Foundation
import Prism

/// A note being written: the engine's `NoteEditor`, which holds its tree
/// of rows, its title and its fields, with what an app adds — when to
/// save (a moment after writing pauses, or when it is left), and what to
/// do when the file changes underneath: taken at once when nothing is
/// unsaved; else the engine merges the two at the next save.
@MainActor
public final class Draft {
    public let path: String
    /// The place in the note shown and written in, if only one is: a row,
    /// by its path in the note's body, with what is under it — as a card
    /// of what links to a page shows a place in a note. Nil: the whole note.
    public let place: [UInt32]?
    /// Whether the place is in the note no more, as last read: its card
    /// has nothing of its own to show.
    public private(set) var isPlaceGone = false
    public private(set) var editor: NoteEditor
    /// Whether the file is there: a day not yet written in is not, until something is.
    public private(set) var exists = false
    /// Moves whenever the note changes, by any hand.
    public private(set) var revision = 0
    public private(set) var isConflicted = false
    /// The note read again, from the file: views showing it load it anew.
    public var onReload: (() -> Void)?
    /// Written to the file.
    public var onSave: (() -> Void)?

    private let notebook: Notebook
    /// The file as last read or written: what a save is merged from.
    private var base: String?
    private var unsaved = false
    private var pending: Task<Void, Never>?
    /// How long writing pauses before what was written is saved.
    public static var saveDelay: Duration = .milliseconds(700)

    public init(notebook: Notebook, path: String, place: [UInt32]? = nil) {
        self.notebook = notebook
        self.path = path
        self.place = place
        editor = NoteEditor.open(source: "")
        read()
    }

    private func read() {
        let file = notebook.read(path)
        exists = file != nil
        base = file
        take(file ?? "")
    }

    private func take(_ file: String) {
        editor = NoteEditor.open(source: file)
        if let place { isPlaceGone = !editor.focusOnRow(row: place) }
        isConflicted = conflictCount(source: file) > 0
        revision += 1
    }

    public var markdown: String { editor.markdown() }
    public var isBlank: Bool { editor.isBlank() }

    /// The note changed in its editor: saved once writing pauses.
    public func changed() {
        revision += 1
        unsaved = true
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Draft.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// What was written, written to the file now: merged with what the
    /// file says, if it changed since it was read. A day's note with
    /// nothing in it is not made a file.
    public func saveNow() {
        pending?.cancel()
        pending = nil
        guard unsaved else { return }
        unsaved = false
        let text = editor.markdown()
        if !exists, editor.isBlank() { return }
        guard let saved = try? notebook.engine.saveMerging(path: path, draft: text, base: base) else { return }
        exists = true
        base = saved.content
        isConflicted = saved.isConflicted
        // Merged with another hand's: what the file now says is what is shown.
        if saved.content != text {
            take(saved.content)
            onReload?()
        }
        onSave?()
    }

    /// The file changed underneath: taken at once when nothing is unsaved;
    /// else merged at the next save.
    public func fileChanged() {
        guard !unsaved else { return }
        let file = notebook.read(path)
        guard file != base else { return }
        exists = file != nil
        base = file
        take(file ?? "")
        onReload?()
    }
}
