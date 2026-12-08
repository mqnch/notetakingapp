import AppKit
import SwiftMath

/// A typeset LaTeX formula, ready to draw. `baseline` is measured down from
/// the top of `size`, so inline math can sit on the text's baseline.
final class MathBox: NSObject {
    let image: NSImage?
    let error: String?
    let size: NSSize
    let baseline: CGFloat

    init(image: NSImage, size: NSSize, baseline: CGFloat) {
        self.image = image
        self.error = nil
        self.size = size
        self.baseline = baseline
    }

    init(error: String) {
        self.image = nil
        self.error = error
        let size = (error as NSString).size(withAttributes: MathRenderer.errorAttributes)
        self.size = NSSize(width: ceil(size.width), height: ceil(size.height))
        self.baseline = ceil(MathRenderer.errorFont.ascender)
    }

    var ascent: CGFloat { baseline }
    var descent: CGFloat { size.height - baseline }

    /// Draws in a flipped view, scaled down if `rect` is smaller than `size`.
    func draw(in rect: NSRect) {
        if let image {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if let error {
            (error as NSString).draw(at: rect.origin, withAttributes: MathRenderer.errorAttributes)
        }
    }
}

/// Typesets LaTeX with SwiftMath, caching by source so restyling on every
/// keystroke only pays for formulas that changed.
enum MathRenderer {
    static let displaySize: CGFloat = 18
    static let inlineSize: CGFloat = 16.5

    static let errorFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let errorAttributes: [NSAttributedString.Key: Any] = [
        .font: errorFont,
        .foregroundColor: NSColor.systemRed.withAlphaComponent(0.85)
    ]

    private static let cache: NSCache<NSString, MathBox> = {
        let cache = NSCache<NSString, MathBox>()
        cache.countLimit = 500
        return cache
    }()

    static func render(_ latex: String, display: Bool) -> MathBox {
        let key = "\(display ? "D" : "T")\u{0}\(latex)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let box = typeset(latex, display: display)
        cache.setObject(box, forKey: key)
        return box
    }

    private static func typeset(_ latex: String, display: Bool) -> MathBox {
        let fontSize = display ? displaySize : inlineSize
        var math = MathImage(
            latex: latex,
            fontSize: fontSize,
            textColor: MarkdownStyler.Palette.text,
            labelMode: display ? .display : .text,
            textAlignment: .left
        )
        let (error, image, layout) = math.asImage()
        if let error {
            return MathBox(error: "⚠︎ " + error.localizedDescription)
        }
        guard let image, let layout, image.size.width > 0 else {
            return MathBox(error: "⚠︎ Couldn't render this formula")
        }
        // SwiftMath centres short formulas vertically in at least half the
        // font size; work out where that puts the baseline.
        let height = image.size.height
        let content = max(layout.ascent + layout.descent, fontSize / 2)
        let fromBottom = (height - content) / 2 + layout.descent
        return MathBox(image: image, size: image.size, baseline: height - fromBottom)
    }
}
