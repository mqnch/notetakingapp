import AppKit
import SwiftUI

/// Keeps the Markdown editor and the preview parked at the same relative
/// position in the document.
///
/// Both panes hand their `NSScrollView` over here. Whichever pane the user last
/// moved becomes the driver and the other one follows; the bounds change the
/// follower posts back is recognised as our own and dropped, so the two can
/// never chase each other. Nothing is `@Published` on purpose — scrolling must
/// not invalidate the SwiftUI body, or every wheel tick would re-render the
/// whole preview.
final class ScrollSyncController: ObservableObject {
    enum Side {
        case editor
        case preview

        var other: Side { self == .editor ? .preview : .editor }
    }

    private let editorPane = Pane()
    private let previewPane = Pane()
    private var isApplying = false
    private var driver: Side = .editor

    deinit {
        editorPane.stopObserving()
        previewPane.stopObserving()
    }

    // MARK: - Registration

    /// Idempotent: safe to call from every `updateNSView`.
    func attach(_ scrollView: NSScrollView, as side: Side) {
        let pane = self.pane(side)
        guard pane.scrollView !== scrollView || pane.document !== scrollView.documentView else { return }
        pane.stopObserving()
        pane.scrollView = scrollView
        pane.document = scrollView.documentView

        scrollView.contentView.postsBoundsChangedNotifications = true
        pane.boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: nil
        ) { [weak self] _ in
            self?.paneDidScroll(side)
        }

        if let document = scrollView.documentView {
            document.postsFrameChangedNotifications = true
            pane.frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: document,
                queue: nil
            ) { [weak self] _ in
                self?.paneDidResize()
            }
        }
    }

    func detach(_ side: Side, ifAttachedTo scrollView: NSScrollView? = nil) {
        let pane = self.pane(side)
        if let scrollView, pane.scrollView !== scrollView { return }
        pane.stopObserving()
        pane.scrollView = nil
        pane.document = nil
    }

    // MARK: - Events

    /// The user typed. Editing always wins over whatever the preview was doing.
    func editorDidEdit() {
        driver = .editor
        apply(from: .editor)
    }

    /// A different note was loaded: send both panes back to the top.
    func reset() {
        driver = .editor
        isApplying = true
        for pane in [editorPane, previewPane] {
            guard let scrollView = pane.scrollView else { continue }
            Self.setProgress(0, on: scrollView)
            pane.rememberOffset(of: scrollView)
        }
        isApplying = false
    }

    // MARK: - Plumbing

    private func pane(_ side: Side) -> Pane {
        side == .editor ? editorPane : previewPane
    }

    private func paneDidScroll(_ side: Side) {
        guard !isApplying else { return }
        let pane = self.pane(side)
        // A bounds change that leaves the pane exactly where we last put it is
        // our own echo coming back, not a gesture. Matching on the offset
        // rather than on a time window means a flick in one pane immediately
        // after the other still counts as user input.
        let isEcho = pane.isAtRememberedOffset
        pane.forgetOffset()
        guard !isEcho else { return }
        driver = side
        apply(from: side)
    }

    /// Either document grew or shrank — the preview reflowing as you type, an
    /// image finishing its load, the window resizing. Re-pin the follower.
    private func paneDidResize() {
        guard !isApplying else { return }
        apply(from: driver)
    }

    private func apply(from side: Side) {
        guard let source = pane(side).scrollView,
              let target = pane(side.other).scrollView,
              let progress = Self.progress(of: source) else { return }

        isApplying = true
        if Self.setProgress(progress, on: target) {
            pane(side.other).rememberOffset(of: target)
        }
        isApplying = false
    }

    /// How far down its scrollable range a pane sits, 0...1. `nil` when the
    /// content fits and there is nothing to mirror.
    private static func progress(of scrollView: NSScrollView) -> CGFloat? {
        guard let document = scrollView.documentView else { return nil }
        let clip = scrollView.contentView
        let range = document.frame.height - clip.bounds.height
        guard range > 0.5 else { return nil }
        let offset = clip.bounds.origin.y - document.frame.minY
        let raw = clip.isFlipped ? offset / range : 1 - offset / range
        return min(max(raw, 0), 1)
    }

    @discardableResult
    private static func setProgress(_ progress: CGFloat, on scrollView: NSScrollView) -> Bool {
        guard let document = scrollView.documentView else { return false }
        let clip = scrollView.contentView
        let range = document.frame.height - clip.bounds.height
        guard range > 0.5 else { return false }
        let clamped = min(max(progress, 0), 1)
        let travel = clip.isFlipped ? clamped * range : (1 - clamped) * range
        let y = document.frame.minY + travel
        guard abs(clip.bounds.origin.y - y) > 0.5 else { return false }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    private final class Pane {
        weak var scrollView: NSScrollView?
        weak var document: NSView?
        var boundsObserver: NSObjectProtocol?
        var frameObserver: NSObjectProtocol?
        private var rememberedOffset: CGFloat?

        /// Where we last parked this pane, so its own bounds notification can
        /// be told apart from a gesture.
        func rememberOffset(of scrollView: NSScrollView) {
            rememberedOffset = scrollView.contentView.bounds.origin.y
        }

        func forgetOffset() {
            rememberedOffset = nil
        }

        var isAtRememberedOffset: Bool {
            guard let rememberedOffset, let scrollView else { return false }
            return abs(scrollView.contentView.bounds.origin.y - rememberedOffset) < 0.5
        }

        func stopObserving() {
            for observer in [boundsObserver, frameObserver].compactMap({ $0 }) {
                NotificationCenter.default.removeObserver(observer)
            }
            boundsObserver = nil
            frameObserver = nil
        }
    }
}

/// A zero-footprint view that hands its enclosing `NSScrollView` to the
/// controller. Lets a SwiftUI `ScrollView` take part in the sync.
struct ScrollSyncAnchor: NSViewRepresentable {
    let controller: ScrollSyncController
    let side: ScrollSyncController.Side

    func makeNSView(context: Context) -> ScrollSyncAnchorView {
        let view = ScrollSyncAnchorView()
        view.controller = controller
        view.side = side
        return view
    }

    func updateNSView(_ nsView: ScrollSyncAnchorView, context: Context) {
        nsView.controller = controller
        nsView.side = side
        nsView.attachIfPossible()
    }

    static func dismantleNSView(_ nsView: ScrollSyncAnchorView, coordinator: ()) {
        nsView.detachIfAttached()
    }
}

final class ScrollSyncAnchorView: NSView {
    var controller: ScrollSyncController?
    var side: ScrollSyncController.Side = .preview
    private weak var attached: NSScrollView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            detachIfAttached()
        } else {
            attachIfPossible()
            // The scroll view is not always an ancestor yet on the first pass.
            DispatchQueue.main.async { [weak self] in
                self?.attachIfPossible()
            }
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        attachIfPossible()
    }

    func attachIfPossible() {
        guard window != nil, let controller, let scrollView = enclosingScrollView else { return }
        controller.attach(scrollView, as: side)
        attached = scrollView
    }

    func detachIfAttached() {
        guard let attached else { return }
        controller?.detach(side, ifAttachedTo: attached)
        self.attached = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
