import Foundation
import Prism

/// A note being written: the engine's `NoteEditor` and when to save it —
/// a moment after writing pauses, or when it is left — and what to do when
/// its file changes underneath: taken at once when nothing is unsaved;
/// else the engine merges the two at the next save.
@MainActor
public final class Draft {
    public let path: String
    public private(set) var editor: NoteEditor
    /// Whether the file is there: a day not yet written in is not, until something is.
    public private(set) var exists = false
    public private(set) var isConflicted = false
    /// The note read again from its file: cards showing it load it anew.
    public var onReload: (() -> Void)?

    private unowned let graph: Graph
    /// The file as last read or written: what a save is merged from.
    private var base: String?
    private var unsaved = false
    private var pending: Task<Void, Never>?
    /// How long writing pauses before what was written is saved.
    public static var saveDelay: Duration = .milliseconds(700)

    init(graph: Graph, path: String) {
        self.graph = graph
        self.path = path
        let file = graph.read(path)
        exists = file != nil
        base = file
        editor = NoteEditor.open(source: file ?? "")
        isConflicted = file.map { conflictCount(source: $0) > 0 } ?? false
    }

    private func take(_ file: String) {
        editor = NoteEditor.open(source: file)
        isConflicted = conflictCount(source: file) > 0
    }

    /// The note changed in its editor: saved once writing pauses.
    public func changed() {
        unsaved = true
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Draft.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// What was written, written now: merged with what the file says, if
    /// it changed since it was read. A day with nothing in it is not made a file.
    public func saveNow() {
        pending?.cancel()
        pending = nil
        guard unsaved else { return }
        unsaved = false
        let text = editor.markdown()
        if !exists, editor.isBlank() { return }
        guard let saved = try? graph.engine.saveMerging(path: path, draft: text, base: base) else { return }
        exists = true
        base = saved.content
        isConflicted = saved.isConflicted
        if saved.content != text {
            take(saved.content)
            onReload?()
        }
    }

    /// The file changed underneath: taken at once when nothing is unsaved;
    /// else merged at the next save.
    func fileChanged() {
        guard !unsaved else { return }
        let file = graph.read(path)
        guard file != base else { return }
        exists = file != nil
        base = file
        take(file ?? "")
        onReload?()
    }
}
