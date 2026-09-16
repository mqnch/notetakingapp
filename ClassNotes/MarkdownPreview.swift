import SwiftUI
import AppKit
import MarkdownUI

struct PreviewScrollFollow: Equatable {
    var progress: CGFloat = 0
    var pinToBottom = false
}

struct MarkdownPreview: View {
    let markdown: String
    var noteURL: URL?
    var scrollFollow: PreviewScrollFollow = PreviewScrollFollow()
    var onDropImages: ([NSItemProvider]) -> Bool = { _ in false }

    private let bottomID = "preview-bottom"

    private var imageBaseURL: URL? {
        guard let noteURL else { return nil }
        return URL(fileURLWithPath: noteURL.deletingLastPathComponent().path, isDirectory: true)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Markdown(
                    markdown.isEmpty ? "*Empty note*" : markdown,
                    imageBaseURL: imageBaseURL
                )
                .markdownTheme(.notes)
                .markdownImageProvider(NoteImageProvider())
                .markdownInlineImageProvider(NoteInlineImageProvider())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .background {
                    GeometryReader { geo in
                        PreviewScrollApplier(
                            follow: scrollFollow,
                            contentHeight: geo.size.height
                        )
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                    }
                }

                Color.clear
                    .frame(height: 1)
                    .id(bottomID)
            }
            .onChange(of: markdown) { _, _ in
                scrollPreview(using: proxy)
            }
            .onChange(of: scrollFollow) { _, _ in
                scrollPreview(using: proxy)
            }
        }
        .background(Color.clear)
        .onDrop(of: [.image, .fileURL], isTargeted: nil, perform: onDropImages)
        .accessibilityLabel("Markdown preview")
    }

    private func scrollPreview(using proxy: ScrollViewProxy) {
        guard scrollFollow.pinToBottom else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(bottomID, anchor: .bottom)
        }
    }
}

private struct PreviewScrollApplier: NSViewRepresentable {
    var follow: PreviewScrollFollow
    var contentHeight: CGFloat

    func makeNSView(context: Context) -> PreviewScrollTarget {
        PreviewScrollTarget()
    }

    func updateNSView(_ view: PreviewScrollTarget, context: Context) {
        let progressChanged = abs(view.follow.progress - follow.progress) > 0.001
        let pinChanged = view.follow.pinToBottom != follow.pinToBottom
        view.follow = follow
        view.contentHeight = contentHeight

        if follow.pinToBottom || progressChanged || pinChanged {
            view.syncSoon()
        }
    }
}

private final class PreviewScrollTarget: NSView {
    var follow = PreviewScrollFollow()
    var contentHeight: CGFloat = 0
    private var isSyncing = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            syncSoon()
        }
    }

    override func layout() {
        super.layout()
        if follow.pinToBottom {
            sync()
        }
    }

    func syncSoon() {
        sync()
        DispatchQueue.main.async { [weak self] in
            self?.sync()
        }
    }

    private func sync() {
        guard !isSyncing else { return }
        guard let scrollView = enclosingScrollView, let document = scrollView.documentView else { return }
        isSyncing = true
        defer { isSyncing = false }
        if follow.pinToBottom {
            scrollToBottom(document)
            return
        }
        scrollToProgress(follow.progress, document: document, scrollView: scrollView)
    }

    private func scrollToBottom(_ document: NSView) {
        let bounds = document.bounds
        let slice: NSRect
        if document.isFlipped {
            slice = NSRect(
                x: bounds.minX,
                y: max(bounds.maxY - 1, bounds.minY),
                width: max(bounds.width, 1),
                height: 1
            )
        } else {
            slice = NSRect(x: bounds.minX, y: bounds.minY, width: max(bounds.width, 1), height: 1)
        }
        document.scrollToVisible(slice)
    }

    private func scrollToProgress(_ progress: CGFloat, document: NSView, scrollView: NSScrollView) {
        let clip = scrollView.contentView
        let maxOffset = max(document.frame.height - clip.bounds.height, 0)
        guard maxOffset > 0 else { return }
        let clamped = min(max(progress, 0), 1)
        let y = clip.isFlipped ? clamped * maxOffset : (1 - clamped) * maxOffset
        guard abs(clip.bounds.origin.y - y) > 0.5 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }
}

private struct NoteImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View {
        if let url, url.absoluteURL.isFileURL {
            LocalNoteImage(url: url.absoluteURL)
        } else {
            DefaultImageProvider.default.makeImage(url: url)
        }
    }
}

private struct NoteInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image {
        let resolved = url.absoluteURL
        if resolved.isFileURL {
            guard let nsImage = NSImage(contentsOf: resolved) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return Image(nsImage: nsImage)
        }
        return try await DefaultInlineImageProvider.default.image(with: url, label: label)
    }
}

private struct LocalNoteImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.codeBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .task(id: url.path) {
            image = NSImage(contentsOf: url)
        }
    }
}

extension Theme {
    static let notes = Theme()
        .text {
            ForegroundColor(AppTheme.text)
            FontSize(15)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            ForegroundColor(AppTheme.code)
            BackgroundColor(AppTheme.codeBackground)
        }
        .strong {
            FontWeight(.semibold)
            ForegroundColor(AppTheme.strong)
        }
        .emphasis {
            FontStyle(.italic)
        }
        .strikethrough {
            StrikethroughStyle(.single)
            ForegroundColor(AppTheme.strike)
        }
        .link {
            ForegroundColor(AppTheme.link)
        }
        .heading1 { configuration in
            NotesHeading(configuration: configuration, size: 28, weight: .bold, top: 8, bottom: 16, underline: true)
        }
        .heading2 { configuration in
            NotesHeading(configuration: configuration, size: 22, weight: .semibold, top: 22, bottom: 10, underline: true)
        }
        .heading3 { configuration in
            NotesHeading(configuration: configuration, size: 17, weight: .semibold, top: 18, bottom: 8)
        }
        .heading4 { configuration in
            NotesHeading(configuration: configuration, size: 15, weight: .semibold, top: 14, bottom: 8)
        }
        .heading5 { configuration in
            NotesHeading(configuration: configuration, size: 14, weight: .semibold, top: 12, bottom: 6)
        }
        .heading6 { configuration in
            NotesHeading(configuration: configuration, size: 13, weight: .semibold, color: AppTheme.muted, top: 12, bottom: 6)
        }
        .paragraph { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: 0, bottom: 12)
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: .em(0.15))
        }
        .bulletedListMarker { _ in
            Text("•")
                .foregroundStyle(AppTheme.listMarker)
                .relativeFrame(minWidth: .em(1.5), alignment: .trailing)
        }
        .numberedListMarker { configuration in
            Text("\(configuration.itemNumber).")
                .monospacedDigit()
                .foregroundStyle(AppTheme.listMarker)
                .relativeFrame(minWidth: .em(1.5), alignment: .trailing)
        }
        .blockquote { configuration in
            HStack(alignment: .top, spacing: 0) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(AppTheme.divider)
                    .frame(width: 3)
                configuration.label
                    .padding(.leading, 12)
                    .markdownTextStyle {
                        FontStyle(.italic)
                        ForegroundColor(AppTheme.muted)
                    }
            }
            .markdownMargin(top: 0, bottom: 12)
        }
        .codeBlock { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.2))
                .markdownTextStyle {
                    FontFamilyVariant(.monospaced)
                    FontSize(.em(0.85))
                    ForegroundColor(AppTheme.code)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.codeBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .markdownMargin(top: 0, bottom: 14)
        }
        .table { configuration in
            configuration.label
                .markdownTableBorderStyle(.init(color: AppTheme.divider))
                .markdownTableBackgroundStyle(
                    .alternatingRows(Color.clear, Color.white.opacity(0.04))
                )
                .markdownMargin(top: 0, bottom: 14)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 {
                        FontWeight(.semibold)
                        ForegroundColor(AppTheme.strong)
                    }
                    BackgroundColor(nil)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
        }
        .image { configuration in
            configuration.label
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .markdownMargin(top: 8, bottom: 16)
        }
        .thematicBreak {
            Divider()
                .overlay(AppTheme.divider)
                .markdownMargin(top: 12, bottom: 12)
        }
}

private struct NotesHeading: View {
    let configuration: BlockConfiguration
    let size: CGFloat
    var weight: Font.Weight = .semibold
    var color: Color = AppTheme.heading
    var top: CGFloat = 16
    var bottom: CGFloat = 8
    var underline: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            configuration.label
                .relativeLineSpacing(.em(0.1))
                .markdownMargin(top: top, bottom: underline ? 6 : bottom)
                .markdownTextStyle {
                    FontWeight(weight)
                    FontSize(size)
                    ForegroundColor(color)
                }
            if underline {
                Divider()
                    .overlay(AppTheme.divider)
                    .markdownMargin(top: 0, bottom: bottom)
            }
        }
    }
}
