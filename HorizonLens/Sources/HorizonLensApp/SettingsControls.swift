import AppKit
import SwiftUI
import HorizonLensCore
import HorizonLensServices

struct BrowserChoice: Identifiable, Hashable {
    let browser: Browser

    var id: String { browser.path + "|" + browser.name }
    var label: String {
        browser.path.isEmpty ? "System Default" : "\(browser.name) — \(URL(fileURLWithPath: browser.path).lastPathComponent)"
    }
}

struct BrowserPicker: View {
    let title: String
    let options: [Browser]
    @Binding var selection: Browser

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options.map(BrowserChoice.init), id: \.self) { choice in
                Text(choice.label).tag(choice.browser)
            }
        }
    }
}

/// A small AppKit recorder avoids a third-party shortcut dependency and works on macOS 12+.
@MainActor
struct ShortcutRecorderView: NSViewRepresentable {
    let action: GlobalShortcutAction
    @ObservedObject var manager: GlobalHotkeyManager
    var onError: ((String?) -> Void)? = nil

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        button.onError = onError
        button.onValidate = { [weak manager] shortcut in
            guard let shortcut else { return nil }
            return manager?.validateShortcut(shortcut, for: action)?.localizedDescription
        }
        button.onChange = { [weak manager] shortcut in
            manager?.setShortcut(shortcut, for: action)?.localizedDescription
        }
        button.title = manager.shortcut(for: action).displayString
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.onError = onError
        if !button.isRecording {
            button.title = manager.shortcut(for: action).displayString
        }
    }
}

@MainActor
struct ShortcutRecorderField: View {
    let action: GlobalShortcutAction
    @ObservedObject var manager: GlobalHotkeyManager
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ShortcutRecorderView(
                action: action,
                manager: manager,
                onError: { errorMessage = $0 }
            )
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

@MainActor
final class ShortcutRecorderButton: NSButton {
    var onChange: ((GlobalHotkey?) -> String?)?
    var onValidate: ((GlobalHotkey?) -> String?)?
    var onError: ((String?) -> Void)?
    private(set) var isRecording = false
    private var previousTitle = ""
    private var pendingShortcut: GlobalHotkey?
    private var pendingClear = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        isBordered = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        previousTitle = title
        isRecording = true
        pendingShortcut = nil
        pendingClear = false
        title = "Press shortcut…"
        onError?(nil)
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        if Self.modifierKeyCodes.contains(event.keyCode) || event.isARepeat { return }
        if event.keyCode == 53 {
            cancel()
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            pendingShortcut = nil
            pendingClear = true
            title = "Release Delete to clear"
            return
        }
        guard let shortcut = GlobalHotkey.from(event: event) else {
            showError("That key cannot be recorded.")
            return
        }
        guard shortcut.requiresModifier else {
            showError("Use Command, Control, or Option with a key.")
            return
        }
        if let message = onValidate?(shortcut) {
            showError(message)
            return
        }
        pendingShortcut = shortcut
        pendingClear = false
        title = "\(shortcut.displayString) — release to save"
    }

    override func keyUp(with event: NSEvent) {
        guard isRecording else {
            super.keyUp(with: event)
            return
        }
        // Modifier key-up events deliberately leave the captured chord untouched.
        // The following key-up commits the key-down chord, never the now-bare key.
        if Self.modifierKeyCodes.contains(event.keyCode) { return }
        if pendingClear {
            guard event.keyCode == 51 || event.keyCode == 117 else { return }
            pendingClear = false
            if let error = onChange?(nil) {
                showError(error)
            } else {
                finishRecording(title: "Not set")
            }
            return
        }
        guard let shortcut = pendingShortcut, event.keyCode == shortcut.keyCode else { return }
        pendingShortcut = nil
        if let message = onValidate?(shortcut) {
            showError(message)
            return
        }
        if let error = onChange?(shortcut) {
            showError(error)
            return
        }
        finishRecording(title: shortcut.displayString)
    }

    override func resignFirstResponder() -> Bool {
        if isRecording { cancel() }
        return super.resignFirstResponder()
    }

    private func cancel() {
        isRecording = false
        pendingShortcut = nil
        pendingClear = false
        title = previousTitle
        onError?(nil)
    }

    private func showError(_ message: String) {
        pendingShortcut = nil
        pendingClear = false
        title = previousTitle.isEmpty ? "Press shortcut…" : previousTitle
        onError?(message)
        // Stay in recording mode so the inline error is visible and the user can retry.
        isRecording = true
    }

    private func finishRecording(title newTitle: String) {
        isRecording = false
        pendingShortcut = nil
        pendingClear = false
        title = newTitle
        onError?(nil)
    }

    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 254, 255]
}

public enum RegexPatternManagerError: Error, Equatable, Sendable {
    case emptyPattern
    case invalidPattern(String)
    case duplicatePattern
}

extension RegexPatternManagerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyPattern: return "Enter a regular expression."
        case .invalidPattern: return "The regular expression is invalid."
        case .duplicatePattern: return "That regular expression already exists."
        }
    }
}

@MainActor
public final class RegexPatternManager {
    private let store: any SettingsStore
    private let key: SettingsKey<[String]>

    public init(store: any SettingsStore, key: SettingsKey<[String]>) {
        self.store = store
        self.key = key
    }

    public var patterns: [String] { store.value(for: key) }

    public func add(_ pattern: String) throws {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validate(trimmed)
        guard !patterns.contains(trimmed) else { throw RegexPatternManagerError.duplicatePattern }
        store.set(patterns + [trimmed], for: key)
    }

    public func replace(at index: Int, with pattern: String) throws {
        guard patterns.indices.contains(index) else { return }
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validate(trimmed)
        guard !patterns.enumerated().contains(where: { $0.offset != index && $0.element == trimmed }) else {
            throw RegexPatternManagerError.duplicatePattern
        }
        var result = patterns
        result[index] = trimmed
        store.set(result, for: key)
    }

    public func delete(at index: Int) {
        guard patterns.indices.contains(index) else { return }
        store.set(patterns.filter { $0 != patterns[index] }, for: key)
    }

    public static func validate(_ pattern: String) throws {
        guard !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegexPatternManagerError.emptyPattern
        }
        guard (try? NSRegularExpression(pattern: pattern)) != nil else {
            throw RegexPatternManagerError.invalidPattern(pattern)
        }
    }
}

public enum BookmarkManagerError: Error, Equatable, Sendable {
    case emptyName
    case invalidURL
    case duplicateURL
}

extension BookmarkManagerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Bookmark name must be nonempty."
        case .invalidURL: return "Enter a valid URL."
        case .duplicateURL: return "That URL is already bookmarked."
        }
    }
}

@MainActor
public final class BookmarkManager {
    private let store: any SettingsStore

    public init(store: any SettingsStore) {
        self.store = store
    }

    public var bookmarks: [Bookmark] { store.value(for: .bookmarks) }

    public func add(name: String, service: String = "", url: URL) throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw BookmarkManagerError.emptyName }
        guard let absolute = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
              url.scheme != nil else { throw BookmarkManagerError.invalidURL }
        guard !bookmarks.contains(where: { $0.url.absoluteString == absolute }) else {
            throw BookmarkManagerError.duplicateURL
        }
        store.set(bookmarks + [Bookmark(name: trimmedName, service: service, url: url)], for: .bookmarks)
    }

    public func delete(at index: Int) {
        guard bookmarks.indices.contains(index) else { return }
        store.set(bookmarks.filter { $0.url != bookmarks[index].url }, for: .bookmarks)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension View {
    /// Uses the current two-parameter API where available and the macOS 12 API in the fallback.
    @ViewBuilder
    func onSettingChange<Value: Equatable>(
        of value: Value,
        action: @escaping (Value) -> Void
    ) -> some View {
        if #available(macOS 14.0, *) {
            self.onChange(of: value) { _, newValue in action(newValue) }
        } else {
            self.onChange(of: value) { newValue in action(newValue) }
        }
    }
}
