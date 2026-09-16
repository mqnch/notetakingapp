import SwiftUI
import AppKit

enum ShellBar {
    static let collapsedHeight: CGFloat = 36
    static let animation = Animation.spring(response: 0.28, dampingFraction: 0.92)
}

struct NotesShellView: View {
    @ObservedObject var store: FileStore
    @ObservedObject var shell: NotesShell
    var cwd: String
    var focusTick: Int
    @Binding var isExpanded: Bool
    @Binding var expandedHeight: Double
    var onResizeEnded: (Double) -> Void
    var onChangeDirectory: (String) -> Void

    @State private var hitAnchor = ShellHitAnchor()

    var body: some View {
        VStack(spacing: 0) {
            outputPane
            promptRow
                .frame(height: ShellBar.collapsedHeight)
        }
        .background(AppTheme.sidebar)
        .background(ShellHitProbe(anchor: hitAnchor))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(AppTheme.divider)
                .frame(height: 1)
        }
    }

    private var outputHeight: CGFloat {
        max(0, CGFloat(expandedHeight) - ShellBar.collapsedHeight)
    }

    private var outputPane: some View {
        VStack(spacing: 0) {
            ShellResizeHandle(height: $expandedHeight, onResizeEnded: onResizeEnded)
                .allowsHitTesting(isExpanded)
            scrollback
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(isExpanded)
        }
        .frame(height: outputHeight, alignment: .bottom)
        .frame(height: isExpanded ? outputHeight : 0, alignment: .bottom)
        .clipped()
    }

    private var scrollback: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(shell.lines) { line in
                        Text(line.text)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(color(for: line.kind))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
            }
            .onChange(of: shell.lines.count) { _, _ in
                guard let last = shell.lines.last else { return }
                proxy.scrollTo(last.id, anchor: .bottom)
            }
            .onChange(of: shell.lines.last?.id) { _, id in
                guard let id else { return }
                proxy.scrollTo(id, anchor: .bottom)
            }
        }
    }

    private var promptRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(NotesShell.prompt(cwd: cwd, store: store))
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(AppTheme.quote)
                .fixedSize()
            ShellPromptField(
                text: $shell.input,
                focusTick: focusTick,
                hitAnchor: hitAnchor,
                onSubmit: submit,
                onTab: tabComplete,
                onHistory: recall,
                onEscape: dismiss,
                onFocusLeft: collapseIfFocusLeftConsole
            )
            .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)

            Button {
                withAnimation(ShellBar.animation) {
                    isExpanded.toggle()
                }
            } label: {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Collapse to prompt" : "Show output")
        }
        .padding(.horizontal, 12)
    }

    private func color(for kind: NotesShellLine.Kind) -> Color {
        switch kind {
        case .input:
            return AppTheme.punctuation
        case .output:
            return AppTheme.text
        case .error:
            return Color(red: 255 / 255, green: 123 / 255, blue: 114 / 255)
        }
    }

    private func submit() {
        let trimmed = shell.input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            withAnimation(ShellBar.animation) {
                isExpanded = false
            }
            return
        }

        let command = NotesPath.tokenize(trimmed).first?.lowercased()
        shell.submit(store: store, cwd: cwd, setCwd: onChangeDirectory)

        withAnimation(ShellBar.animation) {
            isExpanded = command != "clear"
        }
    }

    private func tabComplete() {
        let completion = shell.complete(store: store, cwd: cwd)
        if case .list = completion {
            withAnimation(ShellBar.animation) {
                isExpanded = true
            }
        }
        shell.applyCompletion(completion)
    }

    private func recall(_ delta: Int) {
        if let recalled = shell.recallHistory(delta) {
            shell.input = recalled
        }
    }

    private func dismiss() {
        withAnimation(ShellBar.animation) {
            isExpanded = false
        }
    }

    private func collapseIfFocusLeftConsole() {
        guard isExpanded else { return }
        withAnimation(ShellBar.animation) {
            isExpanded = false
        }
    }
}

private final class ShellHitAnchor {
    weak var view: NSView?
}

private struct ShellHitProbe: NSViewRepresentable {
    var anchor: ShellHitAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier("classnotes.shell.hit")
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

private struct ShellPromptField: NSViewRepresentable {
    @Binding var text: String
    var focusTick: Int
    var hitAnchor: ShellHitAnchor
    var onSubmit: () -> Void
    var onTab: () -> Void
    var onHistory: (Int) -> Void
    var onEscape: () -> Void
    var onFocusLeft: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        field.textColor = NSColor(AppTheme.text)
        field.placeholderString = nil
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.usesSingleLineMode = true
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
            field.currentEditor()?.selectedRange = NSRange(location: text.utf16.count, length: 0)
        }
        if focusTick > 0, context.coordinator.lastFocusTick != focusTick {
            context.coordinator.lastFocusTick = focusTick
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ShellPromptField
        var lastFocusTick = 0

        init(_ parent: ShellPromptField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            parent.text = (obj.object as? NSTextField)?.stringValue ?? ""
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            DispatchQueue.main.async { [parent] in
                if Self.shouldKeepConsole(field: field, hit: parent.hitAnchor.view) {
                    return
                }
                parent.onFocusLeft()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                parent.onTab()
                return true
            }
            if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                parent.onHistory(-1)
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                parent.onHistory(1)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }

        private static func shouldKeepConsole(field: NSTextField, hit: NSView?) -> Bool {
            guard let window = field.window else { return false }
            let responder = window.firstResponder
            if responder === field { return true }
            if let editor = field.currentEditor(), responder === editor { return true }

            guard let hit else { return false }
            let location = window.mouseLocationOutsideOfEventStream
            let local = hit.convert(location, from: nil)
            return hit.bounds.contains(local)
        }
    }
}

struct ShellResizeHandle: View {
    @Binding var height: Double
    var onResizeEnded: (Double) -> Void

    @State private var isHovered = false
    @State private var isDragging = false
    @State private var dragOrigin: Double?

    var body: some View {
        Rectangle()
            .fill((isHovered || isDragging) ? Color.white.opacity(0.2) : Color.clear)
            .frame(height: 3)
            .frame(height: 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
            isHovered = hovering
            if hovering {
                NSCursor.resizeUpDown.set()
            } else if !isDragging {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if dragOrigin == nil {
                        dragOrigin = height
                        isDragging = true
                    }
                    let next = (dragOrigin ?? height) - value.translation.height
                    height = min(420, max(140, next))
                }
                .onEnded { _ in
                    dragOrigin = nil
                    isDragging = false
                    onResizeEnded(height)
                    if !isHovered {
                        NSCursor.arrow.set()
                    }
                }
        )
    }
}
