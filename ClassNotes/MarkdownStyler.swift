import AppKit
import ImageIO

extension NSAttributedString.Key {
    /// Fenced code block; the value is the block's left indent (`NSNumber`).
    static let mdCodeBlock = NSAttributedString.Key("ClassNotes.mdCodeBlock")
    /// Blockquote; the value is where its bar sits (`NSNumber`).
    static let mdQuote = NSAttributedString.Key("ClassNotes.mdQuote")
    /// List bullet drawn in place of `-`, `*`, or `+`; the value is the nesting level.
    static let mdBullet = NSAttributedString.Key("ClassNotes.mdBullet")
    /// Task checkbox drawn over `[ ]`; the value is 1 when checked.
    static let mdCheckbox = NSAttributedString.Key("ClassNotes.mdCheckbox")
    /// Horizontal rule drawn across a `---` line.
    static let mdRule = NSAttributedString.Key("ClassNotes.mdRule")
    /// Image drawn under its Markdown; the value is the file path.
    static let mdImage = NSAttributedString.Key("ClassNotes.mdImage")
    /// Link destination, opened with ⌘-click.
    static let mdLink = NSAttributedString.Key("ClassNotes.mdLink")
    /// Display math drawn under a `$$` block's last line; the value is a `MathBox`.
    static let mdMathBlock = NSAttributedString.Key("ClassNotes.mdMathBlock")
    /// Inline math drawn over its hidden `$…$` source; the value is a `MathBox`.
    static let mdInlineMath = NSAttributedString.Key("ClassNotes.mdInlineMath")
}

/// Styles Markdown source so it reads like the rendered note while the text
/// itself stays plain Markdown. Syntax markers are hidden everywhere except on
/// the lines being edited, so there is nothing to render separately and no
/// whole-document parse: only the lines an edit touches are restyled.
enum MarkdownStyler {
    struct Context {
        /// Whole lines that show their raw syntax — the ones holding the caret.
        var revealed: NSRange?
        /// Show raw syntax everywhere.
        var revealAll = false
        /// Folder relative image paths resolve against.
        var baseURL: URL?

        func reveals(_ line: NSRange) -> Bool {
            revealAll || holdsCaret(line)
        }

        /// Whether `line` is being edited, regardless of `revealAll`.
        func holdsCaret(_ line: NSRange) -> Bool {
            guard let revealed else { return false }
            if NSIntersectionRange(line, revealed).length > 0 { return true }
            // An empty last line has no characters to intersect.
            return line.length == 0 && revealed.location == line.location
        }
    }

    enum Metrics {
        static let bodySize: CGFloat = 15
        static let codeSize: CGFloat = 13
        static let indentStep: CGFloat = 22
        static let bulletColumn: CGFloat = 26
        static let checkboxColumn: CGFloat = 24
        static let quoteColumn: CGFloat = 18
        static let codePadding: CGFloat = 14
        static let lineSpacing: CGFloat = 4
        static let maxImageWidth: CGFloat = 640
        static let maxImageHeight: CGFloat = 380
        static let imageGap: CGFloat = 8
        static let mathGap: CGFloat = 10
    }

    enum Fonts {
        static let body = NSFont.systemFont(ofSize: Metrics.bodySize)
        static let code = NSFont.monospacedSystemFont(ofSize: Metrics.codeSize, weight: .regular)
        static let inlineCode = NSFont.monospacedSystemFont(ofSize: Metrics.bodySize - 1.5, weight: .regular)
        static let fence = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        static let digits = NSFont.monospacedDigitSystemFont(ofSize: Metrics.bodySize, weight: .regular)
        /// Characters set in this font take up no room, which is how syntax
        /// markers disappear without leaving the text.
        static let hidden = NSFont.systemFont(ofSize: 0.01)

        /// Every line is at least this tall, so a line whose characters are
        /// all hidden (a fresh `- `) doesn't collapse.
        static let bodyLineHeight = ceil(NSLayoutManager().defaultLineHeight(for: body))
        static let codeLineHeight = ceil(NSLayoutManager().defaultLineHeight(for: code))

        static func heading(_ level: Int) -> NSFont {
            switch level {
            case 1: return .systemFont(ofSize: 27, weight: .bold)
            case 2: return .systemFont(ofSize: 22, weight: .bold)
            case 3: return .systemFont(ofSize: 18.5, weight: .semibold)
            case 4: return .systemFont(ofSize: 16, weight: .semibold)
            default: return .systemFont(ofSize: Metrics.bodySize, weight: .semibold)
            }
        }

        static func adding(_ trait: NSFontTraitMask, to font: NSFont) -> NSFont {
            if trait == .boldFontMask, font.isFixedPitch {
                return .monospacedSystemFont(ofSize: font.pointSize, weight: .bold)
            }
            return NSFontManager.shared.convert(font, toHaveTrait: trait)
        }
    }

    enum Palette {
        static let text = NSColor(AppTheme.text)
        static let strong = NSColor(AppTheme.strong)
        static let muted = NSColor(AppTheme.muted)
        static let punctuation = NSColor(AppTheme.punctuation)
        static let code = NSColor(AppTheme.code)
        static let codeBackground = NSColor(AppTheme.codeBackground)
        static let codeBlockBackground = NSColor.white.withAlphaComponent(0.055)
        static let codeBlockBorder = NSColor.white.withAlphaComponent(0.08)
        static let quote = NSColor(AppTheme.quote)
        static let quoteBar = NSColor.white.withAlphaComponent(0.22)
        static let list = NSColor(AppTheme.listMarker)
        static let link = NSColor(AppTheme.link)
        static let url = NSColor(AppTheme.url)
        static let strike = NSColor(AppTheme.strike)
        static let html = NSColor(AppTheme.html)
        static let heading = NSColor(AppTheme.heading)
        static let divider = NSColor.white.withAlphaComponent(0.14)
        static let highlight = NSColor(red: 250 / 255, green: 204 / 255, blue: 21 / 255, alpha: 0.28)
        static let keyword = NSColor(red: 199 / 255, green: 146 / 255, blue: 234 / 255, alpha: 1)
        static let string = NSColor(red: 163 / 255, green: 214 / 255, blue: 145 / 255, alpha: 1)
        static let number = NSColor(red: 247 / 255, green: 178 / 255, blue: 103 / 255, alpha: 1)
        static let comment = NSColor(red: 120 / 255, green: 124 / 255, blue: 138 / 255, alpha: 1)
    }

    static let bodyParagraph: NSParagraphStyle = paragraph()

    static let defaultAttributes: [NSAttributedString.Key: Any] = [
        .font: Fonts.body,
        .foregroundColor: Palette.text,
        .paragraphStyle: bodyParagraph
    ]

    private static let hiddenAttributes: [NSAttributedString.Key: Any] = [
        .font: Fonts.hidden,
        .foregroundColor: NSColor.clear
    ]

    // MARK: - Styling

    /// Every fenced code block and `$$` math block in the document. These are
    /// the only constructs that span lines, so they decide how far an edit's
    /// restyle must reach.
    static func fences(in ns: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        Patterns.fence.enumerateMatches(in: ns as String, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            if let match { ranges.append(match.range) }
        }
        return ranges
    }

    /// Restyles `region`, which must cover whole lines and every fence it touches.
    static func style(_ storage: NSTextStorage, in region: NSRange, fences: [NSRange], context: Context) {
        let ns = storage.string as NSString
        guard region.length > 0 else { return }
        storage.beginEditing()
        storage.setAttributes(defaultAttributes, range: region)

        // Ranges inline styling must leave alone: code, and images drawn whole.
        var skip: [NSRange] = []
        var touchingFences: [NSRange] = []
        for fence in fences {
            if fence.location > NSMaxRange(region) { break }
            if NSMaxRange(fence) < region.location { continue }
            let block = ns.lineRange(for: fence)
            guard NSIntersectionRange(block, region).length > 0 else { continue }
            if isMath(ns, fence) {
                styleMathBlock(storage, ns: ns, block: block, context: context)
            } else {
                styleFence(storage, ns: ns, fence: block, context: context)
            }
            touchingFences.append(block)
            skip.append(block)
        }

        var fenceIndex = 0
        ns.enumerateSubstrings(in: region, options: [.byLines, .substringNotRequired]) { _, line, enclosing, _ in
            while fenceIndex < touchingFences.count, NSMaxRange(touchingFences[fenceIndex]) <= line.location {
                fenceIndex += 1
            }
            if fenceIndex < touchingFences.count, touchingFences[fenceIndex].location <= line.location {
                return
            }
            if styleLine(storage, ns: ns, line: line, enclosing: enclosing, context: context) {
                skip.append(line)
            }
        }

        styleInline(storage, ns: ns, region: region, skip: &skip, context: context)
        storage.endEditing()
    }

    // MARK: Lines

    /// Styles one line's block syntax. Returns true when the line is drawn as
    /// a whole (an image) and inline styling should skip it.
    private static func styleLine(
        _ storage: NSTextStorage,
        ns: NSString,
        line: NSRange,
        enclosing: NSRange,
        context: Context
    ) -> Bool {
        guard line.length > 0 else { return false }
        let reveal = context.reveals(enclosing)
        let indent = leadingWhitespace(ns, line)
        // A line of only spaces or tabs has nothing after its indent to look
        // at; leave it as typed so the caret stays full height.
        guard indent < line.length else { return false }
        let indentWidth = styleIndent(storage, ns: ns, at: line.location, length: indent)
        let first = ns.character(at: line.location + indent)

        // Plain prose is by far the most common line, so skip every pattern
        // unless the first character could start some block syntax.
        guard Self.blockStarters.contains(first) else {
            if indent > 0 {
                storage.addAttribute(.paragraphStyle, value: paragraph(head: indentWidth), range: enclosing)
            }
            return false
        }

        let text = ns.substring(with: line)
        let full = NSRange(location: 0, length: line.length)
        func absolute(_ range: NSRange) -> NSRange {
            NSRange(location: line.location + range.location, length: range.length)
        }

        if indent == 0, let match = Patterns.heading.firstMatch(in: text, range: full) {
            let level = match.range(at: 1).length
            let font = Fonts.heading(level)
            storage.addAttributes([.font: font, .foregroundColor: Palette.heading], range: line)
            let marker = absolute(match.range(at: 0))
            if reveal {
                storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: marker)
            } else {
                storage.addAttributes(hiddenAttributes, range: marker)
            }
            let before: CGFloat = [0, 18, 14, 10, 8, 6, 6][level]
            storage.addAttribute(
                .paragraphStyle,
                value: paragraph(spacingBefore: before, spacingAfter: level <= 2 ? 6 : 3),
                range: enclosing
            )
            return false
        }

        if Patterns.rule.firstMatch(in: text, range: full) != nil {
            if reveal {
                storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: line)
            } else {
                storage.addAttributes(hiddenAttributes, range: line)
                storage.addAttribute(.mdRule, value: true, range: line)
                storage.addAttribute(.paragraphStyle, value: paragraph(minLineHeight: 22), range: enclosing)
            }
            return false
        }

        if let match = Patterns.list.firstMatch(in: text, range: full) {
            styleListItem(storage, ns: ns, match: match, line: line, enclosing: enclosing, indent: indent, indentWidth: indentWidth)
            return false
        }

        if let match = Patterns.quote.firstMatch(in: text, range: full) {
            let marker = absolute(match.range(at: 1))
            let depth = CGFloat(ns.substring(with: marker).filter { $0 == ">" }.count)
            let column = Metrics.quoteColumn * depth
            if reveal {
                storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: marker)
            } else {
                storage.addAttributes(hiddenAttributes, range: marker)
                storage.addAttribute(.kern, value: column, range: NSRange(location: marker.location, length: 1))
            }
            let body = NSRange(location: NSMaxRange(marker), length: NSMaxRange(line) - NSMaxRange(marker))
            storage.addAttribute(.foregroundColor, value: Palette.quote, range: body)
            storage.addAttribute(.mdQuote, value: NSNumber(value: Double(indentWidth)), range: enclosing)
            storage.addAttribute(.paragraphStyle, value: paragraph(head: indentWidth + column), range: enclosing)
            return false
        }

        if first == UInt16(UnicodeScalar("|").value) {
            storage.addAttributes([.font: Fonts.code], range: line)
            let isDivider = Patterns.tableDivider.firstMatch(in: text, range: full) != nil
            if isDivider {
                storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: line)
            } else {
                for index in line.location..<NSMaxRange(line) where ns.character(at: index) == Self.pipe {
                    storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: NSRange(location: index, length: 1))
                }
            }
            storage.addAttribute(
                .paragraphStyle,
                value: paragraph(head: indentWidth, lineSpacing: 2, minLineHeight: Fonts.codeLineHeight),
                range: enclosing
            )
            return false
        }

        if let match = Patterns.imageLine.firstMatch(in: text, range: full),
           let url = resolveImage(ns.substring(with: absolute(match.range(at: 1))), base: context.baseURL),
           let size = NoteImageCache.size(at: url) {
            let fitted = fit(size, width: Metrics.maxImageWidth, height: Metrics.maxImageHeight)
            if reveal {
                storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: line)
            } else {
                storage.addAttributes(hiddenAttributes, range: line)
            }
            storage.addAttribute(.mdImage, value: url.path as NSString, range: line)
            storage.addAttribute(
                .paragraphStyle,
                value: paragraph(head: indentWidth, spacingAfter: fitted.height + Metrics.imageGap * 2, minLineHeight: 0),
                range: enclosing
            )
            return true
        }

        if indent > 0 {
            storage.addAttribute(.paragraphStyle, value: paragraph(head: indentWidth), range: enclosing)
        }
        return false
    }

    private static func styleListItem(
        _ storage: NSTextStorage,
        ns: NSString,
        match: NSTextCheckingResult,
        line: NSRange,
        enclosing: NSRange,
        indent: Int,
        indentWidth: CGFloat
    ) {
        func absolute(_ range: NSRange) -> NSRange {
            NSRange(location: line.location + range.location, length: range.length)
        }
        let marker = absolute(match.range(at: 2))
        let gap = absolute(match.range(at: 3))
        let markerText = ns.substring(with: marker)
        let isBullet = markerText.count == 1 && "-*+".contains(markerText)
        var head = indentWidth
        let box = match.range(at: 4)
        let isTask = box.location != NSNotFound
        let boxRange = isTask ? absolute(box) : NSRange(location: NSNotFound, length: 0)

        // The spaces the caret sits after on a fresh `- ` stay in the body
        // font, just invisible, so the caret keeps its height; the marker's
        // kern makes up the rest of the column.
        let caretGap = isTask
            ? NSRange(location: boxRange.location + 3, length: NSMaxRange(boxRange) - boxRange.location - 3)
            : gap
        let caretGapWidth = visibleGapWidth(ns, caretGap)
        if caretGapWidth > 0 {
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: caretGap)
        } else if caretGap.length > 0 {
            storage.addAttributes(hiddenAttributes, range: caretGap)
        }
        if isTask, gap.length > 0 {
            storage.addAttributes(hiddenAttributes, range: gap)
        }

        if isBullet, isTask {
            // The checkbox stands in for the bullet.
            storage.addAttributes(hiddenAttributes, range: marker)
        } else if isBullet {
            let level = Int((indentWidth / Metrics.indentStep).rounded())
            storage.addAttributes(hiddenAttributes, range: marker)
            storage.addAttribute(.mdBullet, value: NSNumber(value: level), range: marker)
            let reserved = isTask ? 0 : caretGapWidth
            storage.addAttribute(.kern, value: Metrics.bulletColumn - reserved, range: marker)
            head += Metrics.bulletColumn
        } else {
            let natural = (markerText as NSString).size(withAttributes: [.font: Fonts.digits]).width
            let column = max(Metrics.bulletColumn + 2, natural + 7)
            let reserved = isTask ? 0 : caretGapWidth
            storage.addAttributes([.font: Fonts.digits, .foregroundColor: Palette.list], range: marker)
            storage.addAttribute(.kern, value: column - natural - reserved, range: NSRange(location: NSMaxRange(marker) - 1, length: 1))
            head += column
        }

        if isTask {
            let checked = ns.substring(with: NSRange(location: boxRange.location + 1, length: 1)).lowercased() == "x"
            storage.addAttributes(hiddenAttributes, range: NSRange(location: boxRange.location, length: 3))
            storage.addAttribute(.mdCheckbox, value: NSNumber(value: checked ? 1 : 0), range: NSRange(location: boxRange.location, length: 3))
            storage.addAttribute(.kern, value: Metrics.checkboxColumn - caretGapWidth, range: NSRange(location: boxRange.location, length: 1))
            head += Metrics.checkboxColumn
            if checked {
                let rest = NSRange(location: NSMaxRange(boxRange), length: NSMaxRange(line) - NSMaxRange(boxRange))
                storage.addAttributes([
                    .foregroundColor: Palette.muted,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: Palette.punctuation
                ], range: rest)
            }
        }

        storage.addAttribute(.paragraphStyle, value: paragraph(head: head, spacingAfter: 2), range: enclosing)
    }

    /// Width of a run of spaces in the body font, or 0 if it holds a tab,
    /// whose width depends on where it lands.
    private static func visibleGapWidth(_ ns: NSString, _ range: NSRange) -> CGFloat {
        guard range.length > 0 else { return 0 }
        let text = ns.substring(with: range)
        guard !text.contains("\t") else { return 0 }
        return (text as NSString).size(withAttributes: [.font: Fonts.body]).width
    }

    /// Leading whitespace keeps its characters but takes a fixed width per
    /// level, so nesting reads the same in a proportional font.
    private static func styleIndent(_ storage: NSTextStorage, ns: NSString, at location: Int, length: Int) -> CGFloat {
        guard length > 0 else { return 0 }
        var width: CGFloat = 0
        for index in location..<(location + length) {
            let step = ns.character(at: index) == Self.tab ? Metrics.indentStep : Metrics.indentStep / 2
            storage.addAttributes(hiddenAttributes, range: NSRange(location: index, length: 1))
            storage.addAttribute(.kern, value: step, range: NSRange(location: index, length: 1))
            width += step
        }
        return width
    }

    // MARK: Math

    /// Whether a block from `fences(in:)` is `$$` math rather than code.
    static func isMath(_ ns: NSString, _ block: NSRange) -> Bool {
        let first = ns.substring(with: ns.lineRange(for: NSRange(location: block.location, length: 0)))
        return first.trimmingCharacters(in: .whitespaces).hasPrefix("$$")
    }

    /// The source stays visible as LaTeX; the typeset formula is drawn under
    /// the block's last line, in room made by that line's paragraph spacing.
    private static func styleMathBlock(_ storage: NSTextStorage, ns: NSString, block: NSRange, context: Context) {
        let editing = context.reveals(block)
        storage.addAttributes([
            .font: Fonts.code,
            .foregroundColor: editing ? Palette.code : Palette.muted
        ], range: block)
        storage.addAttribute(
            .paragraphStyle,
            value: paragraph(lineSpacing: 2, minLineHeight: Fonts.codeLineHeight),
            range: block
        )

        let source = ns.substring(with: block)
        guard let open = source.range(of: "$$"),
              let close = source.range(of: "$$", options: .backwards),
              open.upperBound <= close.lowerBound else { return }
        for marker in [open, close] {
            let range = NSRange(marker, in: source)
            storage.addAttribute(
                .foregroundColor,
                value: Palette.punctuation,
                range: NSRange(location: block.location + range.location, length: range.length)
            )
        }
        let latex = String(source[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !latex.isEmpty else { return }

        let box = MathRenderer.render(latex, display: true)
        let lastLine = ns.lineRange(for: NSRange(location: max(block.location, NSMaxRange(block) - 1), length: 0))
        var content = lastLine
        while content.length > 0, [10, 13].contains(ns.character(at: NSMaxRange(content) - 1)) {
            content.length -= 1
        }
        storage.addAttribute(.mdMathBlock, value: box, range: content.length > 0 ? content : lastLine)
        storage.addAttribute(
            .paragraphStyle,
            value: paragraph(
                spacingAfter: box.size.height + Metrics.mathGap * 2,
                lineSpacing: 2,
                minLineHeight: Fonts.codeLineHeight
            ),
            range: lastLine
        )
    }

    // MARK: Code blocks

    private static func styleFence(_ storage: NSTextStorage, ns: NSString, fence: NSRange, context: Context) {
        let openLine = ns.lineRange(for: NSRange(location: fence.location, length: 0))
        let openText = ns.substring(with: openLine)
        let indentLength = openText.prefix { $0 == " " || $0 == "\t" }.utf16.count
        let indentWidth = openText.prefix(indentLength).reduce(CGFloat(0)) {
            $0 + ($1 == "\t" ? Metrics.indentStep : Metrics.indentStep / 2)
        }

        storage.addAttributes([.font: Fonts.code, .foregroundColor: Palette.code], range: fence)
        storage.addAttribute(.mdCodeBlock, value: NSNumber(value: Double(indentWidth)), range: fence)
        let inset = indentWidth + Metrics.codePadding
        storage.addAttribute(.paragraphStyle, value: paragraph(head: inset, firstLine: inset, tail: -Metrics.codePadding, lineSpacing: 2, minLineHeight: Fonts.codeLineHeight), range: fence)

        // The closing fence is the last line, unless the block runs to the end
        // of the note unclosed.
        var lines: [NSRange] = []
        ns.enumerateSubstrings(in: fence, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            lines.append(line)
        }
        guard let open = lines.first else { return }
        let closeIsFence = lines.count > 1
            && ns.substring(with: lines[lines.count - 1]).trimmingCharacters(in: .whitespaces).hasPrefix("```")
        let body = lines.dropFirst().dropLast(closeIsFence ? 1 : 0)

        styleFenceLine(storage, ns: ns, line: open, context: context)
        if closeIsFence, let close = lines.last {
            styleFenceLine(storage, ns: ns, line: close, context: context)
        }
        for line in body {
            // Code under a list item is indented with it; that shared indent
            // is layout, not code.
            let strip = min(indentLength, leadingWhitespace(ns, line))
            if strip > 0 {
                storage.addAttributes(hiddenAttributes, range: NSRange(location: line.location, length: strip))
            }
            highlightCode(storage, ns: ns, line: line)
        }
    }

    private static func styleFenceLine(_ storage: NSTextStorage, ns: NSString, line: NSRange, context: Context) {
        storage.addAttributes([.font: Fonts.fence, .foregroundColor: Palette.punctuation], range: line)
        guard !context.reveals(line) else { return }
        // Hide the backticks but keep the language name as a quiet label.
        let text = ns.substring(with: line)
        if let ticks = text.range(of: "```") {
            let end = text.utf16.distance(from: text.startIndex, to: ticks.upperBound)
            storage.addAttributes(hiddenAttributes, range: NSRange(location: line.location, length: end))
        }
    }

    private static func highlightCode(_ storage: NSTextStorage, ns: NSString, line: NSRange) {
        guard line.length > 0 else { return }
        let text = ns.substring(with: line)
        let full = NSRange(location: 0, length: line.length)
        var painted: [NSRange] = []
        func paint(_ regex: NSRegularExpression, _ color: NSColor) {
            regex.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match, !overlaps(match.range, painted) else { return }
                storage.addAttribute(
                    .foregroundColor,
                    value: color,
                    range: NSRange(location: line.location + match.range.location, length: match.range.length)
                )
                painted.append(match.range)
            }
        }
        paint(CodePatterns.comment, Palette.comment)
        paint(CodePatterns.string, Palette.string)
        paint(CodePatterns.keyword, Palette.keyword)
        paint(CodePatterns.number, Palette.number)
    }

    // MARK: Inline

    private static func styleInline(
        _ storage: NSTextStorage,
        ns: NSString,
        region: NSRange,
        skip: inout [NSRange],
        context: Context
    ) {
        let string = ns as String
        func each(_ regex: NSRegularExpression, _ body: (NSTextCheckingResult, Bool) -> Void) {
            regex.enumerateMatches(in: string, range: region) { match, _, _ in
                guard let match, !overlaps(match.range, skip) else { return }
                body(match, context.reveals(ns.lineRange(for: match.range)))
            }
        }
        func marker(_ range: NSRange, reveal: Bool) {
            guard range.location != NSNotFound, range.length > 0 else { return }
            if reveal {
                storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: range)
            } else {
                storage.addAttributes(hiddenAttributes, range: range)
            }
        }

        each(Patterns.inlineCode) { match, reveal in
            let inner = match.range(at: 2)
            storage.addAttributes([
                .font: Fonts.inlineCode,
                .foregroundColor: Palette.code,
                .backgroundColor: Palette.codeBackground
            ], range: inner)
            marker(match.range(at: 1), reveal: reveal)
            marker(match.range(at: 3), reveal: reveal)
            skip.append(match.range)
        }

        // Inline math shows its source on the line being edited and the typeset
        // formula everywhere else, drawn over the hidden source. Raw LaTeX is
        // unreadable, so this holds even when all syntax is shown.
        each(Patterns.inlineMath) { match, _ in
            let range = match.range
            let reveal = context.holdsCaret(ns.lineRange(for: range))
            skip.append(range)
            let latex = ns.substring(with: match.range(at: 1))
            let box = reveal ? nil : MathRenderer.render(latex, display: false)
            guard let box, box.image != nil else {
                storage.addAttributes([.font: Fonts.inlineCode, .foregroundColor: Palette.code], range: range)
                storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: NSRange(location: range.location, length: 1))
                storage.addAttribute(.foregroundColor, value: Palette.punctuation, range: NSRange(location: NSMaxRange(range) - 1, length: 1))
                return
            }
            storage.addAttributes(hiddenAttributes, range: range)
            let first = NSRange(location: range.location, length: 1)
            storage.addAttribute(.mdInlineMath, value: box, range: first)
            storage.addAttribute(.kern, value: box.size.width + 2, range: first)
        }

        each(Patterns.link) { match, reveal in
            let label = match.range(at: 2)
            let destination = match.range(at: 3)
            let url = ns.substring(with: destination)
            storage.addAttributes([
                .foregroundColor: Palette.link,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: Palette.link.withAlphaComponent(0.4),
                .mdLink: url
            ], range: label)
            marker(NSRange(location: match.range.location, length: label.location - match.range.location), reveal: reveal)
            let tail = NSRange(location: NSMaxRange(label), length: NSMaxRange(match.range) - NSMaxRange(label))
            marker(tail, reveal: reveal)
            if reveal {
                storage.addAttribute(.foregroundColor, value: Palette.url, range: destination)
            }
            skip.append(match.range)
        }

        each(Patterns.autolink) { match, _ in
            let url = ns.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            storage.addAttributes([
                .foregroundColor: Palette.link,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: Palette.link.withAlphaComponent(0.4),
                .mdLink: url
            ], range: match.range)
            skip.append(match.range)
        }

        func wrapped(_ regex: NSRegularExpression, markerLength: Int, _ apply: (NSRange) -> Void) {
            each(regex) { match, reveal in
                let range = match.range
                guard range.length > markerLength * 2 else { return }
                let inner = NSRange(location: range.location + markerLength, length: range.length - markerLength * 2)
                apply(inner)
                marker(NSRange(location: range.location, length: markerLength), reveal: reveal)
                marker(NSRange(location: NSMaxRange(range) - markerLength, length: markerLength), reveal: reveal)
            }
        }

        wrapped(Patterns.bold, markerLength: 2) { inner in
            addTrait(.boldFontMask, to: storage, in: inner)
            storage.addAttribute(.foregroundColor, value: Palette.strong, range: inner)
        }
        wrapped(Patterns.italic, markerLength: 1) { inner in
            addTrait(.italicFontMask, to: storage, in: inner)
        }
        wrapped(Patterns.strike, markerLength: 2) { inner in
            storage.addAttributes([
                .foregroundColor: Palette.strike,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: Palette.strike
            ], range: inner)
        }
        wrapped(Patterns.highlight, markerLength: 2) { inner in
            storage.addAttribute(.backgroundColor, value: Palette.highlight, range: inner)
        }

        each(Patterns.html) { match, _ in
            storage.addAttribute(.foregroundColor, value: Palette.html, range: match.range)
        }
    }

    private static func addTrait(_ trait: NSFontTraitMask, to storage: NSTextStorage, in range: NSRange) {
        storage.enumerateAttribute(.font, in: range) { value, run, _ in
            guard let font = value as? NSFont, font.pointSize > 1 else { return }
            storage.addAttribute(.font, value: Fonts.adding(trait, to: font), range: run)
        }
    }

    // MARK: - Helpers

    /// `head` is where wrapped lines start. The first line starts at the
    /// margin because its own indent and list marker are kerned to width.
    static func paragraph(
        head: CGFloat = 0,
        firstLine: CGFloat = 0,
        tail: CGFloat = 0,
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 2,
        lineSpacing: CGFloat = Metrics.lineSpacing,
        minLineHeight: CGFloat = Fonts.bodyLineHeight
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = firstLine
        style.headIndent = head
        style.tailIndent = tail
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = spacingAfter
        style.lineSpacing = lineSpacing
        style.minimumLineHeight = minLineHeight
        style.tabStops = []
        style.defaultTabInterval = Metrics.indentStep
        return style
    }

    static func leadingWhitespace(_ ns: NSString, _ line: NSRange) -> Int {
        var count = 0
        while count < line.length {
            let char = ns.character(at: line.location + count)
            guard char == Self.space || char == Self.tab else { break }
            count += 1
        }
        return count
    }

    static func resolveImage(_ raw: String, base: URL?) -> URL? {
        let path = raw.removingPercentEncoding ?? raw
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        if path.contains("://") {
            let url = URL(string: raw)
            return url?.isFileURL == true ? url : nil
        }
        return base?.appendingPathComponent(path)
    }

    static func fit(_ size: NSSize, width: CGFloat, height: CGFloat) -> NSSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(1, width / size.width, height / size.height)
        return NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    private static func overlaps(_ range: NSRange, _ skip: [NSRange]) -> Bool {
        skip.contains { NSIntersectionRange(range, $0).length > 0 }
    }

    private static let space = UInt16(UnicodeScalar(" ").value)
    private static let tab = UInt16(UnicodeScalar("\t").value)
    private static let pipe = UInt16(UnicodeScalar("|").value)
    private static let blockStarters: Set<UInt16> = Set("#-*+_>|!0123456789".utf16)

    private enum Patterns {
        /// A code fence, or a `$$` math block (no blank lines inside, as in TeX).
        static let fence = regex(
            "^[ \\t]*```[^`\\n]*\\n[\\s\\S]*?(?:^[ \\t]*```[ \\t]*$|\\z)"
                + "|^[ \\t]*\\$\\$(?:(?!\\n[ \\t]*\\n)[\\s\\S])*?\\$\\$[ \\t]*$"
        )
        /// `$…$`, Pandoc-style: no space just inside the dollars and no digit
        /// right after, so prices like "$5 and $10" stay text.
        static let inlineMath = regex("(?<![\\\\$])\\$(?=[^\\s$])((?:[^$\\n\\\\]|\\\\.)+?)(?<=\\S)\\$(?![\\d$])")
        static let heading = regex("^(#{1,6})(?:[ \\t]+|$)")
        static let rule = regex("^[ \\t]*([-*_])(?:[ \\t]*\\1){2,}[ \\t]*$")
        static let list = regex("^([ \\t]*)([-*+]|\\d{1,9}[.)])([ \\t]+|$)(\\[[ xX]\\](?:[ \\t]+|$))?")
        static let quote = regex("^[ \\t]*((?:>[ \\t]?)+)")
        static let tableDivider = regex("^[ \\t]*\\|?[ \\t:|-]+$")
        static let imageLine = regex("^[ \\t]*!\\[[^\\]\\n]*\\]\\(([^)\\s]+)(?:[ \\t]+\"[^\"\\n]*\")?\\)[ \\t]*$")
        static let inlineCode = regex("(`)([^`\\n]+)(`)")
        static let link = regex("(!?)\\[([^\\]\\n]+)\\]\\(([^)\\n]*)\\)")
        static let autolink = regex("<?https?://[^\\s>)]+>?")
        static let bold = regex("(\\*\\*|__)(?=\\S)([^\\n]+?)(?<=\\S)\\1")
        static let italic = regex("(?<![*\\w])\\*(?![*\\s])([^*\\n]+?)(?<=\\S)\\*(?!\\*)|(?<![\\w_])_(?![_\\s])([^_\\n]+?)(?<=\\S)_(?![\\w_])")
        static let strike = regex("~~(?=\\S)([^~\\n]+?)(?<=\\S)~~")
        static let highlight = regex("==(?=\\S)([^=\\n]+?)(?<=\\S)==")
        static let html = regex("</?[a-zA-Z][\\w:-]*(?:[ \\t][^>\\n]*)?/?>")
    }

    private enum CodePatterns {
        static let comment = regex("(?://|#|--|;;).*$|/\\*.*?\\*/")
        static let string = regex("\"(?:[^\"\\\\\\n]|\\\\.)*\"|'(?:[^'\\\\\\n]|\\\\.)*'")
        static let number = regex("\\b(?:0x[0-9a-fA-F]+|\\d+(?:\\.\\d+)?)\\b")
        static let keyword = regex(
            "\\b(?:def|val|var|let|const|func|function|fn|return|if|else|elif|for|while|do|match|case|switch|"
                + "break|continue|class|struct|enum|trait|object|interface|impl|extends|implements|import|from|"
                + "package|module|export|public|private|protected|static|final|override|new|this|self|super|"
                + "true|false|null|nil|None|True|False|void|int|long|double|float|bool|boolean|char|string|"
                + "String|Int|Boolean|Unit|try|catch|throw|throws|finally|async|await|yield|lambda|in|is|as|"
                + "and|or|not|with|pass|where|type|typedef|sealed|mut|pub|use|loop|end|then)\\b"
        )
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }
}

extension MarkdownStyler {
    /// Restyles only what an edit or a caret move touched, so typing stays
    /// cheap no matter how long the note gets. Falls back to a full pass when
    /// an edit changes how code fences pair up, since that restyles everything
    /// below it.
    struct Incremental {
        var revealAll = false
        var baseURL: URL?
        private(set) var fences: [NSRange] = []
        private var pending: NSRange?
        private var pendingDelta = 0
        /// Lines currently showing raw syntax.
        private var revealed: NSRange?

        private var context: Context {
            Context(revealed: revealed, revealAll: revealAll, baseURL: baseURL)
        }

        mutating func styleAll(_ textView: NSTextView) {
            pending = nil
            pendingDelta = 0
            guard let storage = textView.textStorage else { return }
            let ns = storage.string as NSString
            revealed = Self.revealedLines(in: textView)
            fences = MarkdownStyler.fences(in: ns)
            MarkdownStyler.style(storage, in: NSRange(location: 0, length: ns.length), fences: fences, context: context)
            textView.typingAttributes = defaultAttributes
        }

        mutating func noteEdit(_ range: NSRange, delta: Int) {
            if let pending {
                // Earlier pending range, shifted if this edit landed before it.
                var shifted = pending
                if range.location <= pending.location {
                    shifted.location = max(0, shifted.location + delta)
                }
                self.pending = NSUnionRange(shifted, range)
            } else {
                pending = range
            }
            pendingDelta += delta
            if var lines = revealed {
                if range.location < lines.location {
                    lines.location = max(0, lines.location + delta)
                } else if range.location <= NSMaxRange(lines) {
                    lines.length = max(0, lines.length + delta)
                }
                revealed = lines
            }
        }

        mutating func stylePending(_ textView: NSTextView) {
            guard let dirty = pending else { return }
            guard let storage = textView.textStorage else { return }
            let ns = storage.string as NSString
            let length = ns.length
            let delta = pendingDelta
            pending = nil
            pendingDelta = 0

            let newFences = MarkdownStyler.fences(in: ns)
            let oldFences = fences
            fences = newFences

            let dirtyStart = min(dirty.location, length)
            let dirtyEnd = min(NSMaxRange(dirty), length)
            let oldDirtyEnd = dirtyEnd - delta

            // Fences away from the edit must be exactly where they were, just
            // shifted by the edit; anything else means the pairing changed.
            let untouchedOld = oldFences.compactMap { fence -> NSRange? in
                if NSMaxRange(fence) < dirtyStart { return fence }
                if fence.location > oldDirtyEnd {
                    return NSRange(location: fence.location + delta, length: fence.length)
                }
                return nil
            }
            let untouchedNew = newFences.filter {
                NSMaxRange($0) < dirtyStart || $0.location > dirtyEnd
            }
            guard untouchedOld == untouchedNew else {
                styleAll(textView)
                return
            }

            var start = dirtyStart
            var end = dirtyEnd
            for fence in oldFences where NSMaxRange(fence) >= dirtyStart && fence.location <= oldDirtyEnd {
                start = min(start, fence.location)
                end = max(end, min(length, NSMaxRange(fence) + delta))
            }
            // The lines that showed syntax before the edit, and the ones that
            // show it now, both need restyling along with the edit itself.
            let nowRevealed = Self.revealedLines(in: textView)
            for lines in [revealed, nowRevealed].compactMap({ $0 }) {
                start = min(start, min(lines.location, length))
                end = max(end, min(NSMaxRange(lines), length))
            }
            revealed = nowRevealed
            // Reach one past the edit so a newline that just started a line
            // restyles that line too.
            end = min(length, end + 1)
            restyle(storage, NSRange(location: start, length: end - start))
            textView.typingAttributes = defaultAttributes
        }

        /// The caret moved: swap which lines show their syntax.
        mutating func selectionChanged(_ textView: NSTextView) {
            // Even with all syntax shown, inline math swaps to source on the
            // caret's line, so the caret line is always tracked.
            guard pending == nil, let storage = textView.textStorage else { return }
            let now = Self.revealedLines(in: textView)
            guard now != revealed else { return }
            let before = revealed
            revealed = now
            let length = storage.length
            for lines in [before, now].compactMap({ $0 }) {
                let clamped = NSIntersectionRange(lines, NSRange(location: 0, length: length))
                restyle(storage, NSRange(location: clamped.location, length: clamped.length))
            }
        }

        /// The fenced code block holding `location`, if any. `$$` math blocks
        /// are tracked alongside fences but aren't code.
        func fence(containing location: Int, in ns: NSString) -> NSRange? {
            fences.first {
                $0.location <= location && location <= NSMaxRange($0) && !MarkdownStyler.isMath(ns, $0)
            }
        }

        private func restyle(_ storage: NSTextStorage, _ range: NSRange) {
            let ns = storage.string as NSString
            var start = range.location
            var end = NSMaxRange(range)
            for fence in fences where NSMaxRange(fence) >= start && fence.location <= end {
                start = min(start, fence.location)
                end = max(end, NSMaxRange(fence))
            }
            let region = ns.lineRange(for: NSRange(location: start, length: end - start))
            MarkdownStyler.style(storage, in: region, fences: fences, context: context)
        }

        private static func revealedLines(in textView: NSTextView) -> NSRange? {
            let ns = textView.string as NSString
            var selection = textView.selectedRange()
            selection.location = min(selection.location, ns.length)
            selection.length = min(selection.length, ns.length - selection.location)
            // Revealing a huge selection would restyle most of the note; the
            // line under the caret is what matters there.
            if selection.length > 4_000 {
                selection = NSRange(location: NSMaxRange(selection), length: 0)
            }
            return ns.lineRange(for: selection)
        }
    }
}

/// Image sizes and bitmaps for images shown inline, keyed by file path.
enum NoteImageCache {
    private static let images = NSCache<NSString, NSImage>()
    private static var sizes: [String: NSSize] = [:]
    private static var missing: Set<String> = []

    static func size(at url: URL) -> NSSize? {
        let path = url.path
        if let size = sizes[path] { return size }
        if missing.contains(path) { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = props[kCGImagePropertyPixelHeight] as? CGFloat else {
            missing.insert(path)
            return nil
        }
        // Screenshots are saved at 144 dpi; show them at their point size.
        let dpi = props[kCGImagePropertyDPIWidth] as? CGFloat ?? 72
        let scale = dpi > 72 ? 72 / dpi : 1
        let size = NSSize(width: width * scale, height: height * scale)
        sizes[path] = size
        return size
    }

    static func image(at path: String) -> NSImage? {
        if let image = images.object(forKey: path as NSString) { return image }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        images.setObject(image, forKey: path as NSString)
        return image
    }

    /// Forget a path so a file that appears later (a pasted image) is found.
    static func forget(_ path: String) {
        missing.remove(path)
        sizes[path] = nil
        images.removeObject(forKey: path as NSString)
    }
}
