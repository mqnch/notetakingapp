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
                .keyboardShortcut("f", modifiers: .control)

                Button("Quick Open…") {
                    NotificationCenter.default.post(name: .classNotesQuickOpen, object: nil)
                }
                .keyboardShortcut("p", modifiers: .command)

                Button(store.showSyntax ? "Hide Markdown Syntax" : "Show Markdown Syntax") {
                    store.showSyntax.toggle()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Divider()

                Button(sidebarCollapsed ? "Open Sidebar" : "Collapse Sidebar") {
                    withAnimation(SidebarCollapse.animation) {
                        sidebarCollapsed.toggle()
                    }
                }
                .keyboardShortcut("\\", modifiers: .command)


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

                Button("Strikethrough") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyMarkdownStrikethrough(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("x", modifiers: [.command, .shift])

                Button("Highlight") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyMarkdownHighlight(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button("Inline Code") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyMarkdownCode(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("e", modifiers: .command)

                Button("Code Block") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyMarkdownCodeBlock(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("c", modifiers: [.command, .option])

                Button("Math") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyMath(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Button("Link") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyMarkdownLink(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Heading 1") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyHeading1(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Heading 2") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyHeading2(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("Heading 3") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyHeading3(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("Plain Text") {
                    NSApp.sendAction(#selector(ImageAwareTextView.applyBodyText(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button("Bulleted List") {
                    NSApp.sendAction(#selector(ImageAwareTextView.toggleBulletList(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("8", modifiers: [.command, .shift])

                Button("Checklist") {
                    NSApp.sendAction(#selector(ImageAwareTextView.toggleChecklist(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button("Check / Uncheck Task") {
                    NSApp.sendAction(#selector(ImageAwareTextView.toggleTaskDone(_:)), to: nil, from: nil)
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }
}

extension Notification.Name {
    static let classNotesSearch = Notification.Name("classNotesSearch")
    static let classNotesQuickOpen = Notification.Name("classNotesQuickOpen")
    static let classNotesNewFolder = Notification.Name("classNotesNewFolder")
    static let classNotesNewNote = Notification.Name("classNotesNewNote")
    /// Select and show the first occurrence of the posted string in the open note.
    static let classNotesRevealText = Notification.Name("classNotesRevealText")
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
