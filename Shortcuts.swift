import SwiftUI
import Carbon.HIToolbox

enum EditorAction: String, CaseIterable, Codable {
    case play, previousFrame, nextFrame, previousSecond, nextSecond
    case trimStart, trimEnd, split, remove
    case newProject, importMedia, export

    var defaults: (title: String, key: KeyChord) {
        switch self {
        case .play: ("Play or pause", KeyChord(" "))
        case .previousFrame: ("Previous frame", KeyChord("\u{f702}"))
        case .nextFrame: ("Next frame", KeyChord("\u{f703}"))
        case .previousSecond: ("Back one second", KeyChord("\u{f702}", .shift))
        case .nextSecond: ("Forward one second", KeyChord("\u{f703}", .shift))
        case .trimStart: ("Trim start to playhead", KeyChord("q"))
        case .trimEnd: ("Trim end to playhead", KeyChord("w"))
        case .split: ("Split at playhead", KeyChord("b", .command))
        case .remove: ("Remove from timeline", KeyChord("\u{7f}"))
        case .newProject: ("New project", KeyChord("n", .command))
        case .importMedia: ("Import media", KeyChord("i", .command))
        case .export: ("Export MP4", KeyChord("e", .command))
        }
    }

    var repeats: Bool {
        switch self {
        case .previousFrame, .nextFrame, .previousSecond, .nextSecond: true
        default: false
        }
    }
}

struct KeyChord: Hashable, Codable, CustomStringConvertible {
    private static let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private static let functionKeys = ["\u{7f}": "Delete", "\u{f700}": "↑", "\u{f701}": "↓",
                                       "\u{f702}": "←", "\u{f703}": "→"]
    private let key: String
    private let flags: UInt

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = []) {
        self.key = key
        // AppKit supplies Fn for arrow keys and Forward Delete even without a separate modifier.
        let mask = Self.functionKeys[key] == nil ? Self.modifiers.union(.function) : Self.modifiers
        flags = modifiers.intersection(mask).rawValue
    }

    init?(_ event: NSEvent) {
        if (event.charactersIgnoringModifiers ?? "").isEmpty,
           event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete {
            self.init("\u{7f}", event.modifierFlags)
            return
        }
        switch event.specialKey {
        case .delete, .backspace, .deleteForward: self.init("\u{7f}", event.modifierFlags)
        default:
            guard let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return nil }
            self.init(key, event.modifierFlags)
        }
    }

    var description: String {
        let modifiers = NSEvent.ModifierFlags(rawValue: flags)
        var label = ""
        if modifiers.contains(.control) { label += "⌃" }
        if modifiers.contains(.option) { label += "⌥" }
        if modifiers.contains(.shift) { label += "⇧" }
        if modifiers.contains(.command) { label += "⌘" }
        return label + (key == " " ? "Space" : Self.functionKeys[key] ?? key.uppercased())
    }

    func validate() throws {
        if flags & NSEvent.ModifierFlags.function.rawValue != 0 {
            throw Problem("Fn and function keys aren’t supported. Choose another combination.")
        }
        guard key == key.lowercased(), flags & ~Self.modifiers.rawValue == 0,
              Self.functionKeys[key] != nil || (key.utf8.count == 1 && key >= " " && key <= "~") else {
            throw Problem("Unsupported key. Use A–Z, a number, punctuation, an arrow, Space or Delete.")
        }
        let reserved = ["⌘,", "⌘.", "⌘Q", "⌘W", "⌘H", "⌘M", "⌘`", "⌘Space", "⌘A", "⌘C", "⌘V",
                        "⌘X", "⌘Z", "⇧⌘Z", "⌘F", "⌃⌘F", "⌥⌘H", "⌥⌘W", "⌥⌘M", "⇧⌘Q", "⌥⌘Space",
                        "⌃⌘Q", "⌥⇧⌘Q", "⌃Space", "⇧⌘?"]
        guard !reserved.contains(description) else { throw Problem("\(description) is reserved by macOS or Editsum. Choose another key.") }
    }
}

struct Shortcuts: Equatable {
    private static let preference = "keyboardShortcuts.v1"
    private var changes: [EditorAction: KeyChord] = [:]

    subscript(_ action: EditorAction) -> KeyChord { changes[action] ?? action.defaults.key }

    func action(for key: KeyChord) -> EditorAction? {
        EditorAction.allCases.first { self[$0] == key }
    }

    mutating func assign(_ key: KeyChord, to action: EditorAction) throws {
        try key.validate()
        if let other = self.action(for: key), other != action {
            throw Problem("\(key) is already assigned to “\(other.defaults.title)”. Choose another key.")
        }
        changes[action] = key == action.defaults.key ? nil : key
    }

    static func load(from defaults: UserDefaults) throws -> Self {
        guard let value = defaults.object(forKey: preference) else { return Self() }
        guard let data = value as? Data else { throw Problem("Invalid shortcut preferences.") }
        let keys = Self(changes: try JSONDecoder().decode([EditorAction: KeyChord].self, from: data))
        for key in keys.changes.values { try key.validate() }
        guard Set(EditorAction.allCases.map { keys[$0] }).count == EditorAction.allCases.count else {
            throw Problem("Two actions have the same shortcut.")
        }
        return keys
    }

    func save(to defaults: UserDefaults) throws {
        if changes.isEmpty { defaults.removeObject(forKey: Self.preference) }
        else { defaults.set(try JSONEncoder().encode(changes), forKey: Self.preference) }
    }
}

struct ShortcutDraft {
    var keys = Shortcuts()
    var recording: EditorAction?
    var warning: String?

    mutating func record(_ event: NSEvent) {
        guard let recording, !event.isARepeat else { return }
        if event.keyCode == kVK_Escape {
            self.recording = nil
            warning = nil
            return
        }
        do {
            guard let key = KeyChord(event) else { throw Problem("Press a key with or without modifiers.") }
            try keys.assign(key, to: recording)
            self.recording = nil
            warning = nil
        } catch { warning = error.localizedDescription }
    }
}

struct ShortcutNotice: View {
    let message: String

    var body: some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
        .onChange(of: message, initial: true) { AccessibilityNotification.Announcement(message).post() }
    }
}

struct ShortcutSettings: View {
    let editor: Editor
    @State var draft: ShortcutDraft
    @State private var monitor: Any?

    private var feedback: some View {
        Group {
            if let warning = draft.warning {
                ShortcutNotice(message: warning)
            } else {
                Text(draft.recording == nil ? "Save applies these shortcuts to all projects on this Mac." :
                        "If nothing appears, macOS may be using that shortcut. Try a different combination.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.frame(minHeight: 34, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard Shortcuts").font(.title2.bold())
            Text("Choose a shortcut and press the new keys. Press Esc to stop recording.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(EditorAction.allCases, id: \.self) { action in
                    if action == .trimStart || action == .newProject { Divider().padding(.vertical, 3) }
                    let recording = draft.recording == action
                    HStack {
                        Text(action.defaults.title)
                        Spacer()
                        Button {
                            draft.warning = nil
                            draft.recording = recording ? nil : action
                        } label: {
                            Text(recording ? "Press keys…" : draft.keys[action].description).frame(width: 110)
                        }
                        .tint(recording ? .accentColor : nil)
                        .accessibilityLabel("Change shortcut for \(action.defaults.title)")
                        .accessibilityValue(recording ? "Recording" : draft.keys[action].description)
                    }
                    if recording { feedback }
                }
                if draft.recording == nil { feedback }
            }
            HStack {
                Button("Restore Defaults") { draft = ShortcutDraft() }
                Spacer()
                Button("Cancel") { editor.modal = nil }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do { try editor.saveShortcuts(draft.keys) }
                    catch { draft.warning = "Shortcuts weren’t saved. \(error.localizedDescription)" }
                }.keyboardShortcut(.defaultAction).disabled(draft.recording != nil)
            }
        }
        .frame(width: 420).padding(24)
        .onAppear {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard editor.modal == .shortcuts, editor.problem == nil, draft.recording != nil,
                      let window = event.window ?? NSApp.keyWindow, window.isKeyWindow,
                      window.sheetParent != nil, window.attachedSheet == nil
                else { return event }
                draft.record(event)
                return nil
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
