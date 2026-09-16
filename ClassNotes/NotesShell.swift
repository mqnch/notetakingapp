import Foundation

struct NotesShellLine: Identifiable, Equatable {
    enum Kind: Equatable {
        case input
        case output
        case error
    }

    let id = UUID()
    var kind: Kind
    var text: String
}

@MainActor
final class NotesShell: ObservableObject {
    @Published var lines: [NotesShellLine] = []
    @Published var input = ""

    private var history: [String] = []
    private var historyIndex: Int?
    private var historyDraft = ""

    static let commands = [
        "cat", "cd", "clear", "find", "help", "ls", "mkdir", "mv", "new", "open", "pwd", "rm", "touch", "tree"
    ]

    private static let maxLines = 500
    private static let maxHistory = 100
    private static let catLimit = 8_192

    init() {
        lines = []
    }

    func submit(store: FileStore, cwd: String, setCwd: (String) -> Void) {
        let raw = input
        input = ""
        historyIndex = nil
        historyDraft = ""

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if history.last != trimmed {
            history.append(trimmed)
            if history.count > Self.maxHistory {
                history.removeFirst(history.count - Self.maxHistory)
            }
        }

        append(.init(kind: .input, text: "\(Self.prompt(cwd: cwd, store: store))\(trimmed)"))

        let result = execute(trimmed, store: store, cwd: cwd, setCwd: setCwd)
        for line in result {
            append(line)
        }
    }

    func recallHistory(_ delta: Int) -> String? {
        guard !history.isEmpty else { return nil }
        if historyIndex == nil {
            historyDraft = input
            historyIndex = history.count
        }
        guard var index = historyIndex else { return nil }
        index += delta
        if index < 0 { index = 0 }
        if index >= history.count {
            historyIndex = history.count
            return historyDraft
        }
        historyIndex = index
        return history[index]
    }

    func complete(store: FileStore, cwd: String) -> ShellCompletion {
        Self.complete(input: input, store: store, cwd: cwd)
    }

    func applyCompletion(_ completion: ShellCompletion) {
        switch completion {
        case .none:
            break
        case .replace(let value):
            input = value
        case .list(let matches, let replacement):
            input = replacement
            append(.init(kind: .output, text: matches.joined(separator: "  ")))
        }
    }

    static func prompt(cwd: String, store: FileStore) -> String {
        let root = store.rootURL?.lastPathComponent ?? "notes"
        if cwd.isEmpty { return "\(root) % " }
        return "\(root)/\(cwd) % "
    }

    private func append(_ line: NotesShellLine) {
        lines.append(line)
        if lines.count > Self.maxLines {
            lines.removeFirst(lines.count - Self.maxLines)
        }
    }

    private func execute(
        _ raw: String,
        store: FileStore,
        cwd: String,
        setCwd: (String) -> Void
    ) -> [NotesShellLine] {
        let tokens = NotesPath.tokenize(raw)
        guard let command = tokens.first?.lowercased() else { return [] }
        let args = Array(tokens.dropFirst())

        switch command {
        case "help":
            return [.init(kind: .output, text: Self.helpText)]
        case "clear":
            lines.removeAll()
            return []
        case "pwd":
            return [.init(kind: .output, text: cwd.isEmpty ? "/" : "/\(cwd)")]
        case "ls":
            return ls(args: args, store: store, cwd: cwd)
        case "tree":
            return tree(args: args, store: store, cwd: cwd)
        case "cd":
            return cd(args: args, store: store, cwd: cwd, setCwd: setCwd)
        case "mkdir":
            return mkdir(args: args, store: store, cwd: cwd)
        case "touch", "new":
            return touch(args: args, store: store, cwd: cwd)
        case "open":
            return open(args: args, store: store, cwd: cwd, setCwd: setCwd)
        case "cat":
            return cat(args: args, store: store, cwd: cwd)
        case "mv":
            return mv(args: args, store: store, cwd: cwd)
        case "rm":
            return rm(args: args, store: store, cwd: cwd)
        case "find":
            return find(args: args, store: store)
        default:
            return [.init(kind: .error, text: "\(command): command not found. Type help.")]
        }
    }

    private static let helpText = """
    Commands (paths are relative to the notes folder; / is the vault root)
      cd [dir]          change folder  (cd  → root)
      pwd               print current folder
      ls [-l] [path]    list notes and folders
      tree [path]       recursive listing
      mkdir [-p] name   create folder
      touch|new name    create note and open it
      open path         open a note, or cd into a folder
      cat path          print a note
      mv src dest       move or rename
      rm [-r] path      move to Trash
      find query        match note paths (titles only)
      clear             clear scrollback and collapse
      help              this list
    Tab completes commands and paths. Up/down recalls history.
    Enter expands output. Empty enter or Esc collapses to the prompt.
    """

    private func ls(args: [String], store: FileStore, cwd: String) -> [NotesShellLine] {
        let flags = NotesPath.flags(from: args)
        let positional = NotesPath.positionals(from: args)
        let long = flags.contains("l")
        let spec = positional.first ?? "."
        guard let path = resolveExisting(spec, cwd: cwd, store: store) else {
            return [.init(kind: .error, text: "ls: \(spec): no such file or directory")]
        }

        if let note = store.note(at: path) {
            return [.init(kind: .output, text: long ? longNoteLine(note) : displayName(note))]
        }

        let listing = store.listing(in: path)
        if listing.folders.isEmpty, listing.notes.isEmpty {
            return []
        }

        var rows: [String] = []
        for folder in listing.folders {
            rows.append(long ? "d  \(folder.name)/" : "\(folder.name)/")
        }
        for note in listing.notes {
            rows.append(long ? longNoteLine(note) : displayName(note))
        }
        return [.init(kind: .output, text: rows.joined(separator: "\n"))]
    }

    private func tree(args: [String], store: FileStore, cwd: String) -> [NotesShellLine] {
        let spec = NotesPath.positionals(from: args).first ?? "."
        guard let path = resolveExisting(spec, cwd: cwd, store: store) else {
            return [.init(kind: .error, text: "tree: \(spec): no such file or directory")]
        }
        if store.note(at: path) != nil {
            return [.init(kind: .error, text: "tree: \(spec): not a directory")]
        }

        var rows: [String] = [path.isEmpty ? "." : (path as NSString).lastPathComponent + "/"]
        func walk(folderPath: String, prefix: String) {
            let listing = store.listing(in: folderPath)
            let entries: [(name: String, isFolder: Bool, note: Note?)] =
                listing.folders.map { ($0.name, true, nil) }
                + listing.notes.map { ($0.title, false, $0) }
            for (index, entry) in entries.enumerated() {
                let last = index == entries.count - 1
                let branch = last ? "└── " : "├── "
                let suffix = entry.isFolder ? "/" : ".md"
                rows.append(prefix + branch + entry.name + suffix)
                if entry.isFolder {
                    let child = folderPath.isEmpty ? entry.name : "\(folderPath)/\(entry.name)"
                    walk(folderPath: child, prefix: prefix + (last ? "    " : "│   "))
                }
            }
        }
        walk(folderPath: path, prefix: "")
        return [.init(kind: .output, text: rows.joined(separator: "\n"))]
    }

    private func cd(args: [String], store: FileStore, cwd: String, setCwd: (String) -> Void) -> [NotesShellLine] {
        let spec = args.first ?? "/"
        guard let path = resolve(spec, cwd: cwd) else {
            return [.init(kind: .error, text: "cd: \(spec): path is outside the notes folder")]
        }
        if store.note(at: path) != nil, store.folder(at: path) == nil {
            return [.init(kind: .error, text: "cd: \(spec): not a directory (use open)")]
        }
        if !path.isEmpty, store.folder(at: path) == nil {
            return [.init(kind: .error, text: "cd: \(spec): no such directory")]
        }
        setCwd(path)
        return []
    }

    private func mkdir(args: [String], store: FileStore, cwd: String) -> [NotesShellLine] {
        let flags = NotesPath.flags(from: args)
        let names = NotesPath.positionals(from: args)
        let createParents = flags.contains("p")
        guard !names.isEmpty else {
            return [.init(kind: .error, text: "mkdir: missing folder name")]
        }

        var output: [NotesShellLine] = []
        for name in names {
            guard let path = resolve(name, cwd: cwd) else {
                output.append(.init(kind: .error, text: "mkdir: \(name): path is outside the notes folder"))
                continue
            }
            if path.isEmpty {
                output.append(.init(kind: .error, text: "mkdir: cannot create the notes root"))
                continue
            }
            if let reserved = reservedNameError(path) {
                output.append(.init(kind: .error, text: "mkdir: \(reserved)"))
                continue
            }
            if store.folder(at: path) != nil {
                if createParents { continue }
                output.append(.init(kind: .error, text: "mkdir: \(name): folder exists"))
                continue
            }
            if store.note(at: path) != nil {
                output.append(.init(kind: .error, text: "mkdir: \(name): a note with that name exists"))
                continue
            }

            if !createParents {
                let parent = NotesPath.parent(of: path)
                if !parent.isEmpty, store.folder(at: parent) == nil {
                    output.append(.init(kind: .error, text: "mkdir: \(name): parent folder does not exist (use -p)"))
                    continue
                }
            }

            store.createFolderPath(path)
            if let error = store.consumeErrorMessage() {
                output.append(.init(kind: .error, text: error))
            }
        }
        return output
    }

    private func touch(args: [String], store: FileStore, cwd: String) -> [NotesShellLine] {
        guard let spec = args.first else {
            return [.init(kind: .error, text: "touch: missing note name")]
        }
        guard let path = resolve(spec, cwd: cwd) else {
            return [.init(kind: .error, text: "touch: \(spec): path is outside the notes folder")]
        }
        if path.isEmpty {
            return [.init(kind: .error, text: "touch: cannot create a note at the vault root with no name")]
        }
        if store.folder(at: path) != nil {
            return [.init(kind: .error, text: "touch: \(spec): is a folder")]
        }
        if let existing = store.note(at: path) {
            store.openNote(existing.url)
            return [.init(kind: .output, text: "opened \(displayPath(existing))")]
        }

        let parent = NotesPath.parent(of: path)
        let base = FileStore.stripMarkdownExtension((path as NSString).lastPathComponent)
        if let reserved = reservedNameError(base) {
            return [.init(kind: .error, text: "touch: \(reserved)")]
        }
        if !parent.isEmpty, store.folder(at: parent) == nil {
            store.createFolderPath(parent)
            if let error = store.consumeErrorMessage() {
                return [.init(kind: .error, text: error)]
            }
        }
        store.createNote(inFolder: parent, named: base)
        if let error = store.consumeErrorMessage() {
            return [.init(kind: .error, text: error)]
        }
        return []
    }

    private func open(args: [String], store: FileStore, cwd: String, setCwd: (String) -> Void) -> [NotesShellLine] {
        guard let spec = args.first else {
            return [.init(kind: .error, text: "open: missing path")]
        }
        guard let path = resolve(spec, cwd: cwd) else {
            return [.init(kind: .error, text: "open: \(spec): path is outside the notes folder")]
        }
        if let note = store.note(at: path) {
            store.openNote(note.url)
            return []
        }
        if path.isEmpty || store.folder(at: path) != nil {
            setCwd(path)
            return []
        }
        return [.init(kind: .error, text: "open: \(spec): no such file or directory")]
    }

    private func cat(args: [String], store: FileStore, cwd: String) -> [NotesShellLine] {
        guard let spec = args.first else {
            return [.init(kind: .error, text: "cat: missing path")]
        }
        guard let path = resolveExisting(spec, cwd: cwd, store: store) else {
            return [.init(kind: .error, text: "cat: \(spec): no such file or directory")]
        }
        guard let note = store.note(at: path) else {
            return [.init(kind: .error, text: "cat: \(spec): is a directory")]
        }
        do {
            var text = try String(contentsOf: note.url, encoding: .utf8)
            if text.count > Self.catLimit {
                text = String(text.prefix(Self.catLimit)) + "\n… truncated …"
            }
            if text.isEmpty { return [] }
            return [.init(kind: .output, text: text)]
        } catch {
            return [.init(kind: .error, text: "cat: \(error.localizedDescription)")]
        }
    }

    private func mv(args: [String], store: FileStore, cwd: String) -> [NotesShellLine] {
        guard args.count >= 2 else {
            return [.init(kind: .error, text: "mv: missing destination")]
        }
        let srcSpec = args[args.count - 2]
        let destSpec = args[args.count - 1]
        guard args.count == 2 else {
            return [.init(kind: .error, text: "mv: move one path at a time")]
        }
        guard let src = resolveExisting(srcSpec, cwd: cwd, store: store) else {
            return [.init(kind: .error, text: "mv: \(srcSpec): no such file or directory")]
        }
        guard let destRaw = resolve(destSpec, cwd: cwd) else {
            return [.init(kind: .error, text: "mv: \(destSpec): path is outside the notes folder")]
        }

        let destIsDir = destRaw.isEmpty || store.folder(at: destRaw) != nil
        if let srcNote = store.note(at: src), store.folder(at: src) == nil {
            let destFolder: String
            let destName: String?
            if destIsDir {
                destFolder = destRaw
                destName = nil
            } else if store.note(at: destRaw) != nil {
                return [.init(kind: .error, text: "mv: \(destSpec): note already exists")]
            } else {
                destFolder = NotesPath.parent(of: destRaw)
                destName = FileStore.stripMarkdownExtension((destRaw as NSString).lastPathComponent)
            }

            if destFolder == srcNote.folder, let destName, destName.caseInsensitiveCompare(srcNote.title) != .orderedSame {
                store.renameNote(srcNote, to: destName)
            } else {
                if !destFolder.isEmpty, store.folder(at: destFolder) == nil {
                    store.createFolderPath(destFolder)
                    if let error = store.consumeErrorMessage() {
                        return [.init(kind: .error, text: error)]
                    }
                }
                if !store.canMoveNote(srcNote, toFolder: destFolder), destName == nil {
                    return [.init(kind: .error, text: "mv: \(srcSpec) and \(destSpec) are the same folder")]
                }
                if srcNote.folder != destFolder {
                    guard store.moveNote(srcNote, toFolder: destFolder) != nil else {
                        return errorOr(.init(kind: .error, text: "mv: could not move note"), store: store)
                    }
                }
                if let destName {
                    let moved = store.note(at: destFolder.isEmpty ? destName : "\(destFolder)/\(destName)")
                        ?? store.notes.first(where: {
                            $0.title.caseInsensitiveCompare(srcNote.title) == .orderedSame
                                && $0.folder == destFolder
                        })
                    if let moved, destName.caseInsensitiveCompare(moved.title) != .orderedSame {
                        store.renameNote(moved, to: destName)
                    }
                }
            }
            return errorOr(nil, store: store)
        }

        guard store.folder(at: src) != nil else {
            return [.init(kind: .error, text: "mv: \(srcSpec): no such file or directory")]
        }

        if destIsDir {
            guard store.canMoveFolder(path: src, toParent: destRaw) else {
                return [.init(kind: .error, text: "mv: cannot move \(srcSpec) into \(destSpec)")]
            }
            _ = store.moveFolder(path: src, toParent: destRaw)
            return errorOr(nil, store: store)
        }

        if store.note(at: destRaw) != nil {
            return [.init(kind: .error, text: "mv: \(destSpec): a note with that name exists")]
        }

        let destParent = NotesPath.parent(of: destRaw)
        let destName = (destRaw as NSString).lastPathComponent
        if destParent == NotesPath.parent(of: src) {
            store.renameFolder(path: src, to: destName)
            return errorOr(nil, store: store)
        }
        if !destParent.isEmpty, store.folder(at: destParent) == nil {
            store.createFolderPath(destParent)
            if let error = store.consumeErrorMessage() {
                return [.init(kind: .error, text: error)]
            }
        }
        guard store.canMoveFolder(path: src, toParent: destParent) else {
            return [.init(kind: .error, text: "mv: cannot move \(srcSpec) to \(destSpec)")]
        }
        guard let moved = store.moveFolder(path: src, toParent: destParent) else {
            return errorOr(.init(kind: .error, text: "mv: could not move folder"), store: store)
        }
        if (moved as NSString).lastPathComponent != destName {
            store.renameFolder(path: moved, to: destName)
        }
        return errorOr(nil, store: store)
    }

    private func rm(args: [String], store: FileStore, cwd: String) -> [NotesShellLine] {
        let flags = NotesPath.flags(from: args)
        let recursive = flags.contains("r") || flags.contains("R")
        let paths = NotesPath.positionals(from: args)
        guard !paths.isEmpty else {
            return [.init(kind: .error, text: "rm: missing path")]
        }

        var output: [NotesShellLine] = []
        for spec in paths {
            guard let path = resolveExisting(spec, cwd: cwd, store: store) else {
                output.append(.init(kind: .error, text: "rm: \(spec): no such file or directory"))
                continue
            }
            if path.isEmpty {
                output.append(.init(kind: .error, text: "rm: refusing to remove the notes root"))
                continue
            }
            if let note = store.note(at: path), store.folder(at: path) == nil {
                store.deleteNote(note)
                if let error = store.consumeErrorMessage() {
                    output.append(.init(kind: .error, text: error))
                } else {
                    output.append(.init(kind: .output, text: "moved \(displayPath(note)) to Trash"))
                }
                continue
            }
            if store.folder(at: path) != nil {
                if !recursive {
                    output.append(.init(kind: .error, text: "rm: \(spec): is a folder (use rm -r)"))
                    continue
                }
                store.deleteFolder(path: path)
                if let error = store.consumeErrorMessage() {
                    output.append(.init(kind: .error, text: error))
                } else {
                    output.append(.init(kind: .output, text: "moved \(path)/ to Trash"))
                }
                continue
            }
            output.append(.init(kind: .error, text: "rm: \(spec): no such file or directory"))
        }
        return output
    }

    private func find(args: [String], store: FileStore) -> [NotesShellLine] {
        let query = args.joined(separator: " ")
        let matches = store.findNotes(matching: query)
        if matches.isEmpty {
            return [.init(kind: .output, text: "no matches")]
        }
        let text = matches.map(displayPath).joined(separator: "\n")
        return [.init(kind: .output, text: text)]
    }

    private func resolve(_ spec: String, cwd: String) -> String? {
        NotesPath.resolve(spec, cwd: cwd)
    }

    private func resolveExisting(_ spec: String, cwd: String, store: FileStore) -> String? {
        guard let path = resolve(spec, cwd: cwd) else { return nil }
        guard store.vaultItemExists(path) else { return nil }
        return path
    }

    private func reservedNameError(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        for part in parts {
            if part.hasPrefix(".") { return "hidden names are reserved (\(part))" }
            if part.lowercased() == "attachments" { return "attachments is reserved for images" }
        }
        return nil
    }

    private func displayName(_ note: Note) -> String {
        "\(note.title).md"
    }

    private func displayPath(_ note: Note) -> String {
        note.folder.isEmpty ? "\(note.title).md" : "\(note.folder)/\(note.title).md"
    }

    private func longNoteLine(_ note: Note) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "-  \(formatter.string(from: note.lastModified))  \(displayName(note))"
    }

    @discardableResult
    private func errorOr(_ fallback: NotesShellLine?, store: FileStore) -> [NotesShellLine] {
        if let error = store.consumeErrorMessage() {
            return [.init(kind: .error, text: error)]
        }
        if let fallback { return [fallback] }
        return []
    }

    static func complete(input: String, store: FileStore, cwd: String) -> ShellCompletion {
        let trailingSpace = input.hasSuffix(" ") || input.hasSuffix("\t")
        let tokens = NotesPath.tokenize(input)
        let completingCommand = tokens.isEmpty
            || (tokens.count == 1 && !trailingSpace && !input.contains(where: \.isWhitespace))
        if completingCommand {
            let prefix = tokens.first ?? ""
            let matches = commands.filter { $0.hasPrefix(prefix) }
            return completion(for: matches, prefix: prefix, input: input, replacingLast: true, addSpace: true)
        }

        let command = tokens.first?.lowercased() ?? ""
        let pathCommands: Set<String> = ["cd", "ls", "tree", "mkdir", "touch", "new", "open", "cat", "mv", "rm"]
        guard pathCommands.contains(command) else { return .none }

        let current: String
        if trailingSpace {
            current = ""
        } else {
            current = tokens.last ?? ""
        }

        let foldersOnly = command == "cd" || command == "mkdir"
        let (dirSpec, namePrefix) = NotesPath.splitForCompletion(current)
        guard let dirPath = NotesPath.resolve(dirSpec.isEmpty ? "." : dirSpec, cwd: cwd) else {
            return .none
        }
        let listing = store.listing(in: dirPath)
        var matches: [String] = []
        var folderMatches: Set<String> = []
        for folder in listing.folders where folder.name.lowercased().hasPrefix(namePrefix.lowercased()) {
            let filled = NotesPath.join(dirSpec, folder.name) + "/"
            matches.append(filled)
            folderMatches.insert(filled)
        }
        if !foldersOnly {
            for note in listing.notes where note.title.lowercased().hasPrefix(namePrefix.lowercased()) {
                matches.append(NotesPath.join(dirSpec, "\(note.title).md"))
            }
        }
        matches.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return completion(
            for: matches,
            prefix: current,
            input: input,
            replacingLast: !trailingSpace,
            addSpace: false
        )
    }

    private static func completion(
        for matches: [String],
        prefix: String,
        input: String,
        replacingLast: Bool,
        addSpace: Bool
    ) -> ShellCompletion {
        guard !matches.isEmpty else { return .none }
        if matches.count == 1 {
            let value = addSpace ? matches[0] + " " : matches[0]
            return .replace(replaceLastToken(in: input, with: value, replacingLast: replacingLast))
        }
        let common = commonPrefix(matches)
        var replacement = input
        if !common.isEmpty, common.count > prefix.count {
            replacement = replaceLastToken(in: input, with: common, replacingLast: replacingLast)
        }
        return .list(matches, replacement: replacement)
    }

    private static func replaceLastToken(in input: String, with token: String, replacingLast: Bool) -> String {
        let quoted = NotesPath.quoteIfNeeded(token)
        if !replacingLast {
            return input + quoted
        }
        if let space = input.lastIndex(where: { $0.isWhitespace }) {
            return String(input[...space]) + quoted
        }
        return quoted
    }

    private static func commonPrefix(_ items: [String]) -> String {
        guard var prefix = items.first else { return "" }
        for item in items.dropFirst() {
            while !item.lowercased().hasPrefix(prefix.lowercased()) {
                guard !prefix.isEmpty else { return "" }
                prefix.removeLast()
            }
        }
        return prefix
    }
}

enum ShellCompletion: Equatable {
    case none
    case replace(String)
    case list([String], replacement: String)
}

enum NotesPath {
    static func tokenize(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false

        for character in line {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" && quote != "'" {
                escaped = true
                continue
            }
            if let active = quote {
                if character == active {
                    quote = nil
                } else {
                    current.append(character)
                }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                continue
            }
            if character.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            current.append(character)
        }
        if escaped {
            current.append("\\")
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    static func flags(from args: [String]) -> Set<String> {
        var flags = Set<String>()
        for arg in args where arg.hasPrefix("-") && arg != "-" && !arg.hasPrefix("--") {
            for character in arg.dropFirst() {
                flags.insert(String(character))
            }
        }
        return flags
    }

    static func positionals(from args: [String]) -> [String] {
        args.filter { arg in
            if arg == "-" { return true }
            return !arg.hasPrefix("-")
        }
    }

    static func resolve(_ spec: String, cwd: String) -> String? {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? "." : trimmed
        var parts: [String] = []
        if effective.hasPrefix("/") {
            parts = []
        } else {
            parts = cwd.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        }

        let rest = effective.hasPrefix("/")
            ? String(effective.drop(while: { $0 == "/" }))
            : effective
        for piece in rest.split(separator: "/") {
            let part = String(piece)
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if !parts.isEmpty {
                    parts.removeLast()
                }
                continue
            }
            parts.append(part)
        }
        return parts.joined(separator: "/")
    }

    static func parent(of path: String) -> String {
        guard let range = path.range(of: "/", options: .backwards) else { return "" }
        return String(path[..<range.lowerBound])
    }

    static func splitForCompletion(_ spec: String) -> (dir: String, name: String) {
        if spec.hasSuffix("/") {
            return (String(spec.dropLast()), "")
        }
        guard let range = spec.range(of: "/", options: .backwards) else {
            return ("", spec)
        }
        return (String(spec[..<range.lowerBound]), String(spec[range.upperBound...]))
    }

    static func join(_ dir: String, _ name: String) -> String {
        if dir.isEmpty { return name }
        if dir.hasSuffix("/") { return dir + name }
        return "\(dir)/\(name)"
    }

    static func quoteIfNeeded(_ token: String) -> String {
        if token.contains(where: { $0.isWhitespace }) {
            return "\"\(token)\""
        }
        return token
    }
}
