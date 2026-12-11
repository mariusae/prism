import Prism
import PrismEmblem
import SwiftUI

/// What a query river asks, as its editor has it: a form over the
/// query's own lines. What the form has no place for is kept as written.
struct QuerySpec: Equatable {
    enum Sort: String, CaseIterable, Identifiable {
        case newestChanged = "-modified", oldestChanged = "modified", newestCreated = "-created", oldestCreated = "created", title = "title"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .newestChanged: return "Newest Changed"
            case .oldestChanged: return "Oldest Changed"
            case .newestCreated: return "Newest Created"
            case .oldestCreated: return "Oldest Created"
            case .title: return "Title"
            }
        }
    }

    enum Want: String, CaseIterable, Identifiable {
        case any, only, not
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    /// The kinds a note can be asked to be, or not to be: what `is:` takes.
    static let kinds: [(key: String, name: String)] = [
        ("task", "To-Dos"), ("archived", "Archived"), ("note", "Notes"), ("day", "Days"), ("week", "Weeks"),
    ]

    var sort = Sort.newestChanged
    var kinds: [String: Want] = [:]
    var tags: [String] = []
    var notTags: [String] = []
    var linksTo = ""
    var saying = ""
    /// `modified:` — `today`, `yesterday`, `7 days`: changed since then.
    var changed = ""
    var limit: Int?
    /// Lines the form has no place for.
    var other: [String] = []

    init() {}

    /// Reads a query's body.
    init(body: String) {
        for line in body.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                other.append(line)
                continue
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let listed = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            switch key {
            case "sort": if let known = Sort(rawValue: value.lowercased()) { sort = known } else { other.append(line) }
            case "tag": tags.append(contentsOf: listed)
            case "not tag": notTags.append(contentsOf: listed)
            case "is": for kind in listed { kinds[kind.lowercased()] = .only }
            case "is not": for kind in listed { kinds[kind.lowercased()] = .not }
            case "links to" where linksTo.isEmpty: linksTo = value
            case "text" where saying.isEmpty: saying = value
            case "modified" where changed.isEmpty: changed = value.lowercased()
            case "limit": limit = Int(value)
            default: other.append(line)
            }
        }
    }

    /// A name for a river of this query, when none is given: what it asks
    /// for — its kinds, its tags, the note it links to, its words — or, asking
    /// for nothing in particular, what it is sorted by.
    var suggestedName: String {
        var parts: [String] = Self.kinds.filter { kinds[$0.key] == .only }.map(\.name)
        parts += Self.kinds.filter { kinds[$0.key] == .not }.map { "Not \($0.name)" }
        parts += tags.map { "#\($0)" }
        let link = linksTo.trimmingCharacters(in: .whitespaces)
        if !link.isEmpty { parts.append("Linking to \(link)") }
        let words = saying.trimmingCharacters(in: .whitespaces)
        if !words.isEmpty { parts.append("“\(words)”") }
        if let when = changedWords { parts.append(when) }
        return parts.isEmpty ? sort.label : parts.joined(separator: ", ")
    }

    /// The query's body: a clause a line.
    var body: String {
        var lines: [String] = []
        for tag in tags { lines.append("tag: \(tag)") }
        for tag in notTags { lines.append("not tag: \(tag)") }
        // In the order they are listed, so that the same form writes the same lines.
        let known = Self.kinds.map(\.key)
        for key in known + kinds.keys.filter({ !known.contains($0) }).sorted() {
            switch kinds[key] {
            case .only: lines.append("is: \(key)")
            case .not: lines.append("is not: \(key)")
            default: break
            }
        }
        if !linksTo.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("links to: \(linksTo.trimmingCharacters(in: .whitespaces))") }
        if !saying.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("text: \(saying.trimmingCharacters(in: .whitespaces))") }
        if !changed.isEmpty { lines.append("modified: \(changed)") }
        lines.append(contentsOf: other)
        lines.append("sort: \(sort.rawValue)")
        if let limit, limit > 0 { lines.append("limit: \(limit)") }
        return lines.joined(separator: "\n")
    }

    /// `modified:`, in words: "Changed Today", "Changed in the Last 7 Days".
    var changedWords: String? {
        switch changed {
        case "": return nil
        case "today": return "Changed Today"
        case "yesterday": return "Changed Since Yesterday"
        default:
            let count = Int(changed.split(separator: " ").first ?? "") ?? 0
            return count == 1 ? "Changed Today" : count > 1 ? "Changed in the Last \(count) Days" : "Changed \(changed)"
        }
    }

    /// What it finds, in a few words.
    var summary: String {
        var parts: [String] = []
        if !tags.isEmpty { parts.append("Tagged " + tags.joined(separator: ", ")) }
        let name = { (key: String) in Self.kinds.first { $0.key == key }?.name ?? key.capitalized }
        let only = kinds.filter { $0.value == .only }.keys.sorted().map(name)
        let not = kinds.filter { $0.value == .not }.keys.sorted().map(name)
        if !only.isEmpty { parts.append(only.joined(separator: ", ")) }
        if !not.isEmpty { parts.append("Not " + not.joined(separator: ", ")) }
        if !notTags.isEmpty { parts.append("Not tagged " + notTags.joined(separator: ", ")) }
        if !linksTo.isEmpty { parts.append("Linking to \(linksTo)") }
        if !saying.isEmpty { parts.append("Saying “\(saying)”") }
        if let when = changedWords { parts.append(when) }
        if parts.isEmpty { parts.append("All notes") }
        parts.append(sort.label)
        return parts.joined(separator: " · ")
    }
}

#if os(macOS)
/// Over a query river's cards: what it finds, said in words, a click
/// away from its settings.
struct QueryRiverHeader: View {
    let store: GraphStore
    let river: River
    @State private var isHovered = false

    var body: some View {
        Button { store.queryAsk = .edit(river) } label: {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 13, weight: .medium)).foregroundStyle(river.emblem.color?.color ?? Color.inkSecondary)
                Text(store.querySummary(of: river)).font(.callout).foregroundStyle(Color.inkSecondary).lineLimit(1)
                Spacer(minLength: 8)
                if river.foundTotal > river.found.count + river.hidden.count {
                    Text("\(river.found.count) of \(river.foundTotal)").font(.caption).monospacedDigit().foregroundStyle(Color.inkFaint)
                } else {
                    Text("\(river.all.count)").font(.caption).monospacedDigit().foregroundStyle(Color.inkFaint)
                }
                Text("Edit").font(.callout.weight(.medium)).foregroundStyle(Color.inkAccent)
            }
            .padding(.leading, Measures.margin)
            .padding(.trailing, Measures.cardTrailing)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Measures.cardRadius, style: .continuous).fill(Color.inkPaper.opacity(isHovered ? 1 : 0.7)))
            .contentShape(RoundedRectangle(cornerRadius: Measures.cardRadius))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Edit what the river finds, and how it orders it")
    }
}

#endif

/// A query river's settings: its name, icon and colour; how it sorts;
/// what it finds, from where, and what not.
struct QueryRiverEditor: View {
    let store: GraphStore
    let ask: GraphStore.QueryAsk
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var icon: String?
    @State private var color: String?
    @State private var spec = QuerySpec()
    @State private var choosesLook = false
    @State private var allTags: [TagCount] = []
    @State private var limitText = ""
    /// The name last chosen from those offered: nothing more is offered for it.
    @State private var pickedLink = ""

    /// The notes whose names begin with what is typed as a note to link to.
    private var linkOffers: [PageInfo] {
        let typed = spec.linksTo.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, typed != pickedLink else { return [] }
        return ((try? store.engine.complete(typed: typed, limit: 6)) ?? []).filter { (Prism.linkName(path: $0.path) ?? $0.title) != typed }
    }

    private var river: River? {
        if case .edit(let river) = ask { return river }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Button { choosesLook = true } label: { EmblemView(Emblem(title: name.isEmpty ? "Query" : name, icon: icon, color: color), size: 28) }
                            .buttonStyle(.plain)
                            .popover(isPresented: $choosesLook, arrowEdge: .bottom) { EmblemPicker(title: name.isEmpty ? "Query" : name, icon: $icon, color: $color) }
                            .help("Choose an icon and a colour")
                        TextField("Title", text: $name, prompt: Text(spec.suggestedName)).labelsHidden()
                    }
                }
                Section {
                    Picker("Sort", selection: $spec.sort) { ForEach(QuerySpec.Sort.allCases) { Text($0.label).tag($0) } }
                }
                Section("Kinds of Notes") {
                    ForEach(QuerySpec.kinds, id: \.key) { kind in
                        let picker = Picker(kind.name, selection: Binding(get: { spec.kinds[kind.key] ?? .any }, set: { spec.kinds[kind.key] = $0 == .any ? nil : $0 })) {
                            ForEach(QuerySpec.Want.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        #if os(iOS)
                        // A segmented picker in a form on the phone shows no name: the kind's, over it.
                        VStack(alignment: .leading, spacing: 8) {
                            Text(kind.name)
                            picker.labelsHidden()
                        }
                        .padding(.vertical, 2)
                        #else
                        picker
                        #endif
                    }
                }
                Section {
                    named("Tagged") { tags("Tagged", $spec.tags) }
                    named("Excluding Tags") { tags("Excluding Tags", $spec.notTags) }
                    named("Linking To") { TextField("Linking To", text: $spec.linksTo, prompt: Text("A note's name")) }
                    // Names of notes, as they are typed: one clicked is the one meant.
                    let offered = linkOffers
                    if !offered.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(offered, id: \.path) { page in
                                    Button {
                                        spec.linksTo = Prism.linkName(path: page.path) ?? page.title
                                        pickedLink = spec.linksTo
                                    } label: {
                                        HStack(spacing: 4) {
                                            EmblemView(store.emblem(page), size: 12, style: .plain, quiet: Color.inkSecondary)
                                            Text(page.label).lineLimit(1)
                                        }
                                        .font(.system(size: 12))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.inkAccent.opacity(0.12)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    named("Saying") { TextField("Saying", text: $spec.saying, prompt: Text("Words it has")) }
                    named("At Most") { TextField("At Most", text: $limitText, prompt: Text("\(GraphStore.foundLimit)")) }
                } header: {
                    Text("From")
                } footer: {
                    Text("Only: notes of every kind marked so. Not: no note of any kind marked so. Tagged: with every tag listed.")
                }
                if !spec.other.isEmpty {
                    Section("Also Asked") {
                        Text(spec.other.joined(separator: "\n")).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
                Section {
                    LabeledContent("Finds", value: finds)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(river == nil ? "Create" : "Done") { finish() }
                    .keyboardShortcut(.defaultAction)

            }
            .padding(14)
        }
        #if os(macOS)
        .frame(width: 500, height: 680)
        #endif
        .onAppear(perform: start)
        .onChange(of: limitText) { _, text in spec.limit = Int(text.trimmingCharacters(in: .whitespaces)) }
    }

    /// Tags, as written — and a menu of those there are, to add from.
    /// A field with its name beside it. The Mac's form shows a field's own
    /// name; the phone's shows only what is written in it, or its prompt.
    @ViewBuilder private func named<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        #if os(iOS)
        LabeledContent(title) { content().multilineTextAlignment(.trailing) }
        #else
        content()
        #endif
    }

    private func tags(_ title: String, _ chosen: Binding<[String]>) -> some View {
        HStack {
            TextField(title, text: Binding(get: { chosen.wrappedValue.joined(separator: ", ") }, set: { chosen.wrappedValue = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }), prompt: Text("None"))
            Menu {
                ForEach(allTags.prefix(40), id: \.tag) { item in
                    let has = chosen.wrappedValue.contains { $0.caseInsensitiveCompare(item.tag) == .orderedSame }
                    Button {
                        if has { chosen.wrappedValue.removeAll { $0.caseInsensitiveCompare(item.tag) == .orderedSame } } else { chosen.wrappedValue.append(item.tag) }
                    } label: { Label("\(item.tag)  (\(item.pages))", systemImage: has ? "checkmark" : "tag") }
                }
            } label: { Image(systemName: "tag") }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose from the tags there are")
        }
    }

    private var finds: String {
        let found = store.count(spec.body)
        return "\(found) \(found == 1 ? "note" : "notes")"
    }

    private func start() {
        allTags = (try? store.engine.tags()) ?? []
        guard let river else { return }
        name = river.name ?? ""
        icon = river.icon
        color = river.color
        spec = QuerySpec(body: river.query ?? "sort: -modified")
        limitText = spec.limit.map(String.init) ?? ""
    }

    /// The name given — or, none given, one from what the query asks for,
    /// apart from the rivers there are already.
    private var chosenName: String {
        let typed = name.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { return typed }
        if let river, let own = river.name { return own }
        let base = spec.suggestedName
        let taken = Set(store.savedRivers.map { $0.name.lowercased() })
        var made = base
        var count = 2
        while taken.contains(made.lowercased()) {
            made = "\(base) \(count)"
            count += 1
        }
        return made
    }

    private func finish() {
        let name = chosenName
        if let river {
            river.query = spec.body
            river.icon = icon
            river.color = color
            if river.name != name { store.rename(river, to: name) } else { store.rememberRivers() }
            store.find(for: river)
        } else {
            store.newQueryRiver(name: name, query: spec.body, icon: icon, color: color)
        }
        dismiss()
    }
}
