import SwiftUI
import AppKit
import UniformTypeIdentifiers

private enum SidebarMotion {
    static let folder = Animation.snappy(duration: 0.2, extraBounce: 0)
    static let chevron = Animation.snappy(duration: 0.16, extraBounce: 0)
    static let highlight = Animation.easeOut(duration: 0.08)
    static let drag = Animation.easeOut(duration: 0.08)

    static var folderContents: AnyTransition {
        .opacity
    }
}

struct SidebarView: View {
    @ObservedObject var store: FileStore
    @Binding var selectedItem: SidebarItem?
    @Binding var isCollapsed: Bool
    var onNewNote: () -> Void
    var onNewFolder: () -> Void
    var onRequestRenameNote: (Note) -> Void
    var onRequestRenameFolder: (String) -> Void
    var onRequestDeleteNote: (Note) -> Void
    var onRequestDeleteFolder: (String) -> Void

    @State private var expandedFolders: Set<String> = []
    @State private var knownFolderPaths: Set<String> = []
    @State private var dropHighlight: DropHighlight?
    @StateObject private var dragGhost = SidebarDragGhost()

    var body: some View {
        VStack(spacing: 0) {
            sectionHeader
                .contentShape(Rectangle())
                .onDrop(of: [.json], delegate: rootDropDelegate)

            if store.rootURL == nil {
                emptyState
            } else {
                fileList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(AppTheme.sidebar)
        .animation(SidebarMotion.highlight, value: dropHighlight)
        .onAppear {
            syncFolderExpansion(isInitial: true)
            restoreOpenNoteSelection()
        }
        .onDisappear {
            dragGhost.complete()
            dropHighlight = nil
        }
        .onChange(of: dragGhost.payload) { _, payload in
            if payload == nil {
                dropHighlight = nil
            }
        }
        .onChange(of: store.folders) { _, _ in
            syncFolderExpansion(isInitial: false)
        }
        .onChange(of: selectedItem) { _, newValue in
            switch newValue {
            case .note(let url):
                if !urlsEqual(store.selectedNoteURL, url) {
                    store.openNote(url)
                }
            case .folder(let path):
                expandFolderPath(path)
            case .root, .none:
                break
            }
        }
        .onChange(of: store.selectedNoteURL) { _, url in
            if url != nil {
                restoreOpenNoteSelection()
            } else if case .note = selectedItem {
                selectedItem = .root
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 24)
            if isCollapsed {
                Button {
                    store.pickNotesFolder()
                } label: {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Choose Notes Folder…")
            } else {
                Text("No Folder")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Button("Choose Notes Folder…") {
                    store.pickNotesFolder()
                }
                .buttonStyle(.link)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var fileList: some View {
        ScrollView {
            VStack(alignment: isCollapsed ? .center : .leading, spacing: 2) {
                ForEach(store.folders) { folder in
                    FolderBranch(
                        folder: folder,
                        depth: 0,
                        proxy: treeProxy
                    )
                }

                ForEach(store.notes.filter { $0.folder.isEmpty }) { note in
                    noteRow(note, depth: 0)
                }
            }
            .padding(.horizontal, isCollapsed ? 8 : 12)
            .padding(.vertical, 8)
            // Inside the scroll view, so it can find it.
            .background(OverlayScrollers())

            Color.clear
                .frame(maxWidth: .infinity)
                .frame(minHeight: 64)
                .contentShape(Rectangle())
                .onTapGesture { selectedItem = .root }
                .onDrop(of: [.json], delegate: rootDropDelegate)
        }
    }

    private var treeProxy: SidebarTreeProxy {
        SidebarTreeProxy(
            isCollapsed: isCollapsed,
            expandedFolders: expandedFolders,
            selectedItem: selectedItem,
            dropHighlight: dropHighlight,
            draggingPayload: dragGhost.payload,
            onToggleFolder: toggleFolder,
            onSelectItem: { selectedItem = $0 },
            onRenameFolder: onRequestRenameFolder,
            onDeleteFolder: onRequestDeleteFolder,
            onRenameNote: onRequestRenameNote,
            onDeleteNote: onRequestDeleteNote,
            onRevealNote: { store.revealInFinder($0.url) },
            beginDrag: beginDrag,
            makeDropDelegate: dropDelegate,
            isNoteSelected: isNoteSelected
        )
    }

    private var sectionHeader: some View {
        HStack(spacing: isCollapsed ? 0 : 8) {
            collapseButton

            Button {
                selectedItem = .root
            } label: {
                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Select root — drop items here to move them out of folders")
            .opacity(isCollapsed ? 0 : 1)
            .frame(maxWidth: isCollapsed ? 0 : .infinity)
            .clipped()
            .allowsHitTesting(!isCollapsed)

            newFolderButton
                .opacity(isCollapsed ? 0 : 1)
                .frame(width: isCollapsed ? 0 : 22)
                .clipped()
                .allowsHitTesting(!isCollapsed)
            newNoteButton
                .opacity(isCollapsed ? 0 : 1)
                .frame(width: isCollapsed ? 0 : 22)
                .clipped()
                .allowsHitTesting(!isCollapsed)
        }
        .padding(.horizontal, isCollapsed ? 0 : 12)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: isCollapsed ? .center : .leading)
        .background(headerDropBackground)
        .overlay { headerDropOverlay }
    }

    private var collapseButton: some View {
        Button {
            withAnimation(SidebarCollapse.animation) {
                isCollapsed.toggle()
            }
        } label: {
            Image(systemName: isCollapsed ? "chevron.right" : "sidebar.leading")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isCollapsed ? "Open Sidebar (⌘\\)" : "Collapse Sidebar (⌘\\)")
        .accessibilityLabel(isCollapsed ? "Open Sidebar" : "Collapse Sidebar")
    }

    private var newFolderButton: some View {
        Button(action: onNewFolder) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("New Folder")
        .disabled(store.rootURL == nil)
    }

    private var newNoteButton: some View {
        Button(action: onNewNote) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("New Note")
        .disabled(store.rootURL == nil)
    }

    private var headerDropBackground: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(dropHighlight == .root ? Color.accentColor.opacity(0.18) : Color.clear)
            .padding(.horizontal, isCollapsed ? 4 : 8)
    }

    @ViewBuilder
    private var headerDropOverlay: some View {
        if dropHighlight == .root {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.5)
                .padding(.horizontal, isCollapsed ? 4 : 8)
                .padding(.vertical, 4)
        }
    }

    private var headerTitle: String {
        store.rootURL?.lastPathComponent ?? "Notes"
    }

    @ViewBuilder
    private func noteRow(_ note: Note, depth: Int) -> some View {
        let path = note.url.standardizedFileURL.path
        NoteSidebarRow(
            note: note,
            depth: depth,
            isSelected: isNoteSelected(note),
            isDropTarget: dropHighlight == .note(path),
            isCollapsed: isCollapsed,
            isDragSource: dragGhost.payload?.kind == .note && dragGhost.payload?.identifier == path,
            onSelect: { selectedItem = .note(note.url) },
            onRename: { onRequestRenameNote(note) },
            onDelete: { onRequestDeleteNote(note) },
            onReveal: { store.revealInFinder(note.url) }
        )
        .onDrag {
            beginDrag(
                SidebarDragPayload(kind: .note, identifier: path),
                icon: "doc.text",
                title: note.title
            )
        } preview: {
            Color.clear.frame(width: 1, height: 1)
        }
        .onDrop(of: [.json], delegate: dropDelegate(into: note.folder, highlight: .note(path)))
    }

    private func toggleFolder(_ path: String) {
        withAnimation(SidebarMotion.folder) {
            if expandedFolders.contains(path) {
                expandedFolders.remove(path)
            } else {
                expandedFolders.insert(path)
            }
        }
    }

    private func syncFolderExpansion(isInitial: Bool) {
        let current = allFolderPaths(in: store.folders)
        let newcomers = current.subtracting(knownFolderPaths)

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if isInitial || knownFolderPaths.isEmpty {
                expandedFolders.formUnion(store.folders.map(\.path))
            } else {
                for path in newcomers {
                    expandedFolders.insert(path)
                    var parent = (path as NSString).deletingLastPathComponent
                    while !parent.isEmpty {
                        expandedFolders.insert(parent)
                        let next = (parent as NSString).deletingLastPathComponent
                        if next == parent { break }
                        parent = next
                    }
                }
            }

            expandedFolders.formIntersection(current)
            knownFolderPaths = current
        }
    }

    private func allFolderPaths(in folders: [NoteFolder]) -> Set<String> {
        var paths = Set<String>()
        func walk(_ folders: [NoteFolder]) {
            for folder in folders {
                paths.insert(folder.path)
                walk(folder.children)
            }
        }
        walk(folders)
        return paths
    }

    private func restoreOpenNoteSelection() {
        guard let url = store.selectedNoteURL else { return }
        if case let .note(current) = selectedItem, urlsEqual(current, url) {
            expandParents(of: url, animated: false)
            return
        }
        selectedItem = .note(url)
        expandParents(of: url, animated: false)
    }

    private func isNoteSelected(_ note: Note) -> Bool {
        if case let .note(url) = selectedItem {
            return urlsEqual(url, note.url)
        }
        return false
    }

    private func urlsEqual(_ lhs: URL?, _ rhs: URL) -> Bool {
        guard let lhs else { return false }
        return lhs.standardizedFileURL.path == rhs.standardizedFileURL.path
    }

    private func expandParents(of url: URL, animated: Bool = true) {
        guard let root = store.rootURL else { return }
        let parent = url.standardizedFileURL.deletingLastPathComponent()
        let rootPath = root.standardizedFileURL.path
        guard parent.path != rootPath else { return }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard parent.path.hasPrefix(prefix) else { return }
        expandFolderPath(String(parent.path.dropFirst(prefix.count)), animated: animated)
    }

    private func expandFolderPath(_ path: String, animated: Bool = true) {
        guard !path.isEmpty else { return }
        var parts: [String] = []
        let apply = {
            for part in path.split(separator: "/") {
                parts.append(String(part))
                expandedFolders.insert(parts.joined(separator: "/"))
            }
        }
        if animated {
            withAnimation(SidebarMotion.folder, apply)
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, apply)
        }
    }

    private var rootDropDelegate: SidebarRowDropDelegate {
        dropDelegate(into: "", highlight: .root)
    }

    private func dropDelegate(into destFolder: String, highlight: DropHighlight) -> SidebarRowDropDelegate {
        SidebarRowDropDelegate(
            destFolder: destFolder,
            highlight: highlight,
            dropHighlight: $dropHighlight,
            draggingPayload: $dragGhost.payload,
            isValid: { canAcceptDrop(into: $0) },
            perform: { payload, dest in
                performMove(payload, into: dest)
            }
        )
    }

    private func canAcceptDrop(into destFolder: String) -> Bool {
        guard let dragging = dragGhost.payload else { return true }
        switch dragging.kind {
        case .note:
            guard let note = note(matching: dragging.identifier) else { return false }
            return store.canMoveNote(note, toFolder: destFolder)
        case .folder:
            return store.canMoveFolder(path: dragging.identifier, toParent: destFolder)
        }
    }

    private func note(matching identifier: String) -> Note? {
        store.notes.first {
            $0.url.standardizedFileURL.path == identifier || $0.url.path == identifier
        }
    }

    private func beginDrag(_ payload: SidebarDragPayload, icon: String, title: String) -> NSItemProvider {
        dragGhost.show(payload: payload, icon: icon, title: title)

        if let data = try? JSONEncoder().encode(payload) {
            return NSItemProvider(item: data as NSData, typeIdentifier: UTType.json.identifier)
        }
        return NSItemProvider()
    }

    @discardableResult
    private func performMove(_ item: SidebarDragPayload, into destFolder: String) -> Bool {
        dropHighlight = nil
        dragGhost.dismissPreview()
        defer { dragGhost.complete() }

        switch item.kind {
        case .note:
            guard let note = note(matching: item.identifier) else {
                return false
            }
            guard store.canMoveNote(note, toFolder: destFolder) else { return false }
            var movedURL: URL?
            withAnimation(SidebarMotion.folder) {
                movedURL = store.moveNote(note, toFolder: destFolder)
                if let movedURL {
                    selectedItem = .note(movedURL)
                    expandFolderPath(destFolder)
                }
            }
            return movedURL != nil

        case .folder:
            let oldPath = item.identifier
            guard store.canMoveFolder(path: oldPath, toParent: destFolder) else { return false }
            var newPath: String?
            withAnimation(SidebarMotion.folder) {
                newPath = store.moveFolder(path: oldPath, toParent: destFolder)
                if let newPath {
                    remapSelectionAfterFolderMove(from: oldPath, to: newPath)
                    remapExpanded(from: oldPath, to: newPath)
                    expandFolderPath(destFolder)
                    expandedFolders.insert(newPath)
                }
            }
            return newPath != nil
        }
    }

    private func remapSelectionAfterFolderMove(from oldPath: String, to newPath: String) {
        switch selectedItem {
        case .folder(let path) where path == oldPath:
            selectedItem = .folder(newPath)
        case .folder(let path) where path.hasPrefix(oldPath + "/"):
            selectedItem = .folder(newPath + path.dropFirst(oldPath.count))
        default:
            break
        }
    }

    private func remapExpanded(from oldPath: String, to newPath: String) {
        let affected = expandedFolders.filter { $0 == oldPath || $0.hasPrefix(oldPath + "/") }
        for path in affected {
            expandedFolders.remove(path)
            if path == oldPath {
                expandedFolders.insert(newPath)
            } else {
                expandedFolders.insert(newPath + path.dropFirst(oldPath.count))
            }
        }
    }
}

// MARK: - Drag payload

struct SidebarDragPayload: Codable, Transferable, Hashable {
    enum Kind: String, Codable {
        case note
        case folder
    }

    var kind: Kind
    var identifier: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

private enum DropHighlight: Equatable {
    case root
    case folder(String)
    case note(String)
}

private struct SidebarRowDropDelegate: DropDelegate {
    let destFolder: String
    let highlight: DropHighlight
    @Binding var dropHighlight: DropHighlight?
    @Binding var draggingPayload: SidebarDragPayload?
    var isValid: (String) -> Bool
    var perform: (SidebarDragPayload, String) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        draggingPayload != nil || info.hasItemsConforming(to: [.json])
    }

    func dropEntered(info: DropInfo) {
        guard isValid(destFolder) else {
            dropHighlight = nil
            return
        }
        dropHighlight = highlight
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let allowed = isValid(destFolder)
        dropHighlight = allowed ? highlight : nil
        return DropProposal(operation: allowed ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) {
        if dropHighlight == highlight {
            dropHighlight = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        dropHighlight = nil
        if let dragging = draggingPayload {
            return perform(dragging, destFolder)
        }

        guard let provider = info.itemProviders(for: [.json]).first else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.json.identifier) { data, _ in
            guard let data,
                  let payload = try? JSONDecoder().decode(SidebarDragPayload.self, from: data) else { return }
            DispatchQueue.main.async {
                _ = perform(payload, destFolder)
            }
        }
        return true
    }
}

// MARK: - Tree

private struct SidebarTreeProxy {
    var isCollapsed: Bool
    var expandedFolders: Set<String>
    var selectedItem: SidebarItem?
    var dropHighlight: DropHighlight?
    var draggingPayload: SidebarDragPayload?
    var onToggleFolder: (String) -> Void
    var onSelectItem: (SidebarItem) -> Void
    var onRenameFolder: (String) -> Void
    var onDeleteFolder: (String) -> Void
    var onRenameNote: (Note) -> Void
    var onDeleteNote: (Note) -> Void
    var onRevealNote: (Note) -> Void
    var beginDrag: (SidebarDragPayload, String, String) -> NSItemProvider
    var makeDropDelegate: (String, DropHighlight) -> SidebarRowDropDelegate
    var isNoteSelected: (Note) -> Bool
}

private struct FolderBranch: View {
    let folder: NoteFolder
    let depth: Int
    let proxy: SidebarTreeProxy

    private var isExpanded: Bool {
        proxy.expandedFolders.contains(folder.path)
    }

    private var isDraggingThisFolder: Bool {
        proxy.draggingPayload?.kind == .folder && proxy.draggingPayload?.identifier == folder.path
    }

    var body: some View {
        VStack(alignment: proxy.isCollapsed ? .center : .leading, spacing: 2) {
            FolderSidebarRow(
                folder: folder,
                depth: depth,
                isExpanded: isExpanded,
                isSelected: proxy.selectedItem == .folder(folder.path),
                isDropTarget: proxy.dropHighlight == .folder(folder.path),
                isCollapsed: proxy.isCollapsed,
                isDragSource: false,
                onToggle: { proxy.onToggleFolder(folder.path) },
                onSelect: { proxy.onSelectItem(.folder(folder.path)) },
                onRename: { proxy.onRenameFolder(folder.path) },
                onDelete: { proxy.onDeleteFolder(folder.path) }
            )
            .onDrag {
                proxy.beginDrag(
                    SidebarDragPayload(kind: .folder, identifier: folder.path),
                    isExpanded ? "folder.fill" : "folder",
                    folder.name
                )
            } preview: {
                Color.clear.frame(width: 1, height: 1)
            }
            .onDrop(of: [.json], delegate: proxy.makeDropDelegate(folder.path, .folder(folder.path)))

            if isExpanded {
                VStack(alignment: proxy.isCollapsed ? .center : .leading, spacing: 2) {
                    ForEach(folder.children) { child in
                        FolderBranch(folder: child, depth: depth + 1, proxy: proxy)
                    }
                    ForEach(folder.notes) { note in
                        nestedNote(note)
                    }
                }
                .transition(SidebarMotion.folderContents)
            }
        }
        .clipped()
        .animation(SidebarMotion.folder, value: isExpanded)
        .opacity(isDraggingThisFolder ? 0.35 : 1)
        .animation(SidebarMotion.drag, value: isDraggingThisFolder)
    }

    @ViewBuilder
    private func nestedNote(_ note: Note) -> some View {
        let path = note.url.standardizedFileURL.path
        NoteSidebarRow(
            note: note,
            depth: depth + 1,
            isSelected: proxy.isNoteSelected(note),
            isDropTarget: proxy.dropHighlight == .note(path),
            isCollapsed: proxy.isCollapsed,
            isDragSource: proxy.draggingPayload?.kind == .note && proxy.draggingPayload?.identifier == path,
            onSelect: { proxy.onSelectItem(.note(note.url)) },
            onRename: { proxy.onRenameNote(note) },
            onDelete: { proxy.onDeleteNote(note) },
            onReveal: { proxy.onRevealNote(note) }
        )
        .onDrag {
            proxy.beginDrag(
                SidebarDragPayload(kind: .note, identifier: path),
                "doc.text",
                note.title
            )
        } preview: {
            Color.clear.frame(width: 1, height: 1)
        }
        .onDrop(of: [.json], delegate: proxy.makeDropDelegate(note.folder, .note(path)))
    }
}

private struct FolderSidebarRow: View {
    let folder: NoteFolder
    let depth: Int
    let isExpanded: Bool
    let isSelected: Bool
    let isDropTarget: Bool
    var isCollapsed = false
    var isDragSource = false
    var onToggle: () -> Void
    var onSelect: () -> Void
    var onRename: () -> Void
    var onDelete: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(SidebarMotion.chevron, value: isExpanded)
                    .frame(width: 22, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Collapse" : "Expand")
            .frame(width: isCollapsed ? 0 : 22)
            .opacity(isCollapsed ? 0 : 1)
            .clipped()
            .allowsHitTesting(!isCollapsed)

            HStack(spacing: isCollapsed ? 0 : 6) {
                Image(systemName: isExpanded ? "folder.fill" : "folder")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)

                Text(folder.name)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .opacity(isCollapsed ? 0 : 1)
                    .frame(maxWidth: isCollapsed ? 0 : .infinity, alignment: .leading)
                    .clipped()
            }
            .padding(.trailing, isCollapsed ? 0 : 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .onTapGesture {
                onSelect()
                if !isExpanded {
                    onToggle()
                }
            }
        }
        .padding(.leading, isCollapsed ? 0 : CGFloat(depth) * 14 + 6)
        .padding(.horizontal, isCollapsed ? 0 : 4)
        .frame(width: isCollapsed ? 32 : nil, alignment: .center)
        .frame(maxWidth: isCollapsed ? 32 : .infinity, alignment: isCollapsed ? .center : .leading)
        .background(rowBackground)
        .overlay(rowHighlight)
        .opacity(isDragSource ? 0.35 : 1)
        .animation(SidebarMotion.drag, value: isDragSource)
        .contextMenu {
            Button(isExpanded ? "Collapse" : "Expand") { onToggle() }
            Divider()
            Button("Rename…") { onRename() }
            Button("Move to Trash", role: .destructive) { onDelete() }
        }
        .help(folderHelp)
    }

    private var folderHelp: String {
        if isDropTarget { return "Move into “\(folder.name)”" }
        if isCollapsed { return folder.name }
        return "Drag to move this folder"
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(isDropTarget ? Color.accentColor.opacity(0.22) : (isSelected ? SidebarColors.selection : Color.clear))
    }

    private var rowHighlight: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(isDropTarget ? Color.accentColor.opacity(0.7) : Color.clear, lineWidth: 1.5)
    }
}

private struct NoteSidebarRow: View {
    let note: Note
    let depth: Int
    let isSelected: Bool
    let isDropTarget: Bool
    var isCollapsed = false
    var isDragSource = false
    var onSelect: () -> Void
    var onRename: () -> Void
    var onDelete: () -> Void
    var onReveal: () -> Void

    var body: some View {
        HStack(spacing: isCollapsed ? 0 : 6) {
            Color.clear
                .frame(width: isCollapsed ? 0 : 16, height: 22)
            Image(systemName: "doc.text")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
            Text(note.title)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .opacity(isCollapsed ? 0 : 1)
                .frame(maxWidth: isCollapsed ? 0 : .infinity, alignment: .leading)
                .clipped()
        }
        .padding(.leading, isCollapsed ? 0 : CGFloat(depth) * 14 + 6)
        .padding(.trailing, isCollapsed ? 0 : 10)
        .padding(.vertical, 6)
        .frame(width: isCollapsed ? 32 : nil, alignment: .center)
        .frame(maxWidth: isCollapsed ? 32 : .infinity, alignment: isCollapsed ? .center : .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDropTarget ? Color.accentColor.opacity(0.18) : (isSelected ? SidebarColors.selection : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isDropTarget ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .opacity(isDragSource ? 0.35 : 1)
        .animation(SidebarMotion.drag, value: isDragSource)
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button("Rename…") { onRename() }
            Button("Reveal in Finder") { onReveal() }
            Divider()
            Button("Move to Trash", role: .destructive) { onDelete() }
        }
        .help(noteHelp)
    }

    private var noteHelp: String {
        if isDropTarget { return "Move here (same folder)" }
        if isCollapsed { return note.title }
        return "Drag to move this note"
    }
}

private struct SidebarDragPreview: View {
    let icon: String
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
    }
}

enum SidebarColors {
    static var selection: Color { AppTheme.selection }
}

// MARK: - Instant drag ghost

@MainActor
private final class SidebarDragGhost: ObservableObject {
    @Published var payload: SidebarDragPayload?

    private var panel: NSPanel?
    private var monitor: Any?
    private var followTimer: Timer?
    private var isShowing = false

    func show(payload: SidebarDragPayload, icon: String, title: String) {
        self.payload = payload
        hidePanel()
        isShowing = true

        let preview = SidebarDragPreview(icon: icon, title: title)
            .frame(maxWidth: 240)
            .fixedSize()
        let hosting = NSHostingView(rootView: preview)
        hosting.frame.origin = .zero
        let size = hosting.fittingSize
        hosting.frame.size = size

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.draggingWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.hasShadow = true
        panel.contentView = hosting
        self.panel = panel
        move(to: NSEvent.mouseLocation)
        panel.orderFrontRegardless()
        hideSystemDragImage()
        startFollowing()
        installMonitor()
    }

    func complete() {
        isShowing = false
        payload = nil
        hidePanel()
        stopFollowing()
        removeMonitor()
    }

    func dismissPreview() {
        isShowing = false
        hidePanel()
        stopFollowing()
        removeMonitor()
    }

    private func hidePanel() {
        panel?.animationBehavior = .none
        panel?.orderOut(nil)
        panel = nil
    }

    private func startFollowing() {
        stopFollowing()
        // Drag sessions run the loop in event-tracking mode, so a default-mode
        // timer and local mouseDragged monitors never fire. Poll the cursor instead.
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.move(to: NSEvent.mouseLocation)
            self.hideSystemDragImage()
            if self.isShowing, NSEvent.pressedMouseButtons & (1 << 0) == 0 {
                self.hidePanel()
                self.stopFollowing()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if self.isShowing {
                        self.complete()
                    }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        followTimer = timer
        move(to: NSEvent.mouseLocation)
    }

    private func stopFollowing() {
        followTimer?.invalidate()
        followTimer = nil
    }

    private func move(to point: NSPoint) {
        guard let panel else { return }
        let origin = origin(for: point, size: panel.frame.size)
        var frame = panel.frame
        guard frame.origin != origin else { return }
        frame.origin = origin
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        panel.setFrame(frame, display: true)
        NSAnimationContext.endGrouping()
    }

    private func origin(for point: NSPoint, size: NSSize) -> NSPoint {
        NSPoint(x: point.x + 14, y: point.y - size.height - 6)
    }

    private func hideSystemDragImage() {
        let draggingLevel = Int(CGWindowLevelForKey(.draggingWindow))
        guard let panel else { return }
        for window in NSApp.windows {
            guard window !== panel else { continue }
            guard window.level.rawValue == draggingLevel else { continue }
            window.animationBehavior = .none
            window.alphaValue = 0
        }
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseUp:
                self.hidePanel()
                self.stopFollowing()
                self.removeMonitor()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if self.isShowing {
                        self.complete()
                    }
                }
            case .keyDown where event.keyCode == 53:
                self.complete()
            default:
                break
            }
            return event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        followTimer?.invalidate()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}
