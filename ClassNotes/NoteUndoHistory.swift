import Foundation

/// Undo history for one note, kept as snapshots of its text.
///
/// It differs from AppKit's built-in undo in two ways:
/// - Steps are small. The editor commits a step at every newline, pause,
///   caret move, and command, so one ⌘Z never takes out several bullet points.
/// - Nothing is lost. Undoing and then typing doesn't throw away what was
///   undone: those states are added back onto the history, as in Emacs, so
///   undoing further walks back through them too.
final class NoteUndoHistory {
    struct State {
        var text: String
        var selection: NSRange
    }

    private(set) var states: [State]
    /// Which state is on screen while undoing or redoing; nil at the latest.
    private var cursor: Int?
    private var bytes: Int

    private static let maxStates = 600
    private static let maxBytes = 40_000_000

    init(text: String, selection: NSRange) {
        states = [State(text: text, selection: selection)]
        bytes = text.utf8.count
    }

    var isUndoing: Bool { cursor != nil }
    var canUndo: Bool { (cursor ?? states.count - 1) > 0 }
    var canRedo: Bool { cursor.map { $0 < states.count - 1 } ?? false }
    var latestText: String? { states.last?.text }

    /// Records the note as it is now as a step, if it changed since the last one.
    func commit(text: String, selection: NSRange) {
        guard cursor == nil, states.last?.text != text else { return }
        append(State(text: text, selection: selection))
    }

    /// The user is about to edit partway through undoing. Keep what they
    /// undid by adding the states they stepped back through, newest first,
    /// so the one on screen becomes the latest and every earlier state is
    /// still a ⌘Z away.
    func beginEditingWhileUndoing() {
        guard let cursor else { return }
        self.cursor = nil
        guard cursor < states.count - 1 else { return }
        for state in states[cursor..<(states.count - 1)].reversed() {
            append(state)
        }
    }

    func undo() -> State? {
        let current = cursor ?? states.count - 1
        guard current > 0 else { return nil }
        cursor = current - 1
        return states[current - 1]
    }

    func redo() -> State? {
        guard let current = cursor, current < states.count - 1 else { return nil }
        let next = current + 1
        cursor = next == states.count - 1 ? nil : next
        return states[next]
    }

    private func append(_ state: State) {
        states.append(state)
        bytes += state.text.utf8.count
        while states.count > 1, states.count > Self.maxStates || bytes > Self.maxBytes {
            bytes -= states.removeFirst().text.utf8.count
            if let cursor { self.cursor = max(0, cursor - 1) }
        }
    }
}
