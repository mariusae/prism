#if os(iOS)
import Prism
import PrismEditor
import PrismEmblem
import SwiftUI
import UIKit

/// The Rivers page — the phone's sidebar and ⌘K at once, under the
/// river: it slides away to show it. With nothing typed: Today, Inbox
/// and Pinned, then the rivers not saved, then the rivers in the order
/// they are dragged into on the Mac, then what was written last. At its
/// foot, where the thumb is, the field that finds a note or names a new
/// one; `#tag` lists a tag's notes, `is:task` what is to do. Over the
/// river instead, the keyboard up, when a note is to be found or added.
struct StartPage: View {
    let store: GraphStore
    let mode: PhoneState.Start
    let state: PhoneState
    /// Under the river, as the list of rivers; not laid over it.
    var embedded = false
    @Environment(\.dismiss) private var dismiss

    /// Back to the river: slid back over this page, or this page put away.
    private func done() {
        if embedded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            typed = ""
            withAnimation(.snappy(duration: 0.3)) { state.showsRivers = false }
        } else {
            dismiss()
        }
    }
    /// What the page opens with typed — "is:task", from the to-dos widget.
    static let seedKey = "WeftStartSeed"
    @State private var typed = ""
    /// Putting the rivers in order: each row with a handle, dragged.
    @State private var reordering = false
    /// The rivers in the order being made, while a handle is dragged.
    @State private var order: [String] = []
    @State private var dragging: String?
    @State private var dragStart = 0
    @State private var dragShift: CGFloat = 0
    @State private var rowHeight: CGFloat = 46
    @State private var pages: [PageInfo] = []
    @State private var tasks: [TaskInfo] = []
    @State private var names: [PageInfo] = []
    @State private var hits: [SearchHit] = []
    /// The PDFs saying it.
    @State private var papers: [SearchHit] = []
    @FocusState private var typing: Bool

    private var tag: String? { asked.hasPrefix("#") ? String(asked.dropFirst()).trimmingCharacters(in: .whitespaces) : nil }
    private var asksTasks: Bool { asked.replacingOccurrences(of: " ", with: "").lowercased().hasPrefix("is:task") }

    private var asked: String { typed.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !asked.isEmpty { finding } else { home }
                }
                // Each its own list: a row of one is never kept to stand for a row of another.
                .id(asked.isEmpty ? "home" : "finding")
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom) { field }
        .background(Color.inkPage.ignoresSafeArea())
        .foregroundStyle(Color.inkText)
        .task(id: store.indexRevision) { load() }
        .onChange(of: typed) { _, _ in find() }
        .onAppear {
            if let seed = UserDefaults.standard.string(forKey: Self.seedKey) {
                UserDefaults.standard.removeObject(forKey: Self.seedKey)
                typed = seed
            }
            guard mode != .browse else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { typing = true }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.inkSecondary)
                TextField(mode == .add ? "Add a note to \(store.title(of: store.river))" : "Find a note, or name a new one", text: $typed)
                    .focused($typing)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { submit() }
                if !typed.isEmpty { Button { typed = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkFaint) }.buttonStyle(.plain) }
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .glassEffect(.regular.interactive(), in: .capsule)
            Button { done() } label: { Image(systemName: embedded ? "chevron.forward" : "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 48, height: 48) }
                .accessibilityLabel(embedded ? "Back to \(store.title(of: store.river))" : "Close")
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .foregroundStyle(Color.inkAccent)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    // MARK: Looking around

    @ViewBuilder private var home: some View {
        if let home = store.savedRivers.first(where: { $0.name == GraphStore.homeRiver }) { riverRow(home) }
        ForEach(GraphStore.firstRivers.dropFirst(), id: \.self) { name in
            if let saved = store.savedRivers.first(where: { $0.name == name }) { riverRow(saved) }
        }
        if !store.unsavedRivers.isEmpty {
            heading("Open")
            ForEach(store.unsavedRivers) { river in openRow(river) }
        }
        HStack {
            heading("Rivers")
            Spacer()
            if !store.otherSavedRivers.isEmpty {
                Button(reordering ? "Done" : "Edit") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.22)) { reordering.toggle() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.inkAccent)
                .padding(.horizontal, 8).padding(.top, 18).padding(.bottom, 2)
            }
        }
        if reordering {
            let names = dragging == nil ? store.otherSavedRivers.map(\.name) : order
            ForEach(names, id: \.self) { name in
                if let saved = store.savedRivers.first(where: { $0.name == name }) { reorderRow(saved, in: names) }
            }
        } else {
            ForEach(store.otherSavedRivers) { saved in riverRow(saved, movable: true) }
        }
        listRow("New River", Emblem(symbol: "plus"), quiet: true) {
            store.newRiver()
            done()
        }
        listRow("New Query River", Emblem(symbol: "line.3.horizontal.decrease.circle"), quiet: true) {
            done()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { store.queryAsk = .new }
        }
        if !pages.isEmpty {
            heading("Recent")
            ForEach(pages, id: \.path) { page in pageRow(page) }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(Color.inkSecondary)
            .padding(.horizontal, 8).padding(.top, 18).padding(.bottom, 2)
    }

    private func riverRow(_ saved: SavedRiverInfo, movable: Bool = false) -> some View {
        let emblem = GraphStore.riverEmblem(name: saved.name, title: saved.name, icon: saved.icon, color: saved.color)
        return listRow(saved.name, emblem, detail: saved.cards > 0 ? "\(saved.cards)" : nil, isShown: store.shownPlace == .saved(saved.name)) {
            store.openSaved(saved.name)
            done()
        }
        // Held and dragged onto another river: put before it, on every device.
        .draggable(RiverName(name: saved.name)) {
            Label(saved.name, systemImage: "line.3.horizontal").padding(8).background(.regularMaterial, in: Capsule())
        }
        .dropDestination(for: RiverName.self) { dropped, _ in
            guard movable, let name = dropped.first?.name, name != saved.name else { return false }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.snappy(duration: 0.25)) { store.moveSavedRiver(name, before: saved.name) }
            return true
        }
        .contextMenu {
            Button("Open", systemImage: "arrow.up.forward.square") { store.openSaved(saved.name); done() }
            Button("Copy Link", systemImage: "link") { UIPasteboard.general.string = "[[rivers/\(saved.name)]]" }
            if movable {
                Button("Move Up", systemImage: "arrow.up") { withAnimation(.snappy(duration: 0.25)) { store.moveSavedRiver(saved.name, by: -1) } }
                Button("Move Down", systemImage: "arrow.down") { withAnimation(.snappy(duration: 0.25)) { store.moveSavedRiver(saved.name, by: 1) } }
            }
            Button("Delete River", systemImage: "trash", role: .destructive) { store.deleteSaved(saved.name) }
        }
    }

    /// A river not saved: in italics, as a thing in passing is; saved by naming it.
    private func openRow(_ river: River) -> some View {
        listRow(store.title(of: river), store.emblem(of: river), isShown: store.shownPlace == .open(river.id), italic: true) {
            store.show(.open(river.id))
            done()
        }
        .contextMenu {
            Button("Name and Save…", systemImage: "square.and.arrow.down") {
                store.show(.open(river.id))
                state.name = ""
                state.naming = river
            }
            Button("Close River", systemImage: "xmark", role: .destructive) {
                if let index = store.rivers.firstIndex(where: { $0.id == river.id }) { withAnimation(.snappy(duration: 0.25)) { store.closeRiver(at: index) } }
            }
        }
    }

    /// A river while the rivers are put in order: its handle dragged up or down.
    private func reorderRow(_ saved: SavedRiverInfo, in names: [String]) -> some View {
        let isDragged = dragging == saved.name
        return HStack(spacing: 12) {
            EmblemView(saved.emblem, size: 26, quiet: Color.inkSecondary).frame(width: 28)
            Text(saved.name).font(.system(size: 17)).lineLimit(1).foregroundStyle(Color.inkText)
            Spacer(minLength: 8)
            Image(systemName: "line.3.horizontal").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.inkSecondary)
                .frame(width: 44, height: 28)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { drag in
                            if dragging == nil {
                                order = names
                                dragStart = names.firstIndex(of: saved.name) ?? 0
                                dragging = saved.name
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            }
                            let steps = Int((drag.translation.height / rowHeight).rounded())
                            let to = min(max(dragStart + steps, 0), order.count - 1)
                            if let from = order.firstIndex(of: saved.name), from != to {
                                withAnimation(.snappy(duration: 0.18)) { order.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to) }
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                            dragShift = drag.translation.height - CGFloat(to - dragStart) * rowHeight
                        }
                        .onEnded { _ in
                            let made = order
                            withAnimation(.snappy(duration: 0.2)) {
                                dragShift = 0
                                dragging = nil
                            }
                            store.orderSavedRivers(made)
                        }
                )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.inkCard.opacity(isDragged ? 1 : 0)).shadow(color: .black.opacity(isDragged ? 0.18 : 0), radius: 8, y: 2))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if $0 > 20 { rowHeight = $0 } }
        .offset(y: isDragged ? dragShift : 0)
        .zIndex(isDragged ? 1 : 0)
    }

    private func listRow(_ title: String, _ emblem: Emblem, detail: String? = nil, isShown: Bool = false, quiet: Bool = false, italic: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                EmblemView(emblem, size: 26, quiet: isShown ? Color.inkAccent : Color.inkSecondary).frame(width: 28)
                Text(title).font(.system(size: 17, weight: isShown ? .semibold : .regular)).italic(italic).lineLimit(1)
                    .foregroundStyle(quiet || (italic && !isShown) ? Color.inkSecondary : Color.inkText)
                Spacer(minLength: 8)
                if let detail { Text(detail).font(.system(size: 15)).monospacedDigit().foregroundStyle(Color.inkSecondary) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.inkAccent.opacity(isShown ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    private func taskRow(_ task: TaskInfo) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { _ = try? store.engine.setTask(path: task.path, row: task.row, text: task.text, done: true); find() } label: {
                Image(systemName: "circle").font(.system(size: 19)).foregroundStyle(Color.inkSecondary)
            }
            .buttonStyle(.plain)
            Button { open(path: task.path, title: nil) } label: {
                Text(inlinePlainText(text: task.text)).font(.system(size: 17)).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private func empty(_ said: String) -> some View {
        Text(said).foregroundStyle(Color.inkSecondary).frame(maxWidth: .infinity).padding(.top, 60)
    }

    private func pageRow(_ page: PageInfo, snippet: String? = nil, named: Bool = false) -> some View {
        Button { open(path: page.path, title: page.title) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                EmblemView(snippet == nil || named ? store.emblem(page) : Emblem(symbol: "text.magnifyingglass"), size: 24, style: .plain, quiet: Color.inkSecondary)
                    .frame(width: 28)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.emblem(page).caption(GraphStore.shown(page))).font(.system(size: 17)).lineLimit(1)
                    if let snippet {
                        Text(snippet).font(.system(size: 14)).foregroundStyle(Color.inkSecondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if snippet == nil || named, let modified = page.modified {
                    Text(Date(timeIntervalSince1970: TimeInterval(modified)), format: .relative(presentation: .named)).font(.system(size: 13)).foregroundStyle(Color.inkFaint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    // MARK: Finding

    @ViewBuilder private var finding: some View {
        if asksTasks {
            ForEach(Array(tasks.enumerated()), id: \.offset) { _, task in taskRow(task) }
            if tasks.isEmpty { empty("Nothing to do") }
        } else if let tag {
            ForEach(names, id: \.path) { page in pageRow(page) }
            if names.isEmpty { empty(tag.isEmpty ? "Type a tag" : "No notes tagged #\(tag)") }
        } else {
            words
        }
    }

    @ViewBuilder private var words: some View {
        // A day or a week asked for in words: today, last tuesday, next week, Jan 3.
        if let when = store.spoken(asked) {
            Button { open(name: when.name) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: "calendar").font(.system(size: 17)).foregroundStyle(Color.inkSecondary).frame(width: 28)
                    Text(when.said).font(.system(size: 17)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(when.name).font(.system(size: 13)).foregroundStyle(Color.inkFaint)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        // Notes of one title are told apart by their files' names.
        let shared = store.sharedTitles(among: names)
        ForEach(names, id: \.path) { page in pageRow(page, snippet: shared.contains(page.title) ? linkName(path: page.path) : nil, named: true) }
        if !store.leadsSomewhere(asked) {
            Button {
                withAnimation(.snappy(duration: 0.28)) { _ = store.newPage(title: asked) }
                done()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.inkAccent).frame(width: 28)
                    Text("New Note “\(asked)”").font(.system(size: 17))
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        let text = hits.filter { hit in !names.contains { $0.path == hit.path } && !Papers.isPaper(hit.asset ?? "") }
        if !text.isEmpty {
            Text("IN TEXT").font(.caption.weight(.semibold)).foregroundStyle(Color.inkSecondary).padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 2)
            ForEach(text, id: \.path) { hit in
                if let page = (try? store.engine.page(path: hit.path)) ?? nil {
                    pageRow(page, snippet: hit.snippet.replacingOccurrences(of: "\n", with: " "))
                }
            }
        }
        if !papers.isEmpty {
            Text("IN PDFS").font(.caption.weight(.semibold)).foregroundStyle(Color.inkSecondary).padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 2)
            ForEach(papers, id: \.asset) { hit in
                Button { open(paper: hit) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        EmblemView(Emblem(symbol: "doc.richtext"), size: 24, style: .plain, quiet: Color.inkSecondary)
                            .frame(width: 28)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hit.title).font(.system(size: 17)).lineLimit(1)
                            Text(hit.snippet).font(.system(size: 14)).foregroundStyle(Color.inkSecondary).lineLimit(2)
                        }
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func load() {
        pages = (try? store.engine.runQuery(body: "is not: day\nis not: week\nsort: -modified\nlimit: 12", this: nil).pages) ?? []
    }

    private func find() {
        guard !asked.isEmpty else {
            names = []
            hits = []
            papers = []
            return
        }
        if asksTasks {
            tasks = (try? store.engine.openTasks()) ?? []
            return
        }
        if let tag {
            names = tag.isEmpty ? [] : ((try? store.engine.runQuery(body: "tag: \(tag)\nsort: -modified\nlimit: 100", this: nil).pages) ?? [])
            hits = []
            papers = []
            return
        }
        names = (try? store.engine.complete(typed: asked, limit: 8)) ?? []
        hits = (try? store.engine.search(typed: asked, limit: 12)) ?? []
        papers = (try? store.engine.searchPapers(typed: asked, limit: 6)) ?? []
    }

    private func submit() {
        guard !asked.isEmpty else { return }
        if let when = store.spoken(asked) { return open(name: when.name) }
        if let first = names.first { return open(path: first.path, title: first.title) }
        withAnimation(.snappy(duration: 0.28)) { store.open(name: asked, after: store.river.selected) }
        done()
    }

    /// Goes to the page a name leads to: a day's, a week's.
    private func open(name: String) {
        withAnimation(.snappy(duration: 0.28)) { store.open(name: name, after: store.river.selected) }
        done()
    }

    /// A PDF, where it says what was typed — once this page has gone: two things can't be put over the river at once.
    private func open(paper hit: SearchHit) {
        let asked = asked
        done()
        DispatchQueue.main.asyncAfter(deadline: .now() + (embedded ? 0.35 : 0.6)) { store.look(atPaper: hit, finding: asked) }
    }

    private func open(path: String, title: String?) {
        let title = title ?? store.title(of: path)
        withAnimation(.snappy(duration: 0.28)) { store.show(path: path, title: title, after: store.river.selected) }
        done()
    }
}

/// Settings: how notes are set, who is signed in, and what syncing has been doing.
struct PhoneSettings: View {
    let store: GraphStore
    private let account = Account.shared
    @Environment(\.dismiss) private var dismiss

    private static var faces: [(face: EditorFace, name: String)] { EditorFace.available.map { ($0, TextSettings.name(for: $0)) } }
    private static let clock: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm:ss"
        return format
    }()

    var body: some View {
        NavigationStack {
            Form {
                Section("Text") {
                    Picker("Typeface", selection: Binding(get: { TextSettings.face }, set: { TextSettings.face = $0 })) {
                        ForEach(Self.faces, id: \.face) { Text($0.name).tag($0.face) }
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Text("A").font(.system(size: 13))
                        Slider(value: Binding(get: { Double(TextSettings.size) }, set: { TextSettings.size = CGFloat($0) }), in: Double(TextSettings.range.lowerBound)...Double(TextSettings.range.upperBound), step: 1)
                        Text("A").font(.system(size: 22))
                    }
                    Text("Notes are set like this, at \(Int(TextSettings.size)) points.").font(TextSettings.font(TextSettings.size))
                }
                Section("Account") {
                    if account.isSignedIn {
                        LabeledContent("GitHub", value: account.login ?? "Signed in")
                        if let install = account.installURL { Link("Choose Repositories on GitHub…", destination: install) }
                        Button("Sign Out and Leave This Graph", role: .destructive) {
                            dismiss()
                            PhoneSession.shared.leave()
                        }
                    } else if account.isAvailable {
                        Button("Sign In to GitHub…") { account.signIn { PhoneSession.shared.reopen() } }
                    } else {
                        Text("This build names no GitHub App.").foregroundStyle(.secondary)
                    }
                }
                Section("Sync") {
                    LabeledContent("Graph", value: store.root.lastPathComponent)
                    LabeledContent("Remote", value: store.remote ?? "None")
                    LabeledContent("Last sync", value: store.lastSync.map { $0.formatted(date: .omitted, time: .standard) } ?? "None yet")
                    LabeledContent("Relay", value: relaySaid)
                    LabeledContent("Last push heard", value: store.lastPush.map { $0.formatted(date: .omitted, time: .standard) } ?? "None")
                    Button("Sync Now") { store.syncNow() }.disabled(store.isSyncing)
                    NavigationLink("Log") { log }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var relaySaid: String {
        switch store.relay {
        case .off: return "Not listening"
        case .connecting: return "Connecting…"
        case .listening: return "Listening"
        case .waiting(let reason): return "Waiting: \(reason)"
        }
    }

    private var log: some View {
        List(store.log.reversed()) { line in
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Self.clock.string(from: line.at))  \(line.kind)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                Text(line.text).font(.caption.monospaced()).foregroundStyle(line.text.contains("FAILED") || line.text.contains("Could not") ? Color.red : Color.primary)
            }
        }
        .navigationTitle("Sync Log")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Copy") { UIPasteboard.general.string = store.log.map { "\(Self.clock.string(from: $0.at)) \($0.kind) \($0.text)" }.joined(separator: "\n") }
            }
        }
    }
}
#endif
