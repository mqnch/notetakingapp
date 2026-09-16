import Foundation

struct Note: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let title: String
    let folder: String
    let lastModified: Date

    var relativePath: String {
        if folder.isEmpty {
            return title
        }
        return "\(folder)/\(title)"
    }
}

struct NoteFolder: Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
    var notes: [Note]
    var children: [NoteFolder]
}

enum SidebarItem: Hashable {
    /// Root of the notes folder — create notes/folders here.
    case root
    case folder(String)
    case note(URL)
}

extension SidebarItem {
    /// Relative folder path used when creating a note or subfolder.
    func creationFolderPath(rootURL: URL?) -> String {
        switch self {
        case .root:
            return ""
        case .folder(let path):
            return path
        case .note(let url):
            guard let rootURL else { return "" }
            let parent = url.deletingLastPathComponent()
            if parent.path == rootURL.path { return "" }
            let prefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
            guard parent.path.hasPrefix(prefix) else { return "" }
            return String(parent.path.dropFirst(prefix.count))
        }
    }
}
