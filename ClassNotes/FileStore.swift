import Foundation
import AppKit
import UniformTypeIdentifiers

@MainActor
final class FileStore: ObservableObject {
    @Published private(set) var rootURL: URL?
    @Published private(set) var folders: [NoteFolder] = []
    @Published private(set) var notes: [Note] = []
    @Published var selectedNoteURL: URL?
    @Published var editorText: String = ""
    @Published var showPreview: Bool = {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "showPreview") == nil { return true }
        return defaults.bool(forKey: "showPreview")
    }() {
        didSet { UserDefaults.standard.set(showPreview, forKey: Self.showPreviewKey) }
    }
    @Published var errorMessage: String?
    @Published private(set) var hasUnsavedChanges = false

    private var bookmarkData: Data? {
        get { UserDefaults.standard.data(forKey: Self.bookmarkKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.bookmarkKey) }
    }

    private var lastOpenedNotePath: String? {
        get { UserDefaults.standard.string(forKey: Self.lastNoteKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastNoteKey) }
    }

    private var isAccessingSecurityScope = false
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var watchedDirectoryFD: Int32 = -1
    private var autosaveTask: Task<Void, Never>?
    private var isWriting = false
    private var loadedNoteURL: URL?
    private var diskText = ""

    private static let bookmarkKey = "notesRootBookmark"
    private static let lastNoteKey = "lastOpenedNotePath"
    private static let showPreviewKey = "showPreview"
    private static let autosaveDelayNanoseconds: UInt64 = 600_000_000

    init() {
        restoreBookmarkedFolder()
    }

    nonisolated deinit {
        // FD closed by DispatchSource cancel handler when possible.
    }

    // MARK: - Folder selection

    func pickNotesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = "Choose a folder for your class notes"
        panel.prompt = "Select"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        setRootFolder(url)
    }

    func setRootFolder(_ url: URL) {
        stopWatching()
        if isAccessingSecurityScope {
            rootURL?.stopAccessingSecurityScopedResource()
            isAccessingSecurityScope = false
        }

        do {
            let data = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            bookmarkData = data
            rootURL = url
            isAccessingSecurityScope = url.startAccessingSecurityScopedResource()
            refreshTree()
            startWatching()
            restoreLastOpenedNote()
        } catch {
            errorMessage = "Could not save folder access: \(error.localizedDescription)"
        }
    }

    private func restoreBookmarkedFolder() {
        guard let data = bookmarkData else { return }
        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if isStale {
                let refreshed = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                bookmarkData = refreshed
            }
            rootURL = url
            isAccessingSecurityScope = url.startAccessingSecurityScopedResource()
            refreshTree()
            startWatching()
            restoreLastOpenedNote()
        } catch {
            bookmarkData = nil
            errorMessage = "Could not restore notes folder. Please choose it again."
        }
    }

    private func restoreLastOpenedNote() {
        guard let last = lastOpenedNotePath, !last.isEmpty else { return }

        if let note = notes.first(where: { relativePath(from: $0.url) == last }) {
            openNote(note.url)
            return
        }

        guard let root = rootURL else { return }
        let url = root.appendingPathComponent(last)
        if FileManager.default.fileExists(atPath: url.path) {
            openNote(url)
        }
    }

    // MARK: - Tree / listing

    func refreshTree() {
        guard let root = rootURL else {
            folders = []
            notes = []
            return
        }

        let listed = listNotes(in: root, relativeFolder: "")
        notes = listed.notes.sorted { $0.relativePath.localizedCaseInsensitiveCompare($1.relativePath) == .orderedAscending }
        folders = listed.folders
    }

    private func listNotes(in directory: URL, relativeFolder: String) -> (folders: [NoteFolder], notes: [Note]) {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .nameKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [])
        }

        var childFolders: [NoteFolder] = []
        var localNotes: [Note] = []
        var allNotes: [Note] = []

        let sorted = contents.sorted {
            $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
        }

        for item in sorted {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if values?.isDirectory == true {
                // Image files live here; keep them out of the notes sidebar.
                if item.lastPathComponent.lowercased() == "attachments" {
                    continue
                }
                let childRel = relativeFolder.isEmpty ? item.lastPathComponent : "\(relativeFolder)/\(item.lastPathComponent)"
                let nested = listNotes(in: item, relativeFolder: childRel)
                let folder = NoteFolder(
                    name: item.lastPathComponent,
                    path: childRel,
                    notes: nested.notes.filter { $0.folder == childRel },
                    children: nested.folders
                )
                childFolders.append(folder)
                allNotes.append(contentsOf: nested.notes)
            } else if item.pathExtension.lowercased() == "md" {
                let title = item.deletingPathExtension().lastPathComponent
                let note = Note(
                    url: item,
                    title: title,
                    folder: relativeFolder,
                    lastModified: values?.contentModificationDate ?? Date.distantPast
                )
                localNotes.append(note)
                allNotes.append(note)
            }
        }

        return (childFolders, allNotes)
    }

    // MARK: - Open / save

    func openNote(_ url: URL) {
        autosaveTask?.cancel()
        saveIfNeededImmediately()

        let fileURL = url.standardizedFileURL
        do {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            loadedNoteURL = fileURL
            selectedNoteURL = fileURL
            editorText = text
            diskText = text
            hasUnsavedChanges = false
            rememberOpenedNote(fileURL)
        } catch {
            errorMessage = "Could not open note: \(error.localizedDescription)"
        }
    }

    func updateEditorText(_ text: String) {
        editorText = text
        hasUnsavedChanges = text != diskText
        if hasUnsavedChanges {
            scheduleAutosave()
        } else {
            autosaveTask?.cancel()
        }
    }

    /// Saves pasted or dropped images next to the open note and returns Markdown to insert.
    func importImages(_ imports: [ImageImport]) -> String? {
        guard selectedNoteURL != nil else {
            errorMessage = "Open a note before adding images."
            return nil
        }

        var lines: [String] = []
        for item in imports {
            do {
                lines.append(try importOneImage(item))
            } catch {
                errorMessage = "Could not add image: \(error.localizedDescription)"
            }
        }

        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n\n")
    }

    func appendMarkdown(_ snippet: String) {
        let insertion: String
        if editorText.isEmpty {
            insertion = snippet + "\n"
        } else if editorText.hasSuffix("\n\n") {
            insertion = editorText + snippet + "\n"
        } else if editorText.hasSuffix("\n") {
            insertion = editorText + "\n" + snippet + "\n"
        } else {
            insertion = editorText + "\n\n" + snippet + "\n"
        }
        updateEditorText(insertion)
    }

    private func importOneImage(_ item: ImageImport) throws -> String {
        guard let noteURL = selectedNoteURL else {
            throw CocoaError(.fileNoSuchFile)
        }

        let attachments = noteURL.deletingLastPathComponent()
            .appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)

        let destination: URL
        switch item {
        case .file(let source):
            let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension.lowercased()
            let base = sanitizedImageName(source.deletingPathExtension().lastPathComponent)
            destination = uniqueAttachmentURL(in: attachments, base: base, ext: ext)
            try copyImportedFile(from: source, to: destination)
        case .data(let data, let fileExtension, let suggestedName):
            let ext = fileExtension.isEmpty ? "png" : fileExtension.lowercased()
            let base = sanitizedImageName(suggestedName)
            destination = uniqueAttachmentURL(in: attachments, base: base, ext: ext)
            try data.write(to: destination, options: .atomic)
        }

        let alt = destination.deletingPathExtension().lastPathComponent
        return "![\(alt)](attachments/\(destination.lastPathComponent))"
    }

    private func copyImportedFile(from source: URL, to destination: URL) throws {
        let accessed = source.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                source.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            let data = try Data(contentsOf: source)
            try data.write(to: destination, options: .atomic)
        }
    }

    private func uniqueAttachmentURL(in directory: URL, base: String, ext: String) -> URL {
        var url = directory.appendingPathComponent("\(base).\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base)-\(counter).\(ext)")
            counter += 1
        }
        return url
    }

    private func sanitizedImageName(_ raw: String) -> String {
        let mapped = raw.map { character -> Character in
            if character.isLetter || character.isNumber || character == "." || character == "-" || character == "_" {
                return character
            }
            return "-"
        }
        var name = String(mapped)
        while name.contains("--") {
            name = name.replacingOccurrences(of: "--", with: "-")
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return name.isEmpty ? ImageImport.timestampedName() : name
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.autosaveDelayNanoseconds)
            guard !Task.isCancelled else { return }
            self?.saveIfNeededImmediately()
        }
    }

    /// Writes immediately if the editor has unsaved changes. Safe to call on quit,
    /// app switch, and note switches.
    func saveIfNeededImmediately() {
        autosaveTask?.cancel()
        guard let url = loadedNoteURL ?? selectedNoteURL else { return }
        guard editorText != diskText else {
            hasUnsavedChanges = false
            return
        }
        guard !isWriting else { return }

        do {
            isWriting = true
            defer { isWriting = false }
            try editorText.write(to: url, atomically: true, encoding: .utf8)
            diskText = editorText
            hasUnsavedChanges = false
        } catch {
            errorMessage = "Could not save note: \(error.localizedDescription)"
        }
    }

    // MARK: - Create / rename / delete

    func createNote(inFolder relativeFolder: String? = nil, named name: String? = nil) {
        guard let root = rootURL else {
            errorMessage = "Choose a notes folder first."
            return
        }

        saveIfNeededImmediately()

        let folderPath = relativeFolder ?? preferredFolderForNewNote()
        let directory = folderPath.isEmpty ? root : root.appendingPathComponent(folderPath, isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let baseName = name ?? defaultNoteName()
            var fileURL = directory.appendingPathComponent("\(baseName).md")
            var counter = 2
            while FileManager.default.fileExists(atPath: fileURL.path) {
                fileURL = directory.appendingPathComponent("\(baseName)-\(counter).md")
                counter += 1
            }

            let heading = fileURL.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "-", with: " ")
            let initial = "# \(heading)\n\n"
            try initial.write(to: fileURL, atomically: true, encoding: .utf8)
            refreshTree()
            openNote(fileURL)
        } catch {
            errorMessage = "Could not create note: \(error.localizedDescription)"
        }
    }

    func createFolder(named name: String, parentRelative: String? = nil) {
        guard let root = rootURL else {
            errorMessage = "Choose a notes folder first."
            return
        }

        let parent = parentRelative ?? preferredFolderForNewNote()
        let directory = parent.isEmpty
            ? root.appendingPathComponent(name, isDirectory: true)
            : root.appendingPathComponent(parent, isDirectory: true).appendingPathComponent(name, isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            refreshTree()
        } catch {
            errorMessage = "Could not create folder: \(error.localizedDescription)"
        }
    }

    func renameNote(_ note: Note, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let destination = note.url.deletingLastPathComponent()
            .appendingPathComponent("\(trimmed).md")

        do {
            saveIfNeededImmediately()
            try FileManager.default.moveItem(at: note.url, to: destination)
            if urlsMatch(selectedNoteURL, note.url) {
                loadedNoteURL = destination.standardizedFileURL
                selectedNoteURL = destination.standardizedFileURL
                rememberOpenedNote(destination)
            }
            refreshTree()
        } catch {
            errorMessage = "Could not rename note: \(error.localizedDescription)"
        }
    }

    func renameFolder(path: String, to newName: String) {
        guard let root = rootURL else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let source = root.appendingPathComponent(path, isDirectory: true)
        let destination = source.deletingLastPathComponent().appendingPathComponent(trimmed, isDirectory: true)

        do {
            saveIfNeededImmediately()
            try FileManager.default.moveItem(at: source, to: destination)
            if let selected = selectedNoteURL, selected.path.hasPrefix(source.path) {
                let suffix = String(selected.path.dropFirst(source.path.count))
                let newURL = destination.appendingPathComponent(String(suffix.dropFirst())).standardizedFileURL
                loadedNoteURL = newURL
                selectedNoteURL = newURL
                rememberOpenedNote(newURL)
            }
            refreshTree()
        } catch {
            errorMessage = "Could not rename folder: \(error.localizedDescription)"
        }
    }

    func deleteNote(_ note: Note) {
        do {
            if urlsMatch(selectedNoteURL, note.url) {
                autosaveTask?.cancel()
                clearOpenNote()
            }
            if lastOpenedNotePath == relativePath(from: note.url) {
                lastOpenedNotePath = nil
            }
            try FileManager.default.trashItem(at: note.url, resultingItemURL: nil)
            refreshTree()
        } catch {
            errorMessage = "Could not delete note: \(error.localizedDescription)"
        }
    }

    func deleteFolder(path: String) {
        guard let root = rootURL else { return }
        let url = root.appendingPathComponent(path, isDirectory: true)
        do {
            if let selected = selectedNoteURL, selected.path.hasPrefix(url.path + "/") || selected.path == url.path {
                autosaveTask?.cancel()
                if let last = lastOpenedNotePath, last == path || last.hasPrefix(path + "/") {
                    lastOpenedNotePath = nil
                }
                clearOpenNote()
            }
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            refreshTree()
        } catch {
            errorMessage = "Could not delete folder: \(error.localizedDescription)"
        }
    }

    // MARK: - Move

    func canMoveNote(_ note: Note, toFolder destFolder: String) -> Bool {
        note.folder != destFolder
    }

    func canMoveFolder(path: String, toParent destParent: String) -> Bool {
        guard !path.isEmpty else { return false }
        if destParent == path { return false }
        if destParent.hasPrefix(path + "/") { return false }
        return parentRelativePath(of: path) != destParent
    }

    @discardableResult
    func moveNote(_ note: Note, toFolder destFolder: String) -> URL? {
        guard canMoveNote(note, toFolder: destFolder) else { return nil }
        guard let destDir = urlForRelativeFolder(destFolder) else { return nil }

        saveIfNeededImmediately()

        do {
            isWriting = true
            defer { isWriting = false }
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let destination = uniqueURL(in: destDir, named: note.url.lastPathComponent, isDirectory: false)
            try FileManager.default.moveItem(at: note.url, to: destination)
            if urlsMatch(selectedNoteURL, note.url) || urlsMatch(loadedNoteURL, note.url) {
                let moved = destination.standardizedFileURL
                loadedNoteURL = moved
                selectedNoteURL = moved
                rememberOpenedNote(moved)
            }
            refreshTree()
            return destination
        } catch {
            errorMessage = "Could not move note: \(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func moveFolder(path: String, toParent destParent: String) -> String? {
        guard canMoveFolder(path: path, toParent: destParent) else { return nil }
        guard let root = rootURL else { return nil }
        guard let destDir = urlForRelativeFolder(destParent) else { return nil }

        let source = root.appendingPathComponent(path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }

        saveIfNeededImmediately()

        do {
            isWriting = true
            defer { isWriting = false }
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let destination = uniqueURL(in: destDir, named: source.lastPathComponent, isDirectory: true)
            try FileManager.default.moveItem(at: source, to: destination)
            remapOpenNote(fromDirectory: source, to: destination)
            refreshTree()
            return relativePath(from: destination)
        } catch {
            errorMessage = "Could not move folder: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - Search

    func search(query: String) -> [Note] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return notes }

        return notes.filter { note in
            if note.relativePath.localizedCaseInsensitiveContains(q) {
                return true
            }
            if let contents = try? String(contentsOf: note.url, encoding: .utf8) {
                return contents.localizedCaseInsensitiveContains(q)
            }
            return false
        }
    }

    /// Title/path filter only — does not read file contents.
    func findNotes(matching query: String) -> [Note] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return notes }
        return notes.filter { $0.relativePath.localizedCaseInsensitiveContains(q) }
    }

    // MARK: - Vault paths (notes shell)

    func listing(in relativeFolder: String) -> (folders: [NoteFolder], notes: [Note]) {
        if relativeFolder.isEmpty {
            return (folders, notes.filter(\.folder.isEmpty))
        }
        guard let folder = folder(at: relativeFolder) else { return ([], []) }
        return (folder.children, folder.notes)
    }

    func folder(at path: String) -> NoteFolder? {
        let parts = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        var level = folders
        var match: NoteFolder?
        for part in parts {
            guard let next = level.first(where: { $0.name.caseInsensitiveCompare(part) == .orderedSame }) else {
                return nil
            }
            match = next
            level = next.children
        }
        return match
    }

    func note(at path: String) -> Note? {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let withoutExt = Self.stripMarkdownExtension(trimmed)
        return notes.first { $0.relativePath.caseInsensitiveCompare(withoutExt) == .orderedSame }
    }

    func vaultItemExists(_ path: String) -> Bool {
        path.isEmpty || folder(at: path) != nil || note(at: path) != nil
    }

    func createFolderPath(_ relativePath: String) {
        guard let root = rootURL else {
            errorMessage = "Choose a notes folder first."
            return
        }

        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return }
        let directory = root.appendingPathComponent(trimmed, isDirectory: true)
        let rootPath = root.standardizedFileURL.path
        let destPath = directory.standardizedFileURL.path
        guard destPath == rootPath || destPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else {
            errorMessage = "Path is outside the notes folder."
            return
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            refreshTree()
        } catch {
            errorMessage = "Could not create folder: \(error.localizedDescription)"
        }
    }

    func consumeErrorMessage() -> String? {
        let message = errorMessage
        errorMessage = nil
        return message
    }

    static func stripMarkdownExtension(_ path: String) -> String {
        if path.lowercased().hasSuffix(".md") {
            return String(path.dropLast(3))
        }
        return path
    }

    // MARK: - Helpers

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openInDefaultEditor(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func urlForRelativeFolder(_ relative: String) -> URL? {
        guard let root = rootURL else { return nil }
        if relative.isEmpty { return root }
        return root.appendingPathComponent(relative, isDirectory: true)
    }

    func relativePath(from url: URL) -> String {
        guard let root = rootURL else { return url.lastPathComponent }
        let rootPath = root.standardizedFileURL.path
        let urlPath = url.standardizedFileURL.path
        if urlPath == rootPath { return "" }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard urlPath.hasPrefix(prefix) else { return url.lastPathComponent }
        return String(urlPath.dropFirst(prefix.count))
    }

    private func parentRelativePath(of relative: String) -> String {
        guard let range = relative.range(of: "/", options: .backwards) else { return "" }
        return String(relative[..<range.lowerBound])
    }

    private func uniqueURL(in directory: URL, named fileName: String, isDirectory: Bool) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(fileName, isDirectory: isDirectory)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        let ns = fileName as NSString
        let ext = ns.pathExtension
        let base = ext.isEmpty ? fileName : ns.deletingPathExtension
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            candidate = directory.appendingPathComponent(name, isDirectory: isDirectory)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private func remapOpenNote(fromDirectory source: URL, to destination: URL) {
        guard let selected = selectedNoteURL else { return }
        let sourcePath = source.standardizedFileURL.path
        let selectedPath = selected.standardizedFileURL.path
        guard selectedPath == sourcePath || selectedPath.hasPrefix(sourcePath + "/") else { return }
        let suffix = String(selectedPath.dropFirst(sourcePath.count))
        let newURL = URL(fileURLWithPath: destination.standardizedFileURL.path + suffix)
        loadedNoteURL = newURL
        selectedNoteURL = newURL
        rememberOpenedNote(newURL)
    }

    private func rememberOpenedNote(_ url: URL) {
        lastOpenedNotePath = relativePath(from: url)
    }

    private func urlsMatch(_ lhs: URL?, _ rhs: URL) -> Bool {
        guard let lhs else { return false }
        return lhs.standardizedFileURL.path == rhs.standardizedFileURL.path
    }

    private func clearOpenNote() {
        selectedNoteURL = nil
        loadedNoteURL = nil
        editorText = ""
        diskText = ""
        hasUnsavedChanges = false
    }

    private func preferredFolderForNewNote() -> String {
        // Prefer explicit create path from caller; this fallback is for note parent only.
        if let selected = selectedNoteURL, let root = rootURL {
            let parent = selected.deletingLastPathComponent()
            if parent.path == root.path { return "" }
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            if parent.path.hasPrefix(prefix) {
                return String(parent.path.dropFirst(prefix.count))
            }
        }
        return ""
    }

    private func defaultNoteName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(formatter.string(from: Date()))-notes"
    }

    // MARK: - File watching

    private func startWatching() {
        stopWatching()
        guard let root = rootURL else { return }

        let fd = open(root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedDirectoryFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: DispatchQueue.main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.isWriting { return }
                self.refreshTree()
                if let url = self.selectedNoteURL,
                   let disk = try? String(contentsOf: url, encoding: .utf8),
                   disk != self.editorText {
                    // External edit — reload if we don't have pending local changes
                    // Keep local buffer if user is mid-edit; only refresh tree above.
                }
            }
        }
        source.setCancelHandler { [weak self] in
            if let self, self.watchedDirectoryFD >= 0 {
                close(self.watchedDirectoryFD)
                self.watchedDirectoryFD = -1
            }
        }
        fileWatcher = source
        source.resume()
    }

    private func stopWatching() {
        fileWatcher?.cancel()
        fileWatcher = nil
    }
}

enum ImageImport {
    case file(URL)
    case data(Data, fileExtension: String, suggestedName: String)

    static func timestampedName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "image-\(formatter.string(from: Date()))"
    }

    static func isImageFile(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            return true
        }
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return type.conforms(to: .image)
        }
        return false
    }

    static func collect(from pasteboard: NSPasteboard) -> [ImageImport] {
        let urls = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
        // File drags often include a TIFF thumbnail. If URLs are present, only
        // treat actual image files as images so dropping a .md/.pdf is ignored.
        if !urls.isEmpty {
            return urls.filter(isImageFile).map { .file($0) }
        }

        if let png = pasteboard.data(forType: .png) {
            return [.data(png, fileExtension: "png", suggestedName: timestampedName())]
        }
        if let jpeg = pasteboard.data(forType: NSPasteboard.PasteboardType("public.jpeg")) {
            return [.data(jpeg, fileExtension: "jpg", suggestedName: timestampedName())]
        }
        if let gif = pasteboard.data(forType: NSPasteboard.PasteboardType("public.gif")) {
            return [.data(gif, fileExtension: "gif", suggestedName: timestampedName())]
        }
        if let heic = pasteboard.data(forType: NSPasteboard.PasteboardType("public.heic")) {
            return [.data(heic, fileExtension: "heic", suggestedName: timestampedName())]
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let image = NSImage(data: tiff),
           let png = image.classNotesPNGData() {
            return [.data(png, fileExtension: "png", suggestedName: timestampedName())]
        }
        if let image = NSImage(pasteboard: pasteboard), let png = image.classNotesPNGData() {
            return [.data(png, fileExtension: "png", suggestedName: timestampedName())]
        }
        return []
    }

    static func load(from providers: [NSItemProvider]) async -> [ImageImport] {
        var result: [ImageImport] = []
        for provider in providers {
            if let url = await loadFileURL(provider) {
                if isImageFile(url) {
                    result.append(.file(url))
                }
                continue
            }
            if let loaded = await loadImageData(provider) {
                result.append(.data(loaded.data, fileExtension: loaded.ext, suggestedName: timestampedName()))
            }
        }
        return result
    }

    private static func loadFileURL(_ provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let string = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let url = URL(string: string) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadImageData(_ provider: NSItemProvider) async -> (data: Data, ext: String)? {
        let candidates: [(UTType, String)] = [
            (.png, "png"),
            (.jpeg, "jpg"),
            (.gif, "gif"),
            (.webP, "webp"),
            (.heic, "heic"),
            (.tiff, "tiff"),
            (.image, "png")
        ]
        for (type, ext) in candidates {
            guard provider.hasItemConformingToTypeIdentifier(type.identifier) else { continue }
            let data: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data {
                if ext == "tiff", let image = NSImage(data: data), let png = image.classNotesPNGData() {
                    return (png, "png")
                }
                return (data, ext)
            }
        }
        return nil
    }
}

extension NSImage {
    func classNotesPNGData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
