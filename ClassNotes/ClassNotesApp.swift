import SwiftUI
import AppKit

enum AppName {
    static let display = "note taking app"
}

@main
struct ClassNotesApp: App {
    @StateObject private var store = FileStore()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("sidebarCollapsed") private var sidebarCollapsed = false

    var body: some Scene {
        WindowGroup(AppName.display) {
            ContentView()
                .environmentObject(store)
                .modifier(WindowContainerGlass())
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.saveIfNeededImmediately()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    store.saveIfNeededImmediately()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active {
                        store.saveIfNeededImmediately()
                    }
                }
        }
        .defaultSize(width: 1100, height: 700)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About \(AppName.display)") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationName: AppName.display
                    ])
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("New Note") {
                    NotificationCenter.default.post(name: .classNotesNewNote, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.rootURL == nil)

                Button("New Folder…") {
                    NotificationCenter.default.post(name: .classNotesNewFolder, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(store.rootURL == nil)

                Divider()

                Button("Open Notes Folder…") {
                    store.pickNotesFolder()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            CommandGroup(after: .saveItem) {
                Button("Save") {
                    store.saveIfNeededImmediately()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(store.selectedNoteURL == nil)
            }

            CommandMenu("Notes") {
                Button("Search Notes…") {
                    NotificationCenter.default.post(name: .classNotesSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Button("Quick Open…") {
                    NotificationCenter.default.post(name: .classNotesQuickOpen, object: nil)
                }
                .keyboardShortcut("p", modifiers: .command)

                Button("Toggle Preview") {
                    store.showPreview.toggle()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Divider()

                Button(sidebarCollapsed ? "Open Sidebar" : "Collapse Sidebar") {
                    withAnimation(SidebarCollapse.animation) {
                        sidebarCollapsed.toggle()
                    }
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button("Focus Notes Shell") {
                    NotificationCenter.default.post(name: .classNotesToggleShell, object: nil)
                }
                .keyboardShortcut("`", modifiers: .control)

                Divider()

                Button("Reveal in Finder") {
                    if let url = store.selectedNoteURL {
                        store.revealInFinder(url)
                    }
                }
                .disabled(store.selectedNoteURL == nil)

                Button("Open in Default Editor") {
                    if let url = store.selectedNoteURL {
                        store.openInDefaultEditor(url)
                    }
                }
                .disabled(store.selectedNoteURL == nil)
            }

            CommandMenu("Format") {
                Button("Bold") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyMarkdownBold(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("b", modifiers: .command)

                Button("Italic") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyMarkdownItalic(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("i", modifiers: .command)
            }
        }
    }
}

extension Notification.Name {
    static let classNotesSearch = Notification.Name("classNotesSearch")
    static let classNotesQuickOpen = Notification.Name("classNotesQuickOpen")
    static let classNotesNewFolder = Notification.Name("classNotesNewFolder")
    static let classNotesNewNote = Notification.Name("classNotesNewNote")
    static let classNotesToggleShell = Notification.Name("classNotesToggleShell")
    static let classNotesEditorFocused = Notification.Name("classNotesEditorFocused")
}

private struct WindowContainerGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.containerBackground(for: .window) {
                glass
            }
        } else {
            content.background(glass)
        }
    }

    private var glass: some View {
        WindowGlass()
            .overlay(AppTheme.frost)
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
