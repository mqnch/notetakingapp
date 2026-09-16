import SwiftUI

struct SearchView: View {
    @ObservedObject var store: FileStore
    @Binding var isPresented: Bool
    @State private var query = ""
    @State private var results: [Note] = []
    @FocusState private var queryFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search notes…", text: $query)
                    .textFieldStyle(.plain)
                    .focused($queryFocused)
                    .onSubmit { openFirst() }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)

            Divider()

            if results.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "Type to search" : "No matches",
                    systemImage: "magnifyingglass",
                    description: Text(query.isEmpty
                        ? "Search note titles and contents."
                        : "Try a different query.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(results) { note in
                    Button {
                        store.openNote(note.url)
                        isPresented = false
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.title)
                                .font(.headline)
                            Text(note.relativePath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(width: 480, height: 360)
        .onAppear {
            results = store.notes
            queryFocused = true
        }
        .onChange(of: query) { _, newValue in
            results = store.search(query: newValue)
        }
    }

    private func openFirst() {
        guard let first = results.first else { return }
        store.openNote(first.url)
        isPresented = false
    }
}

struct QuickOpenView: View {
    @ObservedObject var store: FileStore
    @Binding var isPresented: Bool
    @State private var query = ""
    @FocusState private var queryFocused: Bool

    private var filtered: [Note] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return store.notes }
        return store.notes.filter { $0.relativePath.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "doc.text.magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Go to note…", text: $query)
                    .textFieldStyle(.plain)
                    .focused($queryFocused)
                    .onSubmit { openFirst() }
            }
            .padding(12)

            Divider()

            List(filtered.prefix(40)) { note in
                Button {
                    store.openNote(note.url)
                    isPresented = false
                } label: {
                    Text(note.relativePath)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 420, height: 300)
        .onAppear { queryFocused = true }
    }

    private func openFirst() {
        guard let first = filtered.first else { return }
        store.openNote(first.url)
        isPresented = false
    }
}
