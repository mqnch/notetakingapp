# note taking app

Lightweight native macOS Markdown notes app for CS class notes.

## Requirements

- macOS 14+
- Xcode 16+

## Open & run

```bash
open ClassNotes.xcodeproj
```

Then press **⌘R** in Xcode.

Or from the terminal:

```bash
xcodebuild -scheme ClassNotes -configuration Debug build
```

## First launch

1. Click **Choose Notes Folder…**
2. Point it at `sample-notes/` in this repo (or any folder of `.md` files)
3. Create notes with **⌘N**, folders with **⇧⌘N**

Notes are plain Markdown files on disk — easy to git, grep, or open in other editors.

## Shortcuts

| Shortcut | Action |
|----------|--------|
| ⌘N | New note |
| ⇧⌘N | New folder |
| ⇧⌘O | Choose notes folder |
| ⇧⌘F | Search titles + contents |
| ⌘P | Quick open |
| ⇧⌘P | Toggle preview |
| ⌘S | Save now (also autosaves) |
| ⌘B / ⌘I | Bold / italic (wraps the selection or word) |
| Tab / ⇧Tab | Indent / outdent the current line(s) |
| Enter | Continue a list, task list, or quote |
| ⌘V or Ctrl+V | Paste an image from the clipboard |
| Drag & drop | Drop an image onto the editor or preview |

Select text and type `` ` ``, `*`, `_`, `~`, `"`, `'`, `(`, `[`, or `{` to wrap it. A multi-line selection plus `` ` `` becomes a fenced ` ``` ` block. Press the same key again to unwrap. Typing `(`, `[`, `{`, or `"` with no selection inserts the matching closer.

Images are saved as files in an `attachments/` folder next to the note, and linked with Markdown (`![](attachments/…)`).

## Stack

- SwiftUI (`HSplitView`)
- Monospaced editor with image paste and drag-and-drop
- [MarkdownUI](https://github.com/gonzalezreal/swift-markdown-ui) for preview
- Security-scoped bookmarks + App Sandbox
