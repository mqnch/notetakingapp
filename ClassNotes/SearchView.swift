import SwiftUI
import AppKit

/// One note that matched a search, with a few lines showing where.
struct SearchResult: Identifiable {
    struct Snippet: Hashable {
        let before: String
        let match: String
        let after: String
        let line: Int
    }

    let note: Note
    let titleMatches: Bool
    let matchCount: Int
    let snippets: [Snippet]
    var id: URL { note.url }
}

/// Note contents held in memory for search. A file is read again only when
/// its modification date changes, so each keystroke costs a `stat` per note
/// and a scan of text already in memory — no disk reads.
final class NoteSearchIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [URL: (modified: Date, text: String)] = [:]

    func search(_ query: String, in notes: [Note], openNote: (url: URL, text: String)?) -> [SearchResult] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var results: [SearchResult] = []

        for note in notes {
            let titleMatches = terms.allSatisfy { note.relativePath.range(of: $0, options: options) != nil }
            let text = openNote?.url == note.url ? openNote?.text : contents(of: note.url)
            var count = 0
            var snippets: [SearchResult.Snippet] = []
            if let text {
                // The whole query as typed finds phrases; failing that, every
                // word somewhere in the note still counts as a match.
                let phrase = query.trimmingCharacters(in: .whitespaces)
                var cursor = text.startIndex
                while count < 99, let found = text.range(of: phrase, options: options, range: cursor..<text.endIndex) {
                    count += 1
                    if snippets.count < 3 { snippets.append(Self.snippet(for: found, in: text)) }
                    cursor = found.upperBound
                }
                if count == 0, terms.count > 1,
                   terms.allSatisfy({ text.range(of: $0, options: options) != nil }),
                   let first = text.range(of: terms[0], options: options) {
                    count = 1
                    snippets.append(Self.snippet(for: first, in: text))
                }
            }
            if titleMatches || count > 0 {
                results.append(SearchResult(note: note, titleMatches: titleMatches, matchCount: count, snippets: snippets))
            }
        }

        return results.sorted {
            if $0.titleMatches != $1.titleMatches { return $0.titleMatches }
            if $0.matchCount != $1.matchCount { return $0.matchCount > $1.matchCount }
            return $0.note.lastModified > $1.note.lastModified
        }
    }

    /// Reads every note once so the first search is as fast as the rest.
    func warm(_ notes: [Note]) {
        for note in notes { _ = contents(of: note.url) }
    }

    private func contents(of url: URL) -> String? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        lock.lock()
        if let cached = cache[url], cached.modified == modified {
            lock.unlock()
            return cached.text
        }
        lock.unlock()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        lock.lock()
        cache[url] = (modified, text)
        lock.unlock()
        return text
    }

    private static func snippet(for range: Range<String.Index>, in text: String) -> SearchResult.Snippet {
        let lineStart = text[..<range.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[range.upperBound...].firstIndex(of: "\n") ?? text.endIndex
        var before = String(text[lineStart..<range.lowerBound])
        before = String(before.drop { " \t-*>#".contains($0) })
        if before.count > 40 { before = "…" + before.suffix(40) }
        var after = String(text[range.upperBound..<lineEnd])
        if after.count > 90 { after = after.prefix(90) + "…" }
        let line = text[..<lineStart].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        return .init(before: before, match: String(text[range]), after: after, line: line)
    }
}

/// The search box in the middle of the header. It only opens the search
/// panel; typing happens there, below the title bar.
struct SearchLauncher: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                Text("Search notes")
                    .font(.system(size: 13))
                Spacer(minLength: 8)
                Text("⌃F")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 11)
            .frame(width: 380, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(isHovered ? 0.11 : 0.07))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .overlay(ToolTip(text: "Search note titles and contents (⌃F)"))
    }
}

/// Search panel that drops down from the top middle of the window, like
/// VS Code's quick open. Empty, it lists recent notes.
struct SearchPanel: View {
    @ObservedObject var store: FileStore
    @Binding var isPresented: Bool
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var highlighted = 0
    @State private var isSearching = false
    @FocusState private var fieldFocused: Bool
    private static let index = NoteSearchIndex()

    var body: some View {
        ZStack(alignment: .top) {
            // Clicking anywhere else closes the panel.
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search notes by title or contents", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .focused($fieldFocused)
                        .onSubmit { open(highlightedResult) }
                        .onKeyPress(.downArrow) { move(1) }
                        .onKeyPress(.upArrow) { move(-1) }
                        .onKeyPress(.escape) {
                            close()
                            return .handled
                        }
                    if isSearching {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 40)

                Divider()
                resultsList
            }
            .frame(width: 560)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12))
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        }
        .onAppear {
            results = recentNotes
            let notes = store.notes
            let index = Self.index
            Task.detached(priority: .utility) { index.warm(notes) }
            DispatchQueue.main.async { fieldFocused = true }
        }
        .task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else {
                results = recentNotes
                highlighted = 0
                return
            }
            // Wait for a pause in typing before scanning.
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            isSearching = true
            let notes = store.notes
            let open = store.selectedNoteURL.map { (url: $0, text: store.editorText) }
            let index = Self.index
            let found = await Task.detached(priority: .userInitiated) {
                index.search(trimmed, in: notes, openNote: open)
            }.value
            isSearching = false
            guard !Task.isCancelled else { return }
            results = found
            highlighted = 0
        }
    }

    private var recentNotes: [SearchResult] {
        store.notes
            .sorted { $0.lastModified > $1.lastModified }
            .prefix(8)
            .map { SearchResult(note: $0, titleMatches: false, matchCount: 0, snippets: []) }
    }

    private var highlightedResult: SearchResult? {
        results.indices.contains(highlighted) ? results[highlighted] : nil
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard !results.isEmpty else { return .ignored }
        highlighted = min(max(0, highlighted + delta), min(results.count, 60) - 1)
        return .handled
    }

    private func close() {
        isPresented = false
    }

    private func open(_ result: SearchResult?) {
        guard let result else { return }
        store.openNote(result.note.url)
        close()
        if let match = result.snippets.first?.match {
            // Let the editor load the note before asking it to find the match.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                NotificationCenter.default.post(name: .classNotesRevealText, object: match)
            }
        }
    }

    @ViewBuilder
    private var resultsList: some View {
        if results.isEmpty {
            Text(isSearching ? "Searching…" : (query.isEmpty ? "No notes yet" : "No matches"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(18)
        } else {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("Recent")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(results.prefix(60).enumerated()), id: \.element.id) { offset, result in
                            row(result, isHighlighted: offset == highlighted)
                                .id(offset)
                                .onTapGesture { open(result) }
                                .onHover { if $0 { highlighted = offset } }
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: highlighted) { _, value in
                    proxy.scrollTo(value)
                }
            }
            Divider()
            Text(footer)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
        }
    }

    private var footer: String {
        let keys = "↑↓ to choose · ↩ to open · esc to close"
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return keys }
        return "\(results.count) \(results.count == 1 ? "note" : "notes") · " + keys
    }

    private func row(_ result: SearchResult, isHighlighted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(result.note.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if !result.note.folder.isEmpty {
                    Text(result.note.folder)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if result.matchCount > 0 {
                    Text(result.matchCount >= 99 ? "99+" : "\(result.matchCount)")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(result.snippets.prefix(2), id: \.self) { snippet in
                (Text(snippet.before).foregroundColor(.secondary)
                    + Text(snippet.match).foregroundColor(.primary).bold()
                    + Text(snippet.after).foregroundColor(.secondary))
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .padding(.leading, 17)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHighlighted ? Color.accentColor.opacity(0.3) : Color.clear)
        )
        .contentShape(Rectangle())
    }
}
