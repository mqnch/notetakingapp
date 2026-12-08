import AppKit

/// Draws the parts of a styled note that aren't characters: code block
/// backgrounds, quote bars, rules, bullets, checkboxes, images, and math. The
/// styler marks where each goes with attributes; this only paints what is on
/// screen, so it costs nothing for the rest of a long note.
final class MarkdownLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    override init() {
        super.init()
        allowsNonContiguousLayout = true
        delegate = self
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        allowsNonContiguousLayout = true
        delegate = self
    }

    /// Lines holding inline math grow to fit formulas taller than the text,
    /// like fractions or sums with limits.
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard let storage = textStorage else { return false }
        let chars = characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        storage.enumerateAttribute(.mdInlineMath, in: chars) { value, _, _ in
            guard let box = value as? MathBox else { return }
            ascent = max(ascent, box.ascent)
            descent = max(descent, box.descent)
        }
        guard ascent > 0 || descent > 0 else { return false }

        let font = MarkdownStyler.Fonts.body
        let top = max(0, ceil(ascent - font.ascender) + 1)
        let bottom = max(0, ceil(descent + font.descender) + 1)
        guard top > 0 || bottom > 0 else { return false }
        baselineOffset.pointee += top
        lineFragmentRect.pointee.size.height += top + bottom
        lineFragmentUsedRect.pointee.size.height += top + bottom
        return true
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let container = textContainers.first else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let all = NSRange(location: 0, length: storage.length)
        let left = origin.x + container.lineFragmentPadding
        let width = container.size.width - container.lineFragmentPadding * 2

        var drawnBlocks: [NSRange] = []
        storage.enumerateAttribute(.mdCodeBlock, in: chars) { value, run, _ in
            guard let indent = value as? NSNumber else { return }
            // Draw the whole block, not just the slice being redrawn, or a
            // partial redraw would round corners in the middle of it.
            var block = NSRange()
            _ = storage.attribute(.mdCodeBlock, at: run.location, longestEffectiveRange: &block, in: all)
            guard !drawnBlocks.contains(block) else { return }
            drawnBlocks.append(block)
            var rect = lineRects(forCharacters: block).reduce(NSRect.null) { $0.union($1) }
            guard !rect.isNull else { return }
            let x = left + CGFloat(indent.doubleValue)
            rect = NSRect(x: x, y: origin.y + rect.minY, width: max(0, left + width - x), height: rect.height)
            let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
            MarkdownStyler.Palette.codeBlockBackground.setFill()
            path.fill()
            MarkdownStyler.Palette.codeBlockBorder.setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        storage.enumerateAttribute(.mdQuote, in: chars) { value, run, _ in
            guard let indent = value as? NSNumber else { return }
            for line in lineRects(forCharacters: run, used: true) {
                let bar = NSRect(
                    x: left + CGFloat(indent.doubleValue) + 2,
                    y: origin.y + line.minY,
                    width: 3,
                    height: line.height + MarkdownStyler.Metrics.lineSpacing
                )
                MarkdownStyler.Palette.quoteBar.setFill()
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }

        storage.enumerateAttribute(.mdRule, in: chars) { value, run, _ in
            guard value != nil else { return }
            for line in lineRects(forCharacters: run) {
                let y = (origin.y + line.midY).rounded() + 0.5
                let path = NSBezierPath()
                path.move(to: NSPoint(x: left, y: y))
                path.line(to: NSPoint(x: left + width, y: y))
                path.lineWidth = 1
                MarkdownStyler.Palette.divider.setStroke()
                path.stroke()
            }
        }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)

        storage.enumerateAttribute(.mdBullet, in: chars) { value, run, _ in
            guard let level = value as? NSNumber else { return }
            let point = baselinePoint(forCharacter: run.location, origin: origin)
            // Filled dot, then hollow, then square, as nesting deepens.
            let style = level.intValue % 3
            let side: CGFloat = style == 2 ? 4.5 : 5.5
            let center = NSPoint(x: point.x + 8, y: point.y - MarkdownStyler.Fonts.body.xHeight / 2)
            let rect = NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
            let path = style == 2 ? NSBezierPath(rect: rect) : NSBezierPath(ovalIn: rect)
            if style == 1 {
                MarkdownStyler.Palette.list.setStroke()
                path.lineWidth = 1.2
                path.stroke()
            } else {
                MarkdownStyler.Palette.list.setFill()
                path.fill()
            }
        }

        storage.enumerateAttribute(.mdCheckbox, in: chars) { value, run, _ in
            guard let checked = value as? NSNumber else { return }
            let box = checkboxRect(forCharacter: run.location, origin: origin)
            let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
            if checked.boolValue {
                MarkdownStyler.Palette.link.setFill()
                path.fill()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: box.minX + 3.2, y: box.midY + 0.2))
                tick.line(to: NSPoint(x: box.minX + 5.8, y: box.maxY - 3.4))
                tick.line(to: NSPoint(x: box.maxX - 3, y: box.minY + 3.6))
                tick.lineWidth = 1.8
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                NSColor.white.setStroke()
                tick.stroke()
            } else {
                MarkdownStyler.Palette.punctuation.setStroke()
                path.lineWidth = 1.3
                path.stroke()
            }
        }

        storage.enumerateAttribute(.mdImage, in: chars) { value, run, _ in
            guard let path = value as? String,
                  let image = NoteImageCache.image(at: path),
                  let container = textContainers.first else { return }
            let lastGlyph = glyphIndexForCharacter(at: max(run.location, NSMaxRange(run) - 1))
            let used = lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            let paragraph = storage.attribute(.paragraphStyle, at: run.location, effectiveRange: nil) as? NSParagraphStyle
            let indent = paragraph?.headIndent ?? 0
            let x = container.lineFragmentPadding + indent
            let available = container.size.width - x - container.lineFragmentPadding
            let size = MarkdownStyler.fit(
                image.size,
                width: min(available, MarkdownStyler.Metrics.maxImageWidth),
                height: MarkdownStyler.Metrics.maxImageHeight
            )
            let rect = NSRect(
                x: origin.x + x,
                y: origin.y + used.maxY + MarkdownStyler.Metrics.imageGap,
                width: size.width,
                height: size.height
            )
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }

        storage.enumerateAttribute(.mdMathBlock, in: chars) { value, run, _ in
            guard let box = value as? MathBox, let container = textContainers.first else { return }
            let lastGlyph = glyphIndexForCharacter(at: max(run.location, NSMaxRange(run) - 1))
            let used = lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            let available = container.size.width - container.lineFragmentPadding * 2
            // Too-wide formulas shrink to fit instead of running off the page.
            let scale = min(1, available / max(box.size.width, 1))
            let size = NSSize(width: box.size.width * scale, height: box.size.height * scale)
            let x = box.image == nil ? 0 : (available - size.width) / 2
            let rect = NSRect(
                x: origin.x + container.lineFragmentPadding + x,
                y: origin.y + used.maxY + MarkdownStyler.Metrics.mathGap,
                width: size.width,
                height: size.height
            )
            box.draw(in: rect)
        }

        storage.enumerateAttribute(.mdInlineMath, in: chars) { value, run, _ in
            guard let box = value as? MathBox else { return }
            let point = baselinePoint(forCharacter: run.location, origin: origin)
            box.draw(in: NSRect(x: point.x + 1, y: point.y - box.baseline, width: box.size.width, height: box.size.height))
        }
    }

    /// Where a checkbox is drawn, in text container coordinates offset by `origin`.
    func checkboxRect(forCharacter index: Int, origin: NSPoint) -> NSRect {
        let point = baselinePoint(forCharacter: index, origin: origin)
        let side: CGFloat = 14
        let xHeight = MarkdownStyler.Fonts.body.xHeight
        return NSRect(x: point.x + 1, y: point.y - xHeight / 2 - side / 2, width: side, height: side)
    }

    private func baselinePoint(forCharacter index: Int, origin: NSPoint) -> NSPoint {
        let glyph = glyphIndexForCharacter(at: index)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let location = location(forGlyphAt: glyph)
        return NSPoint(x: origin.x + line.minX + location.x, y: origin.y + line.minY + location.y)
    }

    private func lineRects(forCharacters range: NSRange, used: Bool = false) -> [NSRect] {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return [] }
        var rects: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { rect, usedRect, _, _, _ in
            rects.append(used ? NSRect(x: rect.minX, y: usedRect.minY, width: rect.width, height: usedRect.height) : rect)
        }
        return rects
    }
}
