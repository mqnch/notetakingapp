import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject private var store: FileStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedItem: SidebarItem? = .root
    @State private var showSearch = false
    @State private var renameTarget: RenameTarget?
    @State private var newName = ""
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var deleteConfirmation: DeleteTarget?
    @AppStorage("sidebarCollapsed") private var sidebarCollapsed = false
    @AppStorage("sidebarWidth") private var sidebarWidth = 240.0
    @State private var liveSidebarWidth: Double

    init() {
        let defaults = UserDefaults.standard
        let savedWidth = defaults.object(forKey: "sidebarWidth") == nil
            ? 240
            : defaults.double(forKey: "sidebarWidth")
        _liveSidebarWidth = State(initialValue: min(360, max(180, savedWidth)))
    }

    /// Folder path where new notes/folders are created, based on sidebar selection.
    private var creationFolderPath: String {
        (selectedItem ?? .root).creationFolderPath(rootURL: store.rootURL)
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                headerBackground
                    .frame(height: proxy.safeAreaInsets.top)

                HStack(spacing: 0) {
                    SidebarView(
                    store: store,
                    selectedItem: $selectedItem,
                    isCollapsed: $sidebarCollapsed,
                    onNewNote: { store.createNote(inFolder: creationFolderPath) },
                    onNewFolder: {
                        newFolderName = ""
                        showNewFolderAlert = true
                    },
                    onRequestRenameNote: { note in
                        renameTarget = .note(note)
                        newName = note.title
                    },
                    onRequestRenameFolder: { path in
                        renameTarget = .folder(path)
                        newName = (path as NSString).lastPathComponent
                    },
                    onRequestDeleteNote: { note in
                        deleteConfirmation = .note(note)
                    },
                    onRequestDeleteFolder: { path in
                        deleteConfirmation = .folder(path)
                    }
                )
                .frame(
                    width: sidebarCollapsed ? SidebarCollapse.width : CGFloat(liveSidebarWidth),
                    alignment: .top
                )
                .clipped()

                SidebarResizeHandle(
                    width: $liveSidebarWidth,
                    enabled: !sidebarCollapsed,
                    onResizeEnded: { sidebarWidth = $0 }
                )

                detailPane
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.content)
                }

            }
            .overlay(alignment: .top) {
                if showSearch {
                    SearchPanel(store: store, isPresented: $showSearch)
                        .padding(.top, proxy.safeAreaInsets.top + 6)
                }
            }
            // The header band sits under the toolbar, behind the traffic lights.
            .ignoresSafeArea(.container, edges: .top)
        }
        .animation(SidebarCollapse.animation, value: sidebarCollapsed)
        .frame(minWidth: 900, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .background(WindowChrome(
            title: windowTitle,
            sidebarExclusionWidth: (sidebarCollapsed ? SidebarCollapse.width : CGFloat(liveSidebarWidth)) + 8
        ))
        .preferredColorScheme(.dark)
        .background(HeaderToolbarInstaller(store: store))
        .alert("Rename", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renameTarget = nil }
            Button("Rename") { applyRename() }
        } message: {
            Text("Enter a new name.")
        }
        .alert("New Folder", isPresented: $showNewFolderAlert) {
            TextField("Folder name", text: $newFolderName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                store.createFolder(named: name, parentRelative: creationFolderPath)
            }
        } message: {
            Text(creationFolderHint)
        }
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: Binding(
                get: { deleteConfirmation != nil },
                set: { if !$0 { deleteConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) { applyDelete() }
            Button("Cancel", role: .cancel) { deleteConfirmation = nil }
        }
        .alert("Error", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .classNotesSearch)) { _ in
            showSearch = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .classNotesQuickOpen)) { _ in
            showSearch = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .classNotesNewFolder)) { _ in
            newFolderName = ""
            showNewFolderAlert = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .classNotesNewNote)) { _ in
            store.createNote(inFolder: creationFolderPath)
        }
        .background(KeyboardCommands(
            onNewNote: { store.createNote(inFolder: creationFolderPath) },
            onNewFolder: {
                newFolderName = ""
                showNewFolderAlert = true
            },
            onSearch: { showSearch = true },
            onQuickOpen: { showSearch = true },
            onToggleSyntax: { store.showSyntax.toggle() },
            onToggleSidebar: {
                withAnimation(SidebarCollapse.animation) {
                    sidebarCollapsed.toggle()
                }
            },
            onSave: { store.saveIfNeededImmediately() },
            canEdit: store.rootURL != nil
        ))
        .onAppear {
            if let url = store.selectedNoteURL {
                selectedItem = .note(url)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                store.saveIfNeededImmediately()
            }
        }
    }

    private var creationFolderHint: String {
        if creationFolderPath.isEmpty {
            return "Creates in the notes root."
        }
        return "Creates in \(creationFolderPath)."
    }

    private var windowTitle: String {
        if let url = store.selectedNoteURL {
            let name = url.deletingPathExtension().lastPathComponent
            return store.hasUnsavedChanges ? "• \(name)" : name
        }
        return AppName.display
    }

    /// Full-width band behind the toolbar, so the header reads as one bar
    /// across the whole window. The toolbar on top of it does the clicking:
    /// SwiftUI content in the title bar strip doesn't reliably get clicks.
    private var headerBackground: some View {
        AppTheme.sidebar
            .overlay(alignment: .bottom) {
                Rectangle().fill(AppTheme.divider).frame(height: 1)
            }
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var detailPane: some View {
        if store.rootURL == nil {
            emptyDetailPane(
                title: "Choose a notes folder",
                subtitle: "Open a folder of Markdown notes to get started."
            ) {
                Button("Choose Folder") {
                    store.pickNotesFolder()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        } else if store.selectedNoteURL == nil {
            emptyDetailPane(title: "No note selected", subtitle: "⌘N for a new note.")
        } else {
            MarkdownEditor(
                text: store.editorText,
                noteURL: store.selectedNoteURL,
                showSyntax: $store.showSyntax,
                importImages: { store.importImages($0) }
            ) { text in
                store.updateEditorText(text)
            }
        }
    }

    private func emptyDetailPane(title: String, subtitle: String) -> some View {
        emptyDetailPane(title: title, subtitle: subtitle) { EmptyView() }
    }

    private func emptyDetailPane<Actions: View>(
        title: String,
        subtitle: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            actions()
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.content)
    }

    private var deleteDialogTitle: String {
        switch deleteConfirmation {
        case .note(let note): return "Delete “\(note.title)”?"
        case .folder(let path): return "Delete folder “\((path as NSString).lastPathComponent)”?"
        case .none: return "Delete?"
        }
    }

    private func applyRename() {
        defer { renameTarget = nil }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let target = renameTarget else { return }
        switch target {
        case .note(let note):
            store.renameNote(note, to: name)
        case .folder(let path):
            store.renameFolder(path: path, to: name)
        }
    }

    private func applyDelete() {
        defer { deleteConfirmation = nil }
        switch deleteConfirmation {
        case .note(let note):
            store.deleteNote(note)
        case .folder(let path):
            store.deleteFolder(path: path)
        case .none:
            break
        }
    }
}

private enum RenameTarget {
    case note(Note)
    case folder(String)
}

private enum DeleteTarget {
    case note(Note)
    case folder(String)
}

/// Invisible view that installs local key monitors for app-specific shortcuts
/// when the window is key. Menu commands in ClassNotesApp also cover these.
private struct KeyboardCommands: NSViewRepresentable {
    var onNewNote: () -> Void
    var onNewFolder: () -> Void
    var onSearch: () -> Void
    var onQuickOpen: () -> Void
    var onToggleSyntax: () -> Void
    var onToggleSidebar: () -> Void
    var onSave: () -> Void
    var canEdit: Bool

    func makeNSView(context: Context) -> NSView {
        let view = KeyView()
        view.onNewNote = onNewNote
        view.onNewFolder = onNewFolder
        view.onSearch = onSearch
        view.onQuickOpen = onQuickOpen
        view.onToggleSyntax = onToggleSyntax
        view.onToggleSidebar = onToggleSidebar
        view.onSave = onSave
        view.canEdit = canEdit
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? KeyView else { return }
        view.onNewNote = onNewNote
        view.onNewFolder = onNewFolder
        view.onSearch = onSearch
        view.onQuickOpen = onQuickOpen
        view.onToggleSyntax = onToggleSyntax
        view.onToggleSidebar = onToggleSidebar
        view.onSave = onSave
        view.canEdit = canEdit
    }

    final class KeyView: NSView {
        var onNewNote: () -> Void = {}
        var onNewFolder: () -> Void = {}
        var onSearch: () -> Void = {}
        var onQuickOpen: () -> Void = {}
        var onToggleSyntax: () -> Void = {}
        var onToggleSidebar: () -> Void = {}
        var onSave: () -> Void = {}
        var canEdit = false
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                install()
            } else {
                remove()
            }
        }

        private func install() {
            remove()
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

                if mods == [.command], chars == "n", self.canEdit {
                    self.onNewNote()
                    return nil
                }
                if mods == [.command, .shift], chars == "n", self.canEdit {
                    self.onNewFolder()
                    return nil
                }
                // ⌃F is search; ⇧⌘F still works for muscle memory.
                if chars == "f", mods == [.control] || mods == [.command, .shift] {
                    self.onSearch()
                    return nil
                }
                if mods == [.command], chars == "p" {
                    self.onQuickOpen()
                    return nil
                }
                if mods == [.command, .shift], chars == "p" {
                    self.onToggleSyntax()
                    return nil
                }
                if mods == [.command], chars == "\\" {
                    self.onToggleSidebar()
                    return nil
                }
                if mods == [.command], chars == "s" {
                    self.onSave()
                    return nil
                }
                return event
            }
        }

        private func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit { remove() }
    }
}

// MARK: - Window chrome

private struct WindowChrome: NSViewRepresentable {
    var title: String
    var sidebarExclusionWidth: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = SplitStyler()
        view.sidebarExclusionWidth = sidebarExclusionWidth
        DispatchQueue.main.async { configure(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? SplitStyler)?.sidebarExclusionWidth = sidebarExclusionWidth
        DispatchQueue.main.async { configure(nsView) }
    }

    private func configure(_ view: NSView) {
        (view as? SplitStyler)?.restoreLayout()
        guard let window = view.window else { return }
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.toolbarStyle = .unifiedCompact
        window.hasShadow = true
        // Sidebar item drags temporarily lock this so they are not stolen as window moves.
        window.isMovableByWindowBackground = window.classNotes_backgroundMoveLockCount == 0
        if let contentView = window.contentView {
            contentView.wantsLayer = true
            contentView.layer?.backgroundColor = NSColor.clear.cgColor
            contentView.layer?.isOpaque = false
            makeViewsTransparent(contentView)
        }
        window.invalidateShadow()
        removeCoveringGlass(from: window)
    }

    /// An earlier pass inserted a full-size effect view into the content view,
    /// which painted over the SwiftUI UI. Strip it if it's still around.
    private func removeCoveringGlass(from window: NSWindow) {
        guard let contentView = window.contentView else { return }
        let id = NSUserInterfaceItemIdentifier("classnotes.window.glass")
        contentView.subviews
            .filter { $0.identifier == id }
            .forEach { $0.removeFromSuperview() }
    }

    private func makeViewsTransparent(_ view: NSView) {
        if view is NSVisualEffectView {
            for subview in view.subviews { makeViewsTransparent(subview) }
            return
        }

        let className = NSStringFromClass(type(of: view))
        if className.contains("NSHostingView") {
            view.setValue(NSColor.clear, forKey: "backgroundColor")
            view.wantsLayer = true
            view.layer?.isOpaque = false
            view.layer?.backgroundColor = NSColor.clear.cgColor
        }

        if let textView = view as? NSTextView {
            textView.drawsBackground = false
            textView.backgroundColor = .clear
        }
        if let scroll = view as? NSScrollView {
            scroll.drawsBackground = false
            scroll.backgroundColor = .clear
        }
        if let clip = view as? NSClipView {
            clip.drawsBackground = false
            clip.backgroundColor = .clear
        }

        for subview in view.subviews {
            makeViewsTransparent(subview)
        }
    }
}

/// Desktop-behind blur. Used as the window container background so it cannot cover the UI.
struct WindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .underWindowBackground
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

/// Walks up to any enclosing NSSplitView and makes the divider a 1pt hairline.
/// Also locks `isMovableByWindowBackground` while the mouse is down in the sidebar
/// so SwiftUI `.onDrag` on notes/folders is not stolen as a window move.
private final class SplitStyler: NSView {
    var sidebarExclusionWidth: CGFloat = 248
    private var monitor: Any?
    private var isLocking = false
    private var didRestoreWindowFrame = false
    private var didScheduleDelayedWindowRestore = false
    private var lastSavedWindowFrame = NSRect.zero

    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        restoreLayout()
        if window != nil {
            installMonitor()
        } else {
            releaseLock()
            removeMonitor()
        }
    }

    override func layout() {
        super.layout()
        styleSplits()
        persistWindowFrameIfNeeded()
    }

    func restoreLayout() {
        restoreWindowFrameIfNeeded()
        styleSplits()
    }

    private func restoreWindowFrameIfNeeded() {
        guard let window else { return }
        window.setFrameAutosaveName(LayoutPersistence.windowAutosaveName)
        guard !didRestoreWindowFrame else {
            persistWindowFrameIfNeeded()
            return
        }
        applySavedWindowFrame(window)
        didRestoreWindowFrame = true
        if !didScheduleDelayedWindowRestore {
            didScheduleDelayedWindowRestore = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.applySavedWindowFrame(window)
            }
        }
    }

    private func applySavedWindowFrame(_ window: NSWindow) {
        if window.setFrameUsingName(LayoutPersistence.windowAutosaveName, force: true) {
            lastSavedWindowFrame = window.frame
            LayoutPersistence.windowFrame = window.frame
            return
        }
        if let saved = LayoutPersistence.windowFrame {
            let screen = window.screen ?? NSScreen.main
            let constrained = window.constrainFrameRect(saved, to: screen)
            if constrained.width >= 900, constrained.height >= 560 {
                window.setFrame(constrained, display: true)
            }
        }
        lastSavedWindowFrame = window.frame
        window.saveFrame(usingName: LayoutPersistence.windowAutosaveName)
        LayoutPersistence.windowFrame = window.frame
    }

    private func persistWindowFrameIfNeeded() {
        guard didRestoreWindowFrame, let window else { return }
        let frame = window.frame
        guard frame != lastSavedWindowFrame else { return }
        lastSavedWindowFrame = frame
        window.saveFrame(usingName: LayoutPersistence.windowAutosaveName)
        LayoutPersistence.windowFrame = frame
    }

    func styleSplits() {
        if let root = window?.contentView {
            styleSplits(in: root)
            return
        }
        var current: NSView? = self
        while let view = current {
            styleSplits(in: view)
            current = view.superview
        }
    }

    private func styleSplits(in view: NSView) {
        if let split = view as? NSSplitView {
            split.dividerStyle = .thin
            let color = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12)
            split.setValue(color, forKey: "dividerColor")
        }
        for subview in view.subviews {
            styleSplits(in: subview)
        }
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func handle(_ event: NSEvent) {
        guard let window, event.window === window else { return }

        switch event.type {
        case .leftMouseDown:
            if shouldLockWindowMove(for: event, in: window) {
                acquireLock(on: window)
            } else {
                releaseLock()
            }
        case .leftMouseUp:
            releaseLock()
        default:
            break
        }
    }

    /// Sidebar item drags live below the traffic lights. Keep the titlebar band movable.
    private func shouldLockWindowMove(for event: NSEvent, in window: NSWindow) -> Bool {
        let point = event.locationInWindow
        guard point.x <= sidebarExclusionWidth else { return false }
        if let close = window.standardWindowButton(.closeButton) {
            let closeRect = close.convert(close.bounds, to: nil)
            if point.y >= closeRect.minY - 6 {
                return false
            }
        }
        return true
    }

    private func acquireLock(on window: NSWindow) {
        guard !isLocking else { return }
        isLocking = true
        window.classNotes_backgroundMoveLockCount += 1
        window.isMovableByWindowBackground = false
    }

    private func releaseLock() {
        guard isLocking else { return }
        isLocking = false
        guard let window else { return }
        window.classNotes_backgroundMoveLockCount = max(0, window.classNotes_backgroundMoveLockCount - 1)
        window.isMovableByWindowBackground = window.classNotes_backgroundMoveLockCount == 0
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

enum SidebarCollapse {
    static let width: CGFloat = 56
    static let animation = Animation.spring(response: 0.32, dampingFraction: 0.9)
}

private enum LayoutPersistence {
    static let windowAutosaveName = "ClassNotes.MainWindow"
    private static let windowFrameKey = "layout.windowFrame"

    static var windowFrame: NSRect? {
        get {
            guard let string = UserDefaults.standard.string(forKey: windowFrameKey) else { return nil }
            let rect = NSRectFromString(string)
            guard rect.width >= 900, rect.height >= 560 else { return nil }
            return rect
        }
        set {
            guard let newValue else { return }
            UserDefaults.standard.set(NSStringFromRect(newValue), forKey: windowFrameKey)
        }
    }
}

private struct SidebarResizeHandle: View {
    @Binding var width: Double
    var enabled: Bool
    var onResizeEnded: (Double) -> Void

    @State private var isHovered = false
    @State private var isDragging = false
    @State private var dragOrigin: Double?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(AppTheme.divider)
                .frame(width: 1)
            Rectangle()
                .fill((isHovered || isDragging) && enabled ? Color.white.opacity(0.2) : Color.clear)
                .frame(width: 3)
        }
        .frame(width: 8)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            guard enabled else {
                NSCursor.arrow.set()
                return
            }
            if hovering {
                NSCursor.resizeLeftRight.set()
            } else if !isDragging {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            // Use a fixed coordinate space: the handle moves as the sidebar
            // resizes, so local coordinates feed that movement back into the
            // gesture and make the divider lag or jump behind the pointer.
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    guard enabled else { return }
                    if dragOrigin == nil {
                        dragOrigin = width
                        isDragging = true
                    }
                    let next = (dragOrigin ?? width) + value.translation.width
                    width = min(360, max(180, next))
                }
                .onEnded { _ in
                    dragOrigin = nil
                    isDragging = false
                    onResizeEnded(width)
                    if !isHovered {
                        NSCursor.arrow.set()
                    }
                }
        )
        .allowsHitTesting(enabled)
    }
}

extension NSWindow {
    private static var backgroundMoveLockCountKey: UInt8 = 0

    /// Count of sidebar (or other) interactions that must not move the window.
    var classNotes_backgroundMoveLockCount: Int {
        get { objc_getAssociatedObject(self, &Self.backgroundMoveLockCountKey) as? Int ?? 0 }
        set {
            objc_setAssociatedObject(
                self,
                &Self.backgroundMoveLockCountKey,
                newValue,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }
}

/// Puts the header — note actions on the left, search in the middle, like
/// VS Code — inside the window's title bar. It has to live there: SwiftUI
/// content drawn under the title bar doesn't get clicks, SwiftUI's `.toolbar`
/// drops every entry after the first on macOS 26, and toolbar items get glass
/// capsules drawn around them. An empty compact toolbar sets the height.
private struct HeaderToolbarInstaller: NSViewRepresentable {
    let store: FileStore

    final class InstallerView: NSView {
        var store: FileStore?
        private let toolbar = NSToolbar(identifier: "classnotes.header")
        private var header: NSView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }

        func install() {
            guard let window, let store else { return }
            if window.toolbar !== toolbar {
                window.toolbar = toolbar
            }
            window.toolbarStyle = .unifiedCompact
            guard let titlebar = window.standardWindowButton(.closeButton)?.superview else { return }
            if header?.superview !== titlebar {
                header?.removeFromSuperview()
                let host = NSHostingView(rootView: HeaderBar(store: store))
                host.frame = titlebar.bounds
                host.autoresizingMask = [.width, .height]
                // Below the traffic lights, so they keep their clicks.
                titlebar.addSubview(host, positioned: .below, relativeTo: nil)
                header = host
            }
        }
    }

    func makeNSView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.store = store
        return view
    }

    func updateNSView(_ nsView: InstallerView, context: Context) {
        DispatchQueue.main.async { nsView.install() }
    }
}

private struct HeaderBar: View {
    @ObservedObject var store: FileStore

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                // Room for the traffic lights.
                Color.clear.frame(width: 76, height: 1)
                HeaderActions(store: store)
                Spacer(minLength: 0)
            }
            if store.rootURL != nil {
                SearchLauncher {
                    NotificationCenter.default.post(name: .classNotesSearch, object: nil)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HeaderActions: View {
    @ObservedObject var store: FileStore

    var body: some View {
        let hasNote = store.selectedNoteURL != nil
        HStack(spacing: 4) {
            if hasNote {
                Text(store.hasUnsavedChanges ? "Editing" : "Saved")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(width: 44, alignment: .leading)
                    .overlay(ToolTip(text: store.hasUnsavedChanges
                        ? "Autosaves while you type, and on quit"
                        : "All changes saved to disk"))
            }

            HeaderIconButton(systemName: "folder.badge.gearshape", help: "Choose notes folder (⇧⌘O)") {
                store.pickNotesFolder()
            }

            HeaderIconButton(systemName: "folder", help: "Reveal in Finder") {
                if let url = store.selectedNoteURL {
                    store.revealInFinder(url)
                }
            }
            .disabled(!hasNote)

            HeaderIconButton(systemName: "arrow.up.forward.app", help: "Open in default editor") {
                if let url = store.selectedNoteURL {
                    store.openInDefaultEditor(url)
                }
            }
            .disabled(!hasNote)
        }
        .padding(.horizontal, 4)
    }
}

/// Icon button for the header bar, with a hover highlight and a tooltip.
private struct HeaderIconButton: View {
    let systemName: String
    let help: String
    var isActive = false
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5))
                .foregroundStyle(isActive || (isHovered && isEnabled) ? .primary : .secondary)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(isHovered && isEnabled ? 0.1 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .overlay(ToolTip(text: help))
        .accessibilityLabel(help)
    }
}

/// An AppKit tooltip. SwiftUI's `.help` doesn't show for toolbar items.
struct ToolTip: NSViewRepresentable {
    let text: String

    final class TipView: NSView {
        // Clicks pass through to the control underneath; only hovering stops here.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = TipView()
        view.toolTip = text
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.toolTip = text
    }
}

enum AppTheme {
    /// Light wash over window glass so wallpaper still reads through, like Cursor.
    static let frost = Color(red: 10 / 255, green: 12 / 255, blue: 18 / 255).opacity(0.48)
    static let sidebar = Color.black.opacity(0.28)
    static let content = Color.black.opacity(0.10)
    static let codeBackground = Color(red: 88 / 255, green: 166 / 255, blue: 255 / 255).opacity(0.12)
    static let text = Color(red: 228 / 255, green: 228 / 255, blue: 231 / 255)
    static let strong = Color(red: 250 / 255, green: 250 / 255, blue: 250 / 255)
    static let muted = Color(red: 161 / 255, green: 161 / 255, blue: 170 / 255)
    static let code = Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255)
    static let link = Color(red: 88 / 255, green: 166 / 255, blue: 255 / 255)
    static let url = Color(red: 121 / 255, green: 168 / 255, blue: 216 / 255)
    static let quote = muted
    static let listMarker = muted
    static let punctuation = Color(red: 113 / 255, green: 113 / 255, blue: 122 / 255)
    static let strike = muted
    static let html = muted
    static let selection = Color.white.opacity(0.10)
    static let divider = Color.white.opacity(0.12)
    static let heading = strong
}
