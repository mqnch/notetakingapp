# note taking app

Lightweight native macOS Markdown notes app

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
| ⌃F (or ⇧⌘F) | Search titles + contents |
| ⌘P | Jump to a note (same search panel) |
| ⇧⌘P | Show Markdown syntax on every line |
| ⌘S | Save now (also autosaves) |
| ⌘B / ⌘I | Bold / italic (wraps the selection or word) |
| ⇧⌘X / ⇧⌘H | Strikethrough / highlight |
| ⌘E / ⌥⌘C | Inline code / code block |
| ⇧⌘M | Math: wrap selection in `$…$`, or start a `$$` block on an empty line |
| ⌘K | Link |
| ⌘1 – ⌘3 / ⌘0 | Heading / plain text |
| ⇧⌘8 / ⇧⌘L | Bulleted list / checklist |
| ⌘↩ | Check or uncheck a task (or click the box) |
| ⌘-click | Open a link |
| ⌘Z or ⌃Z / ⇧⌘Z or ⌃⇧Z | Undo / redo — per note, about a line at a time; undoing then typing keeps the undone text one more ⌘Z away |
| ⌥↑ / ⌥↓ | Move the line (or selected lines) up / down |
| Paste a URL over text | Turns the text into a link |
| Tab / ⇧Tab | Indent / outdent the current line(s) |
| Enter | Continue a list, task list, or quote |
| ⌘V or Ctrl+V | Paste an image from the clipboard |
| Drag & drop | Drop an image onto the editor |

Select text and type `` ` ``, `*`, `_`, `~`, `"`, `'`, `(`, `[`, or `{` to wrap it. A multi-line selection plus `` ` `` becomes a fenced ` ``` ` block. Press the same key again to unwrap. Typing `(`, `[`, `{`, or `"` with no selection inserts the matching closer.

Images are saved as files in an `attachments/` folder next to the note, and linked with Markdown (`![](attachments/…)`).

## Editor

One pane: notes stay plain Markdown on disk, but the editor styles them as you type — headings, bullets, checkboxes, code blocks, quotes, links, and images look rendered, and syntax markers are hidden except on the line you're editing. Only the lines an edit touches are restyled, so long notes stay fast. Return after ` ``` ` closes the block for you; return inside a block keeps indentation. The status bar shows the current block, line/column, word count, and a Markdown guide.

## Stack

- SwiftUI shell, AppKit `NSTextView` (TextKit 1) editor
- `MarkdownStyler` styles source incrementally; `MarkdownLayoutManager` draws bullets, checkboxes, code blocks, rules, and images
- Security-scoped bookmarks + App Sandbox
