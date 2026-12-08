import SwiftUI
import AppKit

struct MarkdownEditor: View {
    var text: String
    var noteURL: URL?
    @Binding var showSyntax: Bool
    var importImages: ([ImageImport]) -> String?
    var onChange: (String) -> Void
    @StateObject private var dropHandle = EditorDropHandle()
    // Held in @State rather than @StateObject so stats ticking over on every
    // keystroke only redraws the status bar, not the editor.
    @State private var stats = EditorStats()

    var body: some View {
        VStack(spacing: 0) {
            EditorTextView(
                text: text,
                noteURL: noteURL,
                showSyntax: showSyntax,
                importImages: importImages,
                onChange: onChange,
                dropHandle: dropHandle,
                stats: stats
            )
            .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
                dropHandle.handleDrop(providers, importImages: importImages)
            }
            .accessibilityLabel("Markdown editor")

            EditorStatusBar(stats: stats, showSyntax: $showSyntax)
        }
    }
}

private struct EditorTextView: NSViewRepresentable {
    var text: String
    var noteURL: URL?
    var showSyntax: Bool
    var importImages: ([ImageImport]) -> String?
    var onChange: (String) -> Void
    var dropHandle: EditorDropHandle
    var stats: EditorStats

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = DropForwardingScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        scroll.borderType = .noBorder

        // TextKit 1, so the layout manager can draw bullets, checkboxes, code
        // blocks, and images, and lay out only what is on screen.
        let storage = NSTextStorage()
        let layoutManager = MarkdownLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let textView = ImageAwareTextView(frame: .zero, textContainer: container)
        textView.ownedStorage = storage
        textView.delegate = context.coordinator
        storage.delegate = context.coordinator
        textView.isRichText = true
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        // Undo is NoteUndoHistory's, per note and in small steps.
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.font = MarkdownStyler.Fonts.body
        textView.textColor = MarkdownStyler.Palette.text
        textView.insertionPointColor = NSColor.white.withAlphaComponent(0.9)
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 28, height: 22)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.typingAttributes = MarkdownStyler.defaultAttributes
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor.white.withAlphaComponent(0.18)
        ]
        textView.noteURL = noteURL
        textView.codeFence = { [weak coordinator = context.coordinator, weak textView] location in
            guard let textView else { return nil }
            return coordinator?.styler.fence(containing: location, in: textView.string as NSString)
        }
        context.coordinator.styler.revealAll = showSyntax
        context.coordinator.styler.baseURL = noteURL?.deletingLastPathComponent()
        textView.string = text
        context.coordinator.styleAll(textView)
        context.coordinator.attachHistory(to: textView)
        textView.importImages = importImages
        textView.onDidInsertImages = { [dropHandle] in
            dropHandle.appKitDidHandleDrop()
        }
        textView.registerForDraggedTypes([
            .string,
            .rtf,
            .fileURL,
            .png,
            .tiff,
            NSPasteboard.PasteboardType("public.image"),
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("public.heic"),
            NSPasteboard.PasteboardType("public.gif")
        ])
        scroll.registerForDraggedTypes(textView.registeredDraggedTypes)

        scroll.documentView = textView
        context.coordinator.noteURL = noteURL
        dropHandle.textView = textView
        context.coordinator.refreshStats(textView, immediately: true)
        context.coordinator.observeRevealRequests(in: textView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? ImageAwareTextView else { return }
        textView.importImages = importImages
        textView.onDidInsertImages = { [dropHandle] in
            dropHandle.appKitDidHandleDrop()
        }
        context.coordinator.parent = self
        dropHandle.textView = textView

        if context.coordinator.styler.revealAll != showSyntax {
            context.coordinator.styler.revealAll = showSyntax
            context.coordinator.styleAll(textView)
        }

        if context.coordinator.noteURL != noteURL {
            context.coordinator.rememberPosition(of: textView)
            context.coordinator.commitPendingEdit(in: textView)
            context.coordinator.noteURL = noteURL
            textView.noteURL = noteURL
            context.coordinator.styler.baseURL = noteURL?.deletingLastPathComponent()
            if textView.string != text {
                textView.string = text
            }
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            context.coordinator.styleAll(textView)
            context.coordinator.startHistory(for: textView)
            context.coordinator.restorePosition(in: textView)
            context.coordinator.refreshStats(textView, immediately: true)
            return
        }

        // Comparing against what we last pushed hits String's shared-storage
        // fast path, so typing never pays for a full-document comparison.
        if text != context.coordinator.lastPushedText, textView.string != text {
            // Replacing the whole string drops the scroll position on the
            // floor, so put it back before the caret gets a say — otherwise an
            // external edit, or a binding that lands a beat late while typing,
            // throws the reader to the top of the note.
            let selected = textView.selectedRange()
            let origin = scroll.contentView.bounds.origin
            textView.string = text
            let maxLoc = (text as NSString).length
            let location = min(selected.location, maxLoc)
            let length = min(selected.length, max(0, maxLoc - location))
            textView.setSelectedRange(NSRange(location: location, length: length))
            context.coordinator.styleAll(textView)
            context.coordinator.startHistory(for: textView)
            scroll.layoutSubtreeIfNeeded()
            let clip = scroll.contentView
            let restored = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin
            if abs(restored.y - clip.bounds.origin.y) > 0.5 {
                clip.scroll(to: restored)
                scroll.reflectScrolledClipView(clip)
            }
            if textView.window?.firstResponder === textView {
                textView.scrollCaretIntoView()
            }
            context.coordinator.refreshStats(textView, immediately: true)
        }
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: EditorTextView
        var noteURL: URL?
        var lastPushedText: String?
        var styler = MarkdownStyler.Incremental()
        private var statsWork: DispatchWorkItem?
        private weak var textView: NSTextView?
        private var revealObserver: NSObjectProtocol?

        init(_ parent: EditorTextView) {
            self.parent = parent
            self.noteURL = parent.noteURL
        }

        deinit {
            if let revealObserver {
                NotificationCenter.default.removeObserver(revealObserver)
            }
        }

        // MARK: Undo

        private enum EditKind { case typing, deleting, other }

        /// Undo history for each note opened this session.
        private var histories: [URL: NoteUndoHistory] = [:]
        private var history: NoteUndoHistory?
        /// Typed since the last committed step.
        private var hasPendingEdit = false
        private var lastEditKind: EditKind?
        private var commitAfterEdit = false
        /// Between `shouldChangeText` and `textDidChange`.
        private var isEditing = false
        /// Applying an undo or redo, which isn't itself a new step.
        private var isRestoring = false
        private var idleCommit: DispatchWorkItem?

        func attachHistory(to textView: ImageAwareTextView) {
            textView.onUndo = { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.step(textView, backward: true)
            }
            textView.onRedo = { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.step(textView, backward: false)
            }
            textView.canUndo = { [weak self] in self?.history?.canUndo ?? false }
            textView.canRedo = { [weak self] in self?.history?.canRedo ?? false }
            startHistory(for: textView)
        }

        /// Picks up the open note's history, or starts one. A history whose
        /// latest text no longer matches the file (edited elsewhere) starts over.
        func startHistory(for textView: NSTextView) {
            idleCommit?.cancel()
            hasPendingEdit = false
            lastEditKind = nil
            commitAfterEdit = false
            guard let url = noteURL else {
                history = nil
                return
            }
            if let existing = histories[url], !existing.isUndoing, existing.latestText == textView.string {
                history = existing
            } else {
                let fresh = NoteUndoHistory(text: textView.string, selection: textView.selectedRange())
                histories[url] = fresh
                history = fresh
            }
        }

        /// Ends the current step: what's typed so far becomes one ⌘Z.
        func commitPendingEdit(in textView: NSTextView) {
            idleCommit?.cancel()
            guard hasPendingEdit, let history else { return }
            history.commit(text: textView.string, selection: textView.selectedRange())
            hasPendingEdit = false
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard !isRestoring, let replacementString, let history else { return true }
            if history.isUndoing {
                history.beginEditingWhileUndoing()
            }
            let length = (replacementString as NSString).length
            let kind: EditKind
            if affectedCharRange.length == 0, length == 1, replacementString != "\n" {
                kind = .typing
            } else if length == 0, affectedCharRange.length == 1 {
                kind = .deleting
            } else {
                // Newlines, pastes, commands, word deletes: each its own step.
                kind = .other
            }
            if kind == .other || kind != lastEditKind {
                commitPendingEdit(in: textView)
            }
            commitAfterEdit = kind == .other
            lastEditKind = kind
            isEditing = true
            return true
        }

        private func noteEditFinished(_ textView: NSTextView) {
            isEditing = false
            guard !isRestoring, history != nil else { return }
            hasPendingEdit = true
            if commitAfterEdit {
                commitAfterEdit = false
                commitPendingEdit(in: textView)
                return
            }
            // A pause in typing ends the step too.
            idleCommit?.cancel()
            let work = DispatchWorkItem { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.commitPendingEdit(in: textView)
                self.lastEditKind = nil
            }
            idleCommit = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
        }

        private func step(_ textView: NSTextView, backward: Bool) {
            guard let history, !textView.hasMarkedText() else { return }
            commitPendingEdit(in: textView)
            lastEditKind = nil
            guard let state = backward ? history.undo() : history.redo() else {
                NSSound.beep()
                return
            }
            apply(state, to: textView)
        }

        /// Shows a history state by replacing only the part of the text that
        /// differs, so restyling stays incremental and the caret lands on the change.
        private func apply(_ state: NoteUndoHistory.State, to textView: NSTextView) {
            let current = textView.string as NSString
            let target = state.text as NSString
            var prefix = 0
            let shorter = min(current.length, target.length)
            while prefix < shorter, current.character(at: prefix) == target.character(at: prefix) {
                prefix += 1
            }
            var suffix = 0
            while suffix < shorter - prefix,
                  current.character(at: current.length - 1 - suffix) == target.character(at: target.length - 1 - suffix) {
                suffix += 1
            }
            let replaced = NSRange(location: prefix, length: current.length - prefix - suffix)
            let inserted = target.substring(with: NSRange(location: prefix, length: target.length - prefix - suffix))
            isRestoring = true
            if textView.shouldChangeText(in: replaced, replacementString: inserted) {
                textView.textStorage?.replaceCharacters(in: replaced, with: inserted)
                textView.didChangeText()
            }
            isRestoring = false
            let caret = NSRange(location: prefix + (inserted as NSString).length, length: 0)
            textView.setSelectedRange(caret)
            textView.scrollRangeToVisible(caret)
        }

        /// Where the caret and scroll were in each note this session.
        private var positions: [URL: (selection: NSRange, topCharacter: Int)] = [:]

        func rememberPosition(of textView: NSTextView) {
            guard let url = noteURL,
                  let layoutManager = textView.layoutManager,
                  let container = textView.textContainer else { return }
            var visible = textView.visibleRect
            visible.origin.y -= textView.textContainerOrigin.y
            let glyph = layoutManager.glyphIndex(for: visible.origin, in: container)
            let top = layoutManager.characterIndexForGlyph(at: glyph)
            positions[url] = (textView.selectedRange(), top)
        }

        /// Puts the caret and scroll back where they were last time this note
        /// was open (or at the top), and the caret in the editor ready to type.
        func restorePosition(in textView: NSTextView) {
            let length = (textView.string as NSString).length
            let saved = noteURL.flatMap { positions[$0] }
            let selection = saved.map {
                NSRange(location: min($0.selection.location, length), length: 0)
            } ?? NSRange(location: 0, length: 0)
            let top = min(saved?.topCharacter ?? 0, length)
            textView.setSelectedRange(selection)
            // Scroll once layout has caught up with the new note.
            DispatchQueue.main.async { [weak textView] in
                guard let textView,
                      let layoutManager = textView.layoutManager,
                      let clip = textView.enclosingScrollView?.contentView else { return }
                var y: CGFloat = 0
                if top > 0, top <= (textView.string as NSString).length {
                    let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: top, length: 0), actualCharacterRange: nil)
                    layoutManager.ensureLayout(forGlyphRange: NSRange(location: 0, length: glyphs.location))
                    y = layoutManager.lineFragmentRect(forGlyphAt: min(glyphs.location, max(0, layoutManager.numberOfGlyphs - 1)), effectiveRange: nil).minY
                        + textView.textContainerOrigin.y
                }
                let target = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin
                clip.scroll(to: target)
                textView.enclosingScrollView?.reflectScrolledClipView(clip)
                // Don't pull focus out of another text field (the search box).
                if let window = textView.window, !(window.firstResponder is NSTextView) {
                    window.makeFirstResponder(textView)
                }
            }
        }

        /// Search posts the text it matched; select it and bring it into view.
        func observeRevealRequests(in textView: NSTextView) {
            self.textView = textView
            guard revealObserver == nil else { return }
            revealObserver = NotificationCenter.default.addObserver(
                forName: .classNotesRevealText,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let text = notification.object as? String, let textView = self?.textView else { return }
                let range = (textView.string as NSString).range(of: text, options: [.caseInsensitive, .diacriticInsensitive])
                guard range.location != NSNotFound else { return }
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(range)
                textView.scrollRangeToVisible(range)
                textView.showFindIndicator(for: range)
            }
        }

        func styleAll(_ textView: NSTextView) {
            lastPushedText = textView.string
            styler.styleAll(textView)
        }

        func textStorage(
            _ textStorage: NSTextStorage,
            didProcessEditing editedMask: NSTextStorageEditActions,
            range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters) else { return }
            styler.noteEdit(editedRange, delta: delta)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            noteEditFinished(textView)
            let text = textView.string
            lastPushedText = text
            // `onChange` writes the store's text, which is what the binding
            // reads — setting both would publish every keystroke twice.
            parent.onChange(text)
            refreshStats(textView, immediately: false)
            guard !textView.hasMarkedText() else { return }
            styler.stylePending(textView)
            (textView as? ImageAwareTextView)?.scrollCaretIntoView()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, !textView.hasMarkedText() else { return }
            // Moving the caret (not typing) ends the step.
            if !isEditing, !isRestoring {
                commitPendingEdit(in: textView)
                lastEditKind = nil
            }
            styler.selectionChanged(textView)
            parent.stats.updateCaret(in: textView, fence: styler.fence(containing: textView.selectedRange().location, in: textView.string as NSString))
        }

        /// Word counts walk the whole note, so while typing they wait for a pause.
        func refreshStats(_ textView: NSTextView, immediately: Bool) {
            statsWork?.cancel()
            let text = textView.string
            let stats = parent.stats
            // Counting walks the whole note; do it off the main thread.
            let work = DispatchWorkItem {
                DispatchQueue.global(qos: .utility).async { stats.count(text) }
            }
            statsWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (immediately ? 0 : 0.4), execute: work)
        }
    }
}

/// Live numbers for the status bar under the editor.
final class EditorStats: ObservableObject {
    @Published private(set) var words = 0
    @Published private(set) var characters = 0
    @Published private(set) var line = 1
    @Published private(set) var column = 1
    @Published private(set) var block = "Text"

    func count(_ text: String) {
        var words = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let isSpace = scalar.properties.isWhitespace
            if !isSpace, !inWord { words += 1 }
            inWord = !isSpace
        }
        let characters = text.count
        DispatchQueue.main.async {
            if words != self.words { self.words = words }
            if characters != self.characters { self.characters = characters }
        }
    }

    func updateCaret(in textView: NSTextView, fence: NSRange?) {
        let ns = textView.string as NSString
        let location = min(textView.selectedRange().location, ns.length)
        let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
        // Counting newlines up to the caret is the only O(n) step here; skip
        // it for huge notes, where the line number matters least.
        var line = 1
        if location < 400_000 {
            ns.enumerateSubstrings(
                in: NSRange(location: 0, length: lineRange.location),
                options: [.byLines, .substringNotRequired]
            ) { _, _, _, _ in line += 1 }
        }
        let column = location - lineRange.location + 1
        let text = ns.substring(with: lineRange).trimmingCharacters(in: .newlines)
        let block = Self.describe(text, fence: fence, ns: ns)
        // Selection changes also fire while SwiftUI is updating the editor,
        // where publishing isn't allowed, so land the values a beat later.
        DispatchQueue.main.async {
            if line != self.line { self.line = line }
            if column != self.column { self.column = column }
            if block != self.block { self.block = block }
        }
    }

    private static func describe(_ line: String, fence: NSRange?, ns: NSString) -> String {
        if let fence {
            let open = ns.substring(with: ns.lineRange(for: NSRange(location: fence.location, length: 0)))
            let language = open.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(3)
                .trimmingCharacters(in: .whitespaces)
            return language.isEmpty ? "Code block" : "Code · \(language)"
        }
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        if trimmed.isEmpty { return "Text" }
        if line.hasPrefix("#") {
            let level = line.prefix { $0 == "#" }.count
            if level <= 6, line.dropFirst(level).first.map({ $0 == " " }) ?? true { return "Heading \(level)" }
        }
        if trimmed.hasPrefix("- [") || trimmed.hasPrefix("* [") { return "Task" }
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") || trimmed == "-" {
            let depth = (line.count - trimmed.count) / 2
            return depth > 0 ? "List · level \(depth + 1)" : "List"
        }
        if trimmed.first?.isNumber == true, trimmed.contains(". ") || trimmed.contains(") ") { return "Numbered list" }
        if trimmed.hasPrefix(">") { return "Quote" }
        if trimmed.hasPrefix("|") { return "Table" }
        if trimmed.hasPrefix("![") { return "Image" }
        if trimmed.allSatisfy({ $0 == "-" || $0 == " " }) && trimmed.count >= 3 { return "Divider" }
        return "Text"
    }
}

private struct EditorStatusBar: View {
    @ObservedObject var stats: EditorStats
    @Binding var showSyntax: Bool
    @State private var showGuide = false

    var body: some View {
        HStack(spacing: 14) {
            Text(stats.block)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text("Ln \(stats.line), Col \(stats.column)")
            Text("\(stats.words) \(stats.words == 1 ? "word" : "words")")
            Text(readingTime)
                .help("\(stats.characters) characters")
            Button {
                showSyntax.toggle()
            } label: {
                Image(systemName: showSyntax ? "chevron.left.forwardslash.chevron.right" : "textformat")
            }
            .buttonStyle(.plain)
            .foregroundStyle(showSyntax ? .primary : .tertiary)
            .help(showSyntax ? "Hide Markdown syntax (⇧⌘P)" : "Show Markdown syntax everywhere (⇧⌘P)")
            Button {
                showGuide.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .help("Markdown guide")
            .popover(isPresented: $showGuide, arrowEdge: .top) {
                MarkdownGuide()
            }
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 16)
        .frame(height: 26)
        .overlay(alignment: .top) {
            Rectangle().fill(AppTheme.divider).frame(height: 1)
        }
    }

    private var readingTime: String {
        let minutes = max(1, Int((Double(stats.words) / 230).rounded()))
        return "\(minutes) min read"
    }
}

/// Quick reference for the syntax the editor understands and its shortcuts.
private struct MarkdownGuide: View {
    private let syntax: [(String, String)] = [
        ("# Heading", "Heading (## and ### for smaller)"),
        ("**bold**", "Bold"),
        ("*italic*", "Italic"),
        ("~~strike~~", "Strikethrough"),
        ("==highlight==", "Highlight"),
        ("`code`", "Inline code"),
        ("```lang", "Code block (close with ```)"),
        ("- item", "Bulleted list"),
        ("1. item", "Numbered list"),
        ("- [ ] task", "Checklist (click the box)"),
        ("> quote", "Blockquote"),
        ("[text](url)", "Link (⌘-click to open)"),
        ("![](image.png)", "Image"),
        ("---", "Divider"),
        ("| a | b |", "Table")
    ]

    private let shortcuts: [(String, String)] = [
        ("⌘B / ⌘I", "Bold / italic"),
        ("⇧⌘X / ⇧⌘H", "Strikethrough / highlight"),
        ("⌘E", "Inline code"),
        ("⌥⌘C", "Code block"),
        ("⌘K", "Link"),
        ("⌘1 – ⌘3 / ⌘0", "Heading / plain text"),
        ("⇧⌘8", "Bulleted list"),
        ("⇧⌘L", "Checklist"),
        ("⌘↩", "Check / uncheck task"),
        ("⌥↑ / ⌥↓", "Move line up / down"),
        ("Tab / ⇧Tab", "Indent / outdent"),
        ("⇧⌘P", "Show all syntax"),
        ("⌃F / ⌘P", "Search notes")
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            section("Syntax", rows: syntax, monospacedKeys: true)
            section("Shortcuts", rows: shortcuts, monospacedKeys: false)
        }
        .padding(18)
        .frame(width: 600)
    }

    private func section(_ title: String, rows: [(String, String)], monospacedKeys: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .padding(.bottom, 3)
            ForEach(rows, id: \.0) { row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.0)
                        .font(monospacedKeys ? .system(size: 11.5, design: .monospaced) : .system(size: 11.5, weight: .medium))
                        .foregroundStyle(monospacedKeys ? AppTheme.code : Color.primary)
                        .frame(width: monospacedKeys ? 118 : 96, alignment: .leading)
                    Text(row.1)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

final class ImageAwareTextView: NSTextView {
    var importImages: ([ImageImport]) -> String? = { _ in nil }
    var onDidInsertImages: () -> Void = {}
    /// The fenced code block holding a location, from the styler.
    var codeFence: (Int) -> NSRange? = { _ in nil }
    var noteURL: URL?
    /// A text view built on a custom layout manager doesn't own its storage.
    var ownedStorage: NSTextStorage?
    var onUndo: () -> Void = {}
    var onRedo: () -> Void = {}
    var canUndo: () -> Bool = { false }
    var canRedo: () -> Bool = { false }

    @objc func undo(_ sender: Any?) { onUndo() }
    @objc func redo(_ sender: Any?) { onRedo() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return canUndo()
        case #selector(redo(_:)): return canRedo()
        default: return super.validateUserInterfaceItem(item)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if toggleCheckbox(at: point) { return }
        if event.modifierFlags.contains(.command), openLink(at: point) { return }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let layoutManager = layoutManager as? MarkdownLayoutManager,
              let storage = textStorage,
              let container = textContainer else { return }
        let visible = layoutManager.glyphRange(forBoundingRect: visibleRect, in: container)
        let chars = layoutManager.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        storage.enumerateAttribute(.mdCheckbox, in: chars) { value, run, _ in
            guard value != nil else { return }
            addCursorRect(layoutManager.checkboxRect(forCharacter: run.location, origin: textContainerOrigin), cursor: .pointingHand)
        }
    }

    /// Room to scroll the last line up from the bottom edge while typing. It's
    /// part of the text view, not a scroll inset, so clicking down there still
    /// lands in the text and puts the caret at the end.
    private static let overscroll: CGFloat = 160

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if isVerticallyResizable, let layoutManager, let textContainer {
            let content = layoutManager.usedRect(for: textContainer).height + textContainerInset.height * 2
            // Only notes taller than the window need it.
            if content > minSize.height {
                size.height = max(size.height, content + Self.overscroll)
            }
        }
        super.setFrameSize(size)
    }

    /// Copy plain Markdown: the styled text uses invisible fonts for hidden
    /// syntax, which would paste as garbage into rich-text apps.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.string]
    }

    private func checkbox(at point: NSPoint) -> NSRange? {
        guard let layoutManager = layoutManager as? MarkdownLayoutManager,
              let storage = textStorage,
              let container = textContainer,
              storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let index = layoutManager.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        for candidate in [index, index - 1, index - 2, index + 1] where candidate >= 0 && candidate < storage.length {
            var run = NSRange()
            guard storage.attribute(.mdCheckbox, at: candidate, effectiveRange: &run) != nil else { continue }
            let box = layoutManager.checkboxRect(forCharacter: run.location, origin: origin).insetBy(dx: -4, dy: -4)
            if box.contains(point) { return run }
        }
        return nil
    }

    private func toggleCheckbox(at point: NSPoint) -> Bool {
        guard let run = checkbox(at: point) else { return false }
        toggleTask(boxAt: run.location)
        return true
    }

    /// Flips `[ ]` ↔ `[x]` at `location`, as an undoable edit that leaves the caret alone.
    private func toggleTask(boxAt location: Int) {
        let ns = string as NSString
        let mark = NSRange(location: location + 1, length: 1)
        guard NSMaxRange(mark) < ns.length else { return }
        let replacement = ns.substring(with: mark) == " " ? "x" : " "
        replaceText(in: mark, with: replacement)
    }

    private func replaceText(in range: NSRange, with text: String) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
    }

    private func openLink(at point: NSPoint) -> Bool {
        guard let storage = textStorage, storage.length > 0, let container = textContainer, let layoutManager else { return false }
        let origin = textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let index = layoutManager.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard index < storage.length, let target = storage.attribute(.mdLink, at: index, effectiveRange: nil) as? String else {
            return false
        }
        if let url = URL(string: target), url.scheme != nil {
            NSWorkspace.shared.open(url)
        } else if let base = noteURL?.deletingLastPathComponent() {
            NSWorkspace.shared.open(base.appendingPathComponent(target.removingPercentEncoding ?? target))
        }
        return true
    }

    /// Brings the insertion point back into view after the text changed.
    ///
    /// AppKit scrolls to the caret as it inserts, but that is not the last word
    /// on where the caret ends up: the highlighter re-lays out the document
    /// straight afterwards, and every edit we make ourselves — continuing a
    /// list, indenting, wrapping a selection, dropping an image — moves the
    /// selection with `setSelectedRange`, which does not scroll at all. Both
    /// leave the caret off screen, so re-assert it once the text has settled.
    func scrollCaretIntoView() {
        let length = (string as NSString).length
        let caret = min(NSMaxRange(selectedRange()), length)
        scrollRangeToVisible(NSRange(location: caret, length: 0))
    }

    override func paste(_ sender: Any?) {
        if insertImages(from: NSPasteboard.general) {
            return
        }
        if pasteURLAsLink() {
            return
        }
        pasteAsPlainText(sender)
    }

    /// Pasting a URL over selected text links the text to it.
    private func pasteURLAsLink() -> Bool {
        let sel = selectedRange()
        guard sel.length > 0,
              let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              pasted.hasPrefix("http://") || pasted.hasPrefix("https://"),
              !pasted.contains(where: \.isWhitespace) else { return false }
        let label = (string as NSString).substring(with: sel)
        guard !label.contains("\n") else { return false }
        insertText("[\(label)](\(pasted))", replacementRange: sel)
        return true
    }

    /// Swaps the selected lines with the line above or below, keeping them selected.
    private func moveLines(up: Bool) {
        let ns = string as NSString
        let sel = selectedRange()
        let block = ns.lineRange(for: sel)
        if up {
            guard block.location > 0 else { return }
            let above = ns.lineRange(for: NSRange(location: block.location - 1, length: 0))
            var moving = ns.substring(with: block)
            var other = ns.substring(with: above)
            // The last line has no newline of its own; borrow the one above.
            if !moving.hasSuffix("\n") {
                moving += "\n"
                other.removeLast()
            }
            let span = NSRange(location: above.location, length: above.length + block.length)
            insertText(moving + other, replacementRange: span)
            setSelectedRange(NSRange(location: sel.location - above.length, length: sel.length))
        } else {
            guard NSMaxRange(block) < ns.length else { return }
            let below = ns.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
            var moving = ns.substring(with: block)
            var other = ns.substring(with: below)
            if !other.hasSuffix("\n") {
                other += "\n"
                moving.removeLast()
            }
            let span = NSRange(location: block.location, length: block.length + below.length)
            insertText(other + moving, replacementRange: span)
            setSelectedRange(NSRange(location: sel.location + nsLen(other), length: sel.length))
        }
        scrollCaretIntoView()
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if insertImages(from: NSPasteboard.general) {
            return
        }
        super.pasteAsPlainText(sender)
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == [.control], chars == "v" {
            paste(nil)
            return
        }
        // ⌘Z normally arrives through the Edit menu; ⌃Z works too.
        if chars == "z", mods == [.control] || mods == [.command] {
            onUndo()
            return
        }
        if chars == "z", mods == [.control, .shift] || mods == [.command, .shift] {
            onRedo()
            return
        }
        if mods == [.command], chars == "b" {
            wrapPairOrInsert(open: "**", close: "**")
            return
        }
        if mods == [.command], chars == "i" {
            wrapPairOrInsert(open: "*", close: "*")
            return
        }
        // Arrow keys also carry the function and numeric-pad flags.
        let keys = mods.intersection([.command, .option, .control, .shift])
        if keys == [.option], event.keyCode == 126 || event.keyCode == 125 {
            moveLines(up: event.keyCode == 126)
            return
        }

        let typingMods = mods.subtracting([.shift, .capsLock])
        if typingMods.isEmpty, let raw = event.characters, handleTypingPair(raw) {
            return
        }

        super.keyDown(with: event)
    }

    override func insertTab(_ sender: Any?) {
        indentLines(outdent: false)
    }

    override func insertBacktab(_ sender: Any?) {
        indentLines(outdent: true)
    }

    override func insertNewline(_ sender: Any?) {
        if continueCodeBlock() { return }
        if continueMarkdownList() { return }
        super.insertNewline(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        if removeEmptyListMarker() { return }
        if deleteEmptyPair() { return }
        super.deleteBackward(sender)
    }

    /// Backspace between an auto-inserted pair like `(|)` removes both halves.
    private func deleteEmptyPair() -> Bool {
        let sel = selectedRange()
        let ns = string as NSString
        guard sel.length == 0, sel.location > 0, sel.location < ns.length else { return false }
        let open = ns.substring(with: NSRange(location: sel.location - 1, length: 1))
        let close = ns.substring(with: NSRange(location: sel.location, length: 1))
        guard Self.autoPairOpeners.contains(open), Self.wrapPairs[open]?.1 == close else { return false }
        insertText("", replacementRange: NSRange(location: sel.location - 1, length: 2))
        return true
    }

    @objc func applyMarkdownBold(_ sender: Any?) {
        wrapPairOrInsert(open: "**", close: "**")
    }

    @objc func applyMarkdownItalic(_ sender: Any?) {
        wrapPairOrInsert(open: "*", close: "*")
    }

    @objc func applyMarkdownStrikethrough(_ sender: Any?) {
        wrapPairOrInsert(open: "~~", close: "~~")
    }

    @objc func applyMarkdownHighlight(_ sender: Any?) {
        wrapPairOrInsert(open: "==", close: "==")
    }

    @objc func applyMarkdownCode(_ sender: Any?) {
        wrapPairOrInsert(open: "`", close: "`")
    }

    @objc func applyMarkdownLink(_ sender: Any?) {
        let sel = selectedRange()
        let selected = (string as NSString).substring(with: sel)
        if selected.hasPrefix("http://") || selected.hasPrefix("https://") {
            insertText("[](\(selected))", replacementRange: sel)
            setSelectedRange(NSRange(location: sel.location + 1, length: 0))
        } else {
            insertText("[\(selected)]()", replacementRange: sel)
            setSelectedRange(NSRange(location: sel.location + nsLen(selected) + 3, length: 0))
        }
    }

    @objc func applyMarkdownCodeBlock(_ sender: Any?) {
        let sel = selectedRange()
        let ns = string as NSString
        if sel.length > 0 {
            _ = wrapFence(selected: ns.substring(with: sel), range: sel, ns: ns)
            return
        }
        let line = ns.lineRange(for: sel)
        let isBlank = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let prefix = isBlank || sel.location == line.location ? "" : "\n"
        insertText(prefix + "```\n\n```", replacementRange: sel)
        setSelectedRange(NSRange(location: sel.location + nsLen(prefix) + 4, length: 0))
    }

    /// Selected text becomes inline math; on an empty line this starts a
    /// `$$` display block, and mid-line it inserts an empty `$…$`.
    @objc func applyMath(_ sender: Any?) {
        let sel = selectedRange()
        let ns = string as NSString
        if sel.length > 0 {
            let selected = ns.substring(with: sel)
            if selected.contains("\n") {
                insertText("$$\n" + selected + "\n$$", replacementRange: sel)
                setSelectedRange(NSRange(location: sel.location + 3, length: nsLen(selected)))
            } else {
                _ = wrapPair(open: "$", close: "$")
            }
            return
        }
        let line = ns.lineRange(for: sel)
        let isBlank = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isBlank {
            insertText("$$\n\n$$", replacementRange: sel)
            setSelectedRange(NSRange(location: sel.location + 3, length: 0))
        } else {
            insertPair(open: "$", close: "$")
        }
    }

    @objc func applyHeading1(_ sender: Any?) { setLinePrefix(heading: 1) }
    @objc func applyHeading2(_ sender: Any?) { setLinePrefix(heading: 2) }
    @objc func applyHeading3(_ sender: Any?) { setLinePrefix(heading: 3) }
    @objc func applyBodyText(_ sender: Any?) { setLinePrefix(heading: 0) }

    @objc func toggleBulletList(_ sender: Any?) {
        toggleListPrefix("- ")
    }

    @objc func toggleChecklist(_ sender: Any?) {
        toggleListPrefix("- [ ] ")
    }

    /// Checks or unchecks the task on each selected line.
    @objc func toggleTaskDone(_ sender: Any?) {
        let ns = string as NSString
        let lines = ns.lineRange(for: selectedRange())
        var boxes: [Int] = []
        ns.enumerateSubstrings(in: lines, options: [.byLines]) { line, range, _, _ in
            guard let line, let match = Self.listRegex.firstMatch(in: line, range: NSRange(location: 0, length: self.nsLen(line))),
                  match.range(at: 3).location != NSNotFound else { return }
            // Group 3 is " [ ]"; the box starts one past its space.
            boxes.append(range.location + match.range(at: 3).location + 1)
        }
        if boxes.isEmpty {
            toggleChecklist(sender)
            return
        }
        // One edit for all the boxes, so one ⌘Z puts them all back.
        let selection = selectedRange()
        let updated = NSMutableString(string: ns.substring(with: lines))
        for box in boxes {
            let mark = NSRange(location: box + 1 - lines.location, length: 1)
            updated.replaceCharacters(in: mark, with: updated.substring(with: mark) == " " ? "x" : " ")
        }
        replaceText(in: lines, with: updated as String)
        setSelectedRange(selection)
    }

    /// Makes the current line a heading of `level`, or plain text for 0;
    /// choosing the level a line already has turns it back into plain text.
    private func setLinePrefix(heading level: Int) {
        let ns = string as NSString
        let sel = selectedRange()
        let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        var text = ns.substring(with: line)
        if text.hasSuffix("\n") { text.removeLast() }
        let hashes = text.prefix { $0 == "#" }.count
        let existing = hashes > 0 && hashes <= 6 && (text.count == hashes || text.dropFirst(hashes).first == " ")
            ? hashes : 0
        let body = existing > 0 ? String(text.dropFirst(existing)).drop { $0 == " " } : Substring(text)
        let target = existing == level ? 0 : level
        let prefix = target > 0 ? String(repeating: "#", count: target) + " " : ""
        let oldPrefixLength = nsLen(text) - nsLen(String(body))
        let replaced = NSRange(location: line.location, length: nsLen(text))
        insertText(prefix + body, replacementRange: replaced)
        let shift = nsLen(prefix) - oldPrefixLength
        let caret = max(line.location + nsLen(prefix), sel.location + shift)
        setSelectedRange(NSRange(location: caret, length: sel.length))
    }

    /// Adds `prefix` to each selected line, or removes it if every line has it.
    private func toggleListPrefix(_ prefix: String) {
        let ns = string as NSString
        let sel = selectedRange()
        let lines = ns.lineRange(for: sel)
        var text = ns.substring(with: lines)
        let endsWithNewline = text.hasSuffix("\n")
        if endsWithNewline { text.removeLast() }
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let allHave = parts.allSatisfy { $0.drop { $0 == " " || $0 == "\t" }.hasPrefix(prefix) }
        let output = parts.map { line -> String in
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            var rest = String(line.dropFirst(indent.count))
            if allHave {
                rest.removeFirst(prefix.count)
                return indent + rest
            }
            // Swap an existing list marker rather than stacking a second one.
            if let match = Self.listRegex.firstMatch(in: rest, range: NSRange(location: 0, length: nsLen(rest))) {
                rest = slice(rest, match.range(at: 5))
            }
            return indent + prefix + rest
        }
        var replacement = output.joined(separator: "\n")
        if endsWithNewline { replacement += "\n" }
        insertText(replacement, replacementRange: lines)
        if sel.length == 0, parts.count == 1 {
            let caret = lines.location + nsLen(output[0])
            setSelectedRange(NSRange(location: caret, length: 0))
        } else {
            setSelectedRange(NSRange(location: lines.location, length: nsLen(replacement) - (endsWithNewline ? 1 : 0)))
        }
    }

    /// Return inside a code block keeps the line's indentation; return after
    /// an opening fence also writes the closing one.
    private func continueCodeBlock() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let beforeCaret = ns.substring(with: NSRange(location: line.location, length: sel.location - line.location))
        let indent = String(beforeCaret.prefix { $0 == " " || $0 == "\t" })
        let trimmed = beforeCaret.dropFirst(indent.count)

        if let fence = codeFence(sel.location) {
            let openLine = ns.lineRange(for: NSRange(location: fence.location, length: 0))
            // On the opening fence of a block that already has a body, a
            // plain newline is all that's wanted.
            if line.location != openLine.location || !trimmed.hasPrefix("```") {
                insertText("\n" + indent, replacementRange: sel)
                return true
            }
            if NSMaxRange(fence) < ns.length || ns.substring(with: fence).hasSuffix("```") {
                return false
            }
        }

        guard trimmed.hasPrefix("```"), !trimmed.dropFirst(3).contains("`"),
              sel.location == NSMaxRange(line) - (ns.substring(with: line).hasSuffix("\n") ? 1 : 0) else {
            return false
        }
        insertText("\n" + indent + "\n" + indent + "```", replacementRange: sel)
        setSelectedRange(NSRange(location: sel.location + 1 + nsLen(indent), length: 0))
        return true
    }

    /// Backspace right after an empty list marker removes the marker.
    private func removeEmptyListMarker() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0, sel.location > 0 else { return false }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let beforeCaret = ns.substring(with: NSRange(location: line.location, length: sel.location - line.location))
        let full = NSRange(location: 0, length: nsLen(beforeCaret))
        guard let match = Self.listRegex.firstMatch(in: beforeCaret, range: full),
              match.range(at: 5).length == 0 else { return false }
        let indent = slice(beforeCaret, match.range(at: 1))
        insertText(indent, replacementRange: NSRange(location: line.location, length: full.length))
        return true
    }

    // MARK: - Markdown typing

    private static let wrapPairs: [String: (String, String)] = [
        "`": ("`", "`"),
        "*": ("*", "*"),
        "_": ("_", "_"),
        "~": ("~~", "~~"),
        "\"": ("\"", "\""),
        "'": ("'", "'"),
        "(": ("(", ")"),
        "[": ("[", "]"),
        "{": ("{", "}")
    ]

    /// Auto-insert the closer when typing these with an empty selection.
    /// Backticks, quotes-as-apostrophes, `*`, and `_` are left alone so lists
    /// and contractions still type naturally.
    private static let autoPairOpeners: Set<String> = ["(", "[", "{", "\""]
    private static let skipClosers: Set<String> = [")", "]", "}", "\"", "'"]

    private func handleTypingPair(_ raw: String) -> Bool {
        guard (raw as NSString).length == 1 else { return false }
        let sel = selectedRange()

        if sel.length > 0, let pair = Self.wrapPairs[raw] {
            if raw == "`" {
                return wrapBackticks()
            }
            return wrapPair(open: pair.0, close: pair.1)
        }

        guard sel.length == 0 else { return false }

        if Self.skipClosers.contains(raw), skipIfNext(equals: raw) {
            return true
        }
        if Self.autoPairOpeners.contains(raw), let pair = Self.wrapPairs[raw] {
            insertPair(open: pair.0, close: pair.1)
            return true
        }
        return false
    }

    private func wrapBackticks() -> Bool {
        let sel = selectedRange()
        guard sel.length > 0 else { return false }
        let ns = string as NSString
        let selected = ns.substring(with: sel)
        if selected.contains("\n") {
            return wrapFence(selected: selected, range: sel, ns: ns)
        }
        return wrapPair(open: "`", close: "`")
    }

    @discardableResult
    private func wrapPair(open: String, close: String) -> Bool {
        let sel = selectedRange()
        guard sel.length > 0 else { return false }
        let ns = string as NSString
        if unwrapPair(open: open, close: close, range: sel, ns: ns) {
            return true
        }
        let selected = ns.substring(with: sel)
        insertText(open + selected + close, replacementRange: sel)
        setSelectedRange(NSRange(location: sel.location + nsLen(open), length: sel.length))
        return true
    }

    private func wrapPairOrInsert(open: String, close: String) {
        if selectedRange().length == 0, let word = currentWordRange() {
            setSelectedRange(word)
        }
        if !wrapPair(open: open, close: close) {
            insertPair(open: open, close: close)
        }
    }

    private func insertPair(open: String, close: String) {
        let sel = selectedRange()
        insertText(open + close, replacementRange: sel)
        setSelectedRange(NSRange(location: sel.location + nsLen(open), length: 0))
    }

    private func unwrapPair(open: String, close: String, range: NSRange, ns: NSString) -> Bool {
        let selected = ns.substring(with: range)
        let openLen = nsLen(open)
        let closeLen = nsLen(close)

        if range.length >= openLen + closeLen,
           selected.hasPrefix(open),
           selected.hasSuffix(close) {
            let innerLen = range.length - openLen - closeLen
            let inner = ns.substring(with: NSRange(location: range.location + openLen, length: innerLen))
            insertText(inner, replacementRange: range)
            setSelectedRange(NSRange(location: range.location, length: innerLen))
            return true
        }

        if range.location >= openLen, NSMaxRange(range) + closeLen <= ns.length {
            let before = ns.substring(with: NSRange(location: range.location - openLen, length: openLen))
            let after = ns.substring(with: NSRange(location: NSMaxRange(range), length: closeLen))
            if before == open, after == close {
                let expanded = NSRange(
                    location: range.location - openLen,
                    length: range.length + openLen + closeLen
                )
                insertText(selected, replacementRange: expanded)
                setSelectedRange(NSRange(location: expanded.location, length: range.length))
                return true
            }
        }
        return false
    }

    private func wrapFence(selected: String, range: NSRange, ns: NSString) -> Bool {
        if let inner = fencedInner(selected) {
            insertText(inner, replacementRange: range)
            setSelectedRange(NSRange(location: range.location, length: nsLen(inner)))
            return true
        }

        var open = "```\n"
        var close = selected.hasSuffix("\n") ? "```" : "\n```"
        if range.location > 0 {
            let prev = ns.substring(with: NSRange(location: range.location - 1, length: 1))
            if prev != "\n" {
                open = "\n```\n"
            }
        }
        if !selected.hasSuffix("\n"), NSMaxRange(range) < ns.length {
            let next = ns.substring(with: NSRange(location: NSMaxRange(range), length: 1))
            if next != "\n" {
                close = "\n```\n"
            }
        }

        insertText(open + selected + close, replacementRange: range)
        setSelectedRange(NSRange(location: range.location + nsLen(open), length: nsLen(selected)))
        return true
    }

    private func fencedInner(_ selected: String) -> String? {
        var text = selected
        if text.hasSuffix("\n") {
            text.removeLast()
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 2,
              lines.first?.hasPrefix("```") == true,
              lines.last?.hasPrefix("```") == true else { return nil }
        return lines.dropFirst().dropLast().joined(separator: "\n")
    }

    private func skipIfNext(equals char: String) -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let ns = string as NSString
        let len = nsLen(char)
        guard sel.location + len <= ns.length else { return false }
        if ns.substring(with: NSRange(location: sel.location, length: len)) == char {
            setSelectedRange(NSRange(location: sel.location + len, length: 0))
            return true
        }
        return false
    }

    private func currentWordRange() -> NSRange? {
        let ns = string as NSString
        let loc = min(selectedRange().location, ns.length)
        let word = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        var start = loc
        var end = loc
        while start > 0 {
            let ch = ns.substring(with: NSRange(location: start - 1, length: 1))
            if ch.unicodeScalars.allSatisfy({ word.contains($0) }) {
                start -= 1
            } else {
                break
            }
        }
        while end < ns.length {
            let ch = ns.substring(with: NSRange(location: end, length: 1))
            if ch.unicodeScalars.allSatisfy({ word.contains($0) }) {
                end += 1
            } else {
                break
            }
        }
        let range = NSRange(location: start, length: end - start)
        return range.length > 0 ? range : nil
    }

    private func indentLines(outdent: Bool) {
        let ns = string as NSString
        let sel = selectedRange()
        let lineRange = ns.lineRange(for: sel)
        let original = ns.substring(with: lineRange)
        let endsWithNL = original.hasSuffix("\n")
        let body = endsWithNL ? String(original.dropLast()) : original
        let parts = body.split(separator: "\n", omittingEmptySubsequences: false)

        var firstDelta = 0
        var output: [String] = []
        for (index, part) in parts.enumerated() {
            let line = String(part)
            if outdent {
                let drop = indentPrefixLength(line)
                if index == 0 { firstDelta = -drop }
                output.append(String(line.dropFirst(drop)))
            } else {
                if index == 0 { firstDelta = 2 }
                output.append("  " + line)
            }
        }

        var replacement = output.joined(separator: "\n")
        if endsWithNL { replacement += "\n" }
        insertText(replacement, replacementRange: lineRange)

        if sel.length > 0 {
            let selectLen = nsLen(replacement) - (endsWithNL ? 1 : 0)
            setSelectedRange(NSRange(location: lineRange.location, length: max(0, selectLen)))
        } else {
            let lineStart = ns.lineRange(for: NSRange(location: sel.location, length: 0)).location
            let column = sel.location - lineStart
            let newColumn = max(0, column + firstDelta)
            setSelectedRange(NSRange(location: lineRange.location + newColumn, length: 0))
        }
    }

    private func indentPrefixLength(_ line: String) -> Int {
        if line.hasPrefix("\t") { return 1 }
        var count = 0
        for character in line {
            guard character == " ", count < 2 else { break }
            count += 1
        }
        return count
    }

    private func continueMarkdownList() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }

        let ns = string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        if sel.location == lineRange.location {
            return false
        }

        var line = ns.substring(with: lineRange)
        let hadNewline = line.hasSuffix("\n")
        if hadNewline { line.removeLast() }

        let full = NSRange(location: 0, length: nsLen(line))

        if let match = Self.listRegex.firstMatch(in: line, range: full) {
            let indent = slice(line, match.range(at: 1))
            let marker = slice(line, match.range(at: 2))
            let task = match.range(at: 3).location != NSNotFound ? slice(line, match.range(at: 3)) : ""
            let spaces = slice(line, match.range(at: 4))
            let rest = slice(line, match.range(at: 5))

            if rest.isEmpty {
                return terminatePrefixedLine(lineRange: lineRange, indent: indent, hadNewline: hadNewline)
            }

            let nextMarker = incrementedListMarker(marker)
            let nextTask = task.isEmpty ? "" : " [ ]"
            insertText("\n" + indent + nextMarker + nextTask + spaces, replacementRange: sel)
            return true
        }

        if let match = Self.quoteRegex.firstMatch(in: line, range: full) {
            let indent = slice(line, match.range(at: 1))
            let arrows = slice(line, match.range(at: 2))
            let space = slice(line, match.range(at: 3))
            let rest = slice(line, match.range(at: 4))
            if rest.isEmpty {
                return terminatePrefixedLine(lineRange: lineRange, indent: indent, hadNewline: hadNewline)
            }
            insertText("\n" + indent + arrows + space, replacementRange: sel)
            return true
        }

        return false
    }

    private func terminatePrefixedLine(lineRange: NSRange, indent: String, hadNewline: Bool) -> Bool {
        insertText(indent + (hadNewline ? "\n" : ""), replacementRange: lineRange)
        setSelectedRange(NSRange(location: lineRange.location + nsLen(indent), length: 0))
        return true
    }

    private func incrementedListMarker(_ marker: String) -> String {
        let digits = marker.prefix { $0.isNumber }
        guard !digits.isEmpty, let value = Int(digits) else { return marker }
        return "\(value + 1)" + marker.dropFirst(digits.count)
    }

    private func slice(_ line: String, _ range: NSRange) -> String {
        (line as NSString).substring(with: range)
    }

    private func nsLen(_ string: String) -> Int {
        (string as NSString).length
    }

    private static let listRegex = try! NSRegularExpression(
        pattern: #"^([ \t]*)([-*+]|\d+[.)])( \[[ xX]\])?([ \t]+)(.*)$"#
    )
    private static let quoteRegex = try! NSRegularExpression(
        pattern: #"^([ \t]*)(>+)([ \t]?)(.*)$"#
    )

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !ImageImport.collect(from: sender.draggingPasteboard).isEmpty {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !ImageImport.collect(from: sender.draggingPasteboard).isEmpty {
            moveInsertionPoint(to: sender)
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        moveInsertionPoint(to: sender)
        if insertImages(from: sender.draggingPasteboard) {
            return true
        }
        return super.performDragOperation(sender)
    }

    @discardableResult
    private func insertImages(from pasteboard: NSPasteboard) -> Bool {
        let imports = ImageImport.collect(from: pasteboard)
        guard !imports.isEmpty, let markdown = importImages(imports) else { return false }
        insertMarkdown(markdown)
        return true
    }

    func insertMarkdown(_ markdown: String) {
        let ns = string as NSString
        let range = selectedRange()
        var prefix = ""
        var suffix = "\n"

        if range.location > 0 {
            let previous = ns.substring(with: NSRange(location: range.location - 1, length: 1))
            if previous != "\n" {
                prefix = "\n\n"
            } else if range.location > 1 {
                let previous2 = ns.substring(with: NSRange(location: range.location - 2, length: 1))
                if previous2 != "\n" {
                    prefix = "\n"
                }
            }
        }

        let end = range.location + range.length
        if end < ns.length {
            let next = ns.substring(with: NSRange(location: end, length: 1))
            if next != "\n" {
                suffix = "\n\n"
            }
        }

        insertText(prefix + markdown + suffix, replacementRange: range)
        onDidInsertImages()
    }

    private func moveInsertionPoint(to sender: NSDraggingInfo) {
        let point = convert(sender.draggingLocation, from: nil)
        let index = characterIndexForInsertion(at: point)
        setSelectedRange(NSRange(location: index, length: 0))
    }
}

@MainActor
final class EditorDropHandle: ObservableObject {
    weak var textView: ImageAwareTextView?
    private var dropToken = UUID()
    private var appKitHandledAt: Date?

    func appKitDidHandleDrop() {
        appKitHandledAt = Date()
        dropToken = UUID()
    }

    func handleDrop(_ providers: [NSItemProvider], importImages: @escaping ([ImageImport]) -> String?) -> Bool {
        if let appKitHandledAt, Date().timeIntervalSince(appKitHandledAt) < 0.25 {
            return true
        }
        let token = UUID()
        dropToken = token
        Task { @MainActor in
            let imports = await ImageImport.load(from: providers)
            guard dropToken == token else { return }
            guard !imports.isEmpty, let markdown = importImages(imports) else { return }
            textView?.insertMarkdown(markdown)
        }
        return true
    }
}

/// Thin scroll bars that only show while scrolling, even when System Settings
/// asks for always-visible ones (as it does with a mouse plugged in). Put it
/// in a SwiftUI `ScrollView`'s background, or call `apply(to:)` directly.
struct OverlayScrollers: NSViewRepresentable {
    final class Finder: NSView {
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let scroll = enclosingScrollView else { return }
            OverlayScrollers.apply(to: scroll)
            // The system resets the style when the preference changes.
            observer = observer ?? NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak scroll] _ in
                if let scroll { OverlayScrollers.apply(to: scroll) }
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    static func apply(to scroll: NSScrollView) {
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScroller?.controlSize = .small
    }

    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class DropForwardingScrollView: NSScrollView {
    /// Always thin overlay scroll bars; see `OverlayScrollers`.
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }

    private var textView: ImageAwareTextView? {
        documentView as? ImageAwareTextView
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        textView?.draggingEntered(sender) ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        textView?.draggingUpdated(sender) ?? super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        textView?.performDragOperation(sender) ?? super.performDragOperation(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if textView != nil, !ImageImport.collect(from: sender.draggingPasteboard).isEmpty {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        textView?.draggingExited(sender)
        super.draggingExited(sender)
    }
}
