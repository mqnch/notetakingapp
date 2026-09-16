import SwiftUI
import AppKit

struct MarkdownEditor: View {
    @Binding var text: String
    var noteURL: URL?
    var importImages: ([ImageImport]) -> String?
    var onPreviewScroll: (PreviewScrollFollow) -> Void = { _ in }
    var onChange: (String) -> Void
    @StateObject private var dropHandle = EditorDropHandle()

    var body: some View {
        EditorTextView(
            text: $text,
            noteURL: noteURL,
            importImages: importImages,
            onPreviewScroll: onPreviewScroll,
            onChange: onChange,
            dropHandle: dropHandle
        )
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
            dropHandle.handleDrop(providers, importImages: importImages)
        }
        .accessibilityLabel("Markdown editor")
    }
}

private struct EditorTextView: NSViewRepresentable {
    @Binding var text: String
    var noteURL: URL?
    var importImages: ([ImageImport]) -> String?
    var onPreviewScroll: (PreviewScrollFollow) -> Void
    var onChange: (String) -> Void
    var dropHandle: EditorDropHandle

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = DropForwardingScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        scroll.borderType = .noBorder

        let textView = ImageAwareTextView()
        textView.delegate = context.coordinator
        textView.isRichText = true
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.font = MarkdownHighlighter.defaultFont
        textView.textColor = MarkdownHighlighter.Palette.text
        textView.insertionPointColor = NSColor.white.withAlphaComponent(0.9)
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 20, height: 16)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.typingAttributes = MarkdownHighlighter.defaultAttributes
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor.white.withAlphaComponent(0.18)
        ]
        textView.string = text
        MarkdownHighlighter.highlight(textView)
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
        scroll.contentView.postsBoundsChangedNotifications = true
        textView.postsFrameChangedNotifications = true
        context.coordinator.noteURL = noteURL
        context.coordinator.startObserving(scroll: scroll, textView: textView)
        context.coordinator.reportPreviewFollow(from: textView)
        dropHandle.textView = textView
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

        if context.coordinator.noteURL != noteURL {
            context.coordinator.noteURL = noteURL
            if textView.string != text {
                textView.string = text
            }
            MarkdownHighlighter.highlight(textView)
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
            context.coordinator.invalidateLastFollow()
            context.coordinator.reportPreviewFollow(from: textView)
            return
        }

        if textView.string != text {
            let selected = textView.selectedRange()
            textView.string = text
            MarkdownHighlighter.highlight(textView)
            let maxLoc = (text as NSString).length
            let location = min(selected.location, maxLoc)
            let length = min(selected.length, max(0, maxLoc - location))
            textView.setSelectedRange(NSRange(location: location, length: length))
        }
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: EditorTextView
        var noteURL: URL?
        private var boundsObserver: NSObjectProtocol?
        private var frameObserver: NSObjectProtocol?
        private var lastFollow = PreviewScrollFollow(progress: -1)

        init(_ parent: EditorTextView) {
            self.parent = parent
            self.noteURL = parent.noteURL
        }

        deinit {
            stopObserving()
        }

        func startObserving(scroll: NSScrollView, textView: NSTextView) {
            stopObserving()
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView,
                queue: .main
            ) { [weak self, weak textView] _ in
                guard let self, let textView else { return }
                self.reportPreviewFollow(from: textView)
            }
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: textView,
                queue: .main
            ) { [weak self, weak textView] _ in
                guard let self, let textView else { return }
                self.reportPreviewFollow(from: textView)
            }
        }

        func invalidateLastFollow() {
            lastFollow = PreviewScrollFollow(progress: -1)
        }

        func reportPreviewFollow(from textView: NSTextView) {
            let follow = PreviewScrollFollow(
                progress: Self.scrollProgress(for: textView),
                pinToBottom: Self.isEditingAtBottom(textView)
            )
            guard abs(follow.progress - lastFollow.progress) > 0.001
                    || follow.pinToBottom != lastFollow.pinToBottom else { return }
            lastFollow = follow
            parent.onPreviewScroll(follow)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            parent.onChange(textView.string)
            guard !textView.hasMarkedText() else { return }
            MarkdownHighlighter.highlight(textView)
            reportPreviewFollow(from: textView)
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.reportPreviewFollow(from: textView)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            reportPreviewFollow(from: textView)
        }

        private func stopObserving() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            if let frameObserver {
                NotificationCenter.default.removeObserver(frameObserver)
            }
            boundsObserver = nil
            frameObserver = nil
        }

        private static func scrollProgress(for textView: NSTextView) -> CGFloat {
            let visible = textView.visibleRect
            let overflow = textView.bounds.height - visible.height
            guard overflow > 1 else { return 0 }
            let raw: CGFloat
            if textView.isFlipped {
                raw = visible.origin.y / overflow
            } else {
                raw = 1 - visible.origin.y / overflow
            }
            return min(1, max(0, raw))
        }

        private static func isEditingAtBottom(_ textView: NSTextView) -> Bool {
            let ns = textView.string as NSString
            let length = ns.length
            guard length > 0 else { return true }
            let caret = min(NSMaxRange(textView.selectedRange()), length)
            let lastLine = ns.lineRange(for: NSRange(location: length - 1, length: 0))
            return caret >= lastLine.location
        }
    }
}

final class ImageAwareTextView: NSTextView {
    var importImages: ([ImageImport]) -> String? = { _ in nil }
    var onDidInsertImages: () -> Void = {}

    override func mouseDown(with event: NSEvent) {
        NotificationCenter.default.post(name: .classNotesEditorFocused, object: nil)
        super.mouseDown(with: event)
    }

    override func paste(_ sender: Any?) {
        if insertImages(from: NSPasteboard.general) {
            return
        }
        pasteAsPlainText(sender)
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
        if mods == [.command], chars == "b" {
            wrapPairOrInsert(open: "**", close: "**")
            return
        }
        if mods == [.command], chars == "i" {
            wrapPairOrInsert(open: "*", close: "*")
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
        if continueMarkdownList() { return }
        super.insertNewline(sender)
    }

    @objc func applyMarkdownBold(_ sender: Any?) {
        wrapPairOrInsert(open: "**", close: "**")
    }

    @objc func applyMarkdownItalic(_ sender: Any?) {
        wrapPairOrInsert(open: "*", close: "*")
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

private final class DropForwardingScrollView: NSScrollView {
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

enum MarkdownHighlighter {
    static let fontSize: CGFloat = 14
    static let defaultFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    static let boldFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
    static let italicFont = NSFontManager.shared.convert(defaultFont, toHaveTrait: .italicFontMask)

    static let defaultAttributes: [NSAttributedString.Key: Any] = [
        .font: defaultFont,
        .foregroundColor: Palette.text,
        .backgroundColor: NSColor.clear,
        .underlineStyle: 0,
        .strikethroughStyle: 0,
        .strikethroughColor: NSColor.clear
    ]

    enum Palette {
        static let text = NSColor(AppTheme.text)
        static let strong = NSColor(AppTheme.strong)
        static let punctuation = NSColor(AppTheme.punctuation)
        static let code = NSColor(AppTheme.code)
        static let codeBackground = NSColor(AppTheme.codeBackground)
        static let quote = NSColor(AppTheme.quote)
        static let list = NSColor(AppTheme.listMarker)
        static let link = NSColor(AppTheme.link)
        static let url = NSColor(AppTheme.url)
        static let strike = NSColor(AppTheme.strike)
        static let html = NSColor(AppTheme.html)
        static let heading = NSColor(AppTheme.heading)
    }

    static func highlight(_ textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        highlight(storage)
        textView.typingAttributes = defaultAttributes
    }

    static func highlight(_ storage: NSTextStorage) {
        let ns = storage.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        storage.beginEditing()
        storage.setAttributes(defaultAttributes, range: full)

        var skip: [NSRange] = []

        enumerate(Patterns.fence, in: ns) { match in
            paint(storage, match.range, color: Palette.code)
            let start = NSRange(location: match.range.location, length: min(3, match.range.length))
            paint(storage, start, color: Palette.punctuation)
            if match.range.length >= 6 {
                let end = NSRange(location: NSMaxRange(match.range) - 3, length: 3)
                if ns.substring(with: end).hasPrefix("```") {
                    paint(storage, end, color: Palette.punctuation)
                }
            }
            skip.append(match.range)
        }

        enumerate(Patterns.inlineCode, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paint(storage, match.range, color: Palette.code, background: Palette.codeBackground)
            skip.append(match.range)
        }

        enumerate(Patterns.heading, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            let hashes = match.range(at: 1)
            paint(storage, hashes, color: Palette.punctuation)
            let body = match.range(at: 2)
            if body.location != NSNotFound {
                paint(storage, body, color: Palette.heading, font: boldFont)
            }
        }

        enumerate(Patterns.blockquote, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paint(storage, match.range, color: Palette.quote)
            let marker = match.range(at: 1)
            if marker.location != NSNotFound {
                paint(storage, marker, color: Palette.quote.withAlphaComponent(0.7))
            }
        }

        enumerate(Patterns.list, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            let marker = match.range(at: 1)
            if marker.location != NSNotFound {
                paint(storage, marker, color: Palette.list)
            }
        }

        enumerate(Patterns.task, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            let box = match.range(at: 1)
            if box.location != NSNotFound {
                paint(storage, box, color: Palette.list)
            }
        }

        enumerate(Patterns.hr, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paint(storage, match.range, color: Palette.punctuation)
        }

        enumerate(Patterns.table, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paint(storage, match.range, color: Palette.text)
            ns.enumerateSubstrings(in: match.range, options: .byComposedCharacterSequences) { substring, range, _, _ in
                if substring == "|" {
                    paint(storage, range, color: Palette.punctuation)
                }
            }
        }

        enumerate(Patterns.link, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paint(storage, match.range, color: Palette.punctuation)
            let label = match.range(at: 1)
            let destination = match.range(at: 2)
            if label.location != NSNotFound {
                paint(storage, label, color: Palette.link)
            }
            if destination.location != NSNotFound {
                paint(storage, destination, color: Palette.url)
            }
        }

        enumerate(Patterns.autolink, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paint(storage, match.range, color: Palette.link)
        }

        enumerate(Patterns.bold, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paintWrapped(storage, match.range, markerLength: 2, color: Palette.strong, font: boldFont)
        }

        enumerate(Patterns.italic, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paintWrapped(storage, match.range, markerLength: 1, font: italicFont)
        }

        enumerate(Patterns.strike, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paintWrapped(storage, match.range, markerLength: 2, color: Palette.strike, strike: true)
        }

        enumerate(Patterns.html, in: ns) { match in
            guard !overlaps(match.range, skip) else { return }
            paint(storage, match.range, color: Palette.html)
        }

        storage.endEditing()
    }

    private enum Patterns {
        static let fence = regex("^```[^\\n]*\\n[\\s\\S]*?(?:^```|\\z)")
        static let inlineCode = regex("`[^`\\n]+`")
        static let heading = regex("^(#{1,6})(?:[ \\t]+(.+?))?[ \\t]*#*[ \\t]*$")
        static let blockquote = regex("^(>+[ \\t]?)(.*)$")
        static let list = regex("^[ \\t]*([-*+]\\s+|\\d{1,9}[.)]\\s+)")
        static let task = regex("^[ \\t]*(?:[-*+]|\\d{1,9}[.)])\\s+(\\[[ xX]\\])")
        static let hr = regex("^[ \\t]*([-*_])(?:[ \\t]*\\1){2,}[ \\t]*$")
        static let table = regex("^\\|.+\\|[ \\t]*$")
        static let link = regex("!?\\[([^\\]\\n]*)\\]\\(([^)\\n]*)\\)")
        static let autolink = regex("<?https?://[^\\s>]+>?")
        static let bold = regex("(\\*\\*|__)([^\\n]+?)\\1")
        static let italic = regex("(?<!\\*)\\*(?!\\*)([^\\*\\n]+)\\*(?!\\*)|(?<![A-Za-z0-9_])_([^_\\n]+)_(?![A-Za-z0-9_])")
        static let strike = regex("~~([^~\\n]+)~~")
        static let html = regex("</?[a-zA-Z][\\w:-]*(?:\\s[^>]*)?>")
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    private static func enumerate(
        _ regex: NSRegularExpression,
        in ns: NSString,
        body: (NSTextCheckingResult) -> Void
    ) {
        let full = NSRange(location: 0, length: ns.length)
        regex.enumerateMatches(in: ns as String, options: [], range: full) { match, _, _ in
            if let match { body(match) }
        }
    }

    private static func overlaps(_ range: NSRange, _ skip: [NSRange]) -> Bool {
        skip.contains { NSIntersectionRange(range, $0).length > 0 }
    }

    private static func paint(
        _ storage: NSTextStorage,
        _ range: NSRange,
        color: NSColor? = nil,
        font: NSFont? = nil,
        background: NSColor? = nil,
        strike: Bool = false
    ) {
        guard range.location != NSNotFound, range.length > 0,
              NSMaxRange(range) <= storage.length else { return }
        if let color {
            storage.addAttribute(.foregroundColor, value: color, range: range)
        }
        if let font {
            storage.addAttribute(.font, value: font, range: range)
        }
        if let background {
            storage.addAttribute(.backgroundColor, value: background, range: range)
        }
        if strike {
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            storage.addAttribute(.strikethroughColor, value: Palette.strike, range: range)
        }
    }

    private static func paintWrapped(
        _ storage: NSTextStorage,
        _ range: NSRange,
        markerLength: Int,
        color: NSColor? = nil,
        font: NSFont? = nil,
        strike: Bool = false
    ) {
        guard range.length > markerLength * 2 else { return }
        let inner = NSRange(
            location: range.location + markerLength,
            length: range.length - markerLength * 2
        )
        paint(storage, inner, color: color, font: font, strike: strike)
        paint(storage, NSRange(location: range.location, length: markerLength), color: Palette.punctuation)
        paint(
            storage,
            NSRange(location: NSMaxRange(range) - markerLength, length: markerLength),
            color: Palette.punctuation
        )
    }
}
