@preconcurrency import AppKit
@preconcurrency import Carbon
import Foundation
import Combine
import HorizonLensCore

public enum GlobalShortcutAction: String, CaseIterable, Hashable, Sendable {
    case createMeeting = "createMeetingShortcut"
    case openMenu = "openMenuShortcut"
    case joinEvent = "joinEventShortcut"
    case openClipboard = "openClipboardShortcut"
    case toggleMeetingTitleVisibility = "toggleMeetingTitleVisibilityShortcut"

    public var userDefaultsKey: String {
        switch self {
        case .createMeeting: return KeyboardShortcutSettingsKey.createMeeting
        case .openMenu: return KeyboardShortcutSettingsKey.openMenu
        case .joinEvent: return KeyboardShortcutSettingsKey.joinEvent
        case .openClipboard: return KeyboardShortcutSettingsKey.openClipboard
        case .toggleMeetingTitleVisibility: return KeyboardShortcutSettingsKey.toggleMeetingTitleVisibility
        }
    }

    public var title: String {
        switch self {
        case .createMeeting: return "Create Meeting"
        case .openMenu: return "Open Menu"
        case .joinEvent: return "Join Nearest Meeting"
        case .openClipboard: return "Open Meeting from Clipboard"
        case .toggleMeetingTitleVisibility: return "Toggle Meeting Name Visibility"
        }
    }
}

/// A Carbon key code and normalized Carbon modifier mask. The zero value means unbound.
public struct GlobalHotkey: Equatable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = Self.normalizedModifiers(modifiers)
    }

    public static let unbound = GlobalHotkey(keyCode: 0, modifiers: 0)
    // Key code zero is the A key, so a Command+A chord is still a valid binding.
    public var isBound: Bool { keyCode != 0 || modifiers != 0 }
    public var isFunctionKey: Bool { Self.functionKeyCodes.contains(keyCode) }
    public var requiresModifier: Bool {
        isFunctionKey || modifiers & UInt32(cmdKey | controlKey | optionKey) != 0
    }
    public var isSystemReserved: Bool {
        guard modifiers & UInt32(cmdKey) != 0 else { return false }
        if [12, 13, 43, 48, 49, 50].contains(keyCode) { return true } // Q, W, comma, Tab, Space, backtick
        if keyCode == 53 { return true }
        return modifiers & UInt32(shiftKey) != 0 && [98, 99, 100].contains(keyCode)
    }

    public var displayString: String {
        guard isBound else { return "Not set" }
        var pieces: [String] = []
        if modifiers & UInt32(cmdKey) != 0 { pieces.append("⌘") }
        if modifiers & UInt32(optionKey) != 0 { pieces.append("⌥") }
        if modifiers & UInt32(controlKey) != 0 { pieces.append("⌃") }
        if modifiers & UInt32(shiftKey) != 0 { pieces.append("⇧") }
        pieces.append(Self.keyDisplayName(for: keyCode))
        return pieces.joined()
    }

    /// KeyboardShortcuts 2.x stores a JSON-encoded Shortcut string. Accept both its
    /// carbon field names and the equivalent NSEvent flag representation.
    public func encodedString() -> String {
        let object: [String: UInt32] = [
            "carbonKeyCode": keyCode,
            "carbonModifiers": modifiers
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func decode(_ object: Any?) -> GlobalHotkey? {
        let dictionary: [String: Any]?
        if let string = object as? String, let data = string.data(using: .utf8) {
            dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        } else if let data = object as? Data {
            dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        } else {
            dictionary = object as? [String: Any]
        }
        guard let dictionary else { return nil }
        let keyCode = Self.uint32(dictionary["carbonKeyCode"] ?? dictionary["keyCode"])
        let modifiers = Self.uint32(dictionary["carbonModifiers"] ?? dictionary["modifiers"])
        guard let keyCode, let modifiers, keyCode != 0 || modifiers != 0 else { return nil }
        return GlobalHotkey(keyCode: keyCode, modifiers: modifiers)
    }

    public static func from(event: NSEvent) -> GlobalHotkey? {
        var carbon: UInt32 = 0
        if event.modifierFlags.contains(.command) { carbon |= UInt32(cmdKey) }
        if event.modifierFlags.contains(.option) { carbon |= UInt32(optionKey) }
        if event.modifierFlags.contains(.control) { carbon |= UInt32(controlKey) }
        if event.modifierFlags.contains(.shift) { carbon |= UInt32(shiftKey) }
        return GlobalHotkey(keyCode: UInt32(event.keyCode), modifiers: carbon)
    }

    static func keyDisplayName(for keyCode: UInt32) -> String {
        let specialNames: [UInt32: String] = [
            36: "Return", 48: "Tab", 53: "Escape", 51: "Delete", 117: "Forward Delete",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        if let name = specialNames[keyCode] { return name }
        guard keyCode <= UInt32(UInt16.max),
              let inputSource = TISCopyCurrentKeyboardLayoutInputSource() else {
            return "Key \(keyCode)"
        }
        defer { inputSource.release() }
        let source = inputSource.takeUnretainedValue()
        guard let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return "Key \(keyCode)"
        }
        let data = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue()
        guard let sourceBytes = CFDataGetBytePtr(data) else {
            return "Key \(keyCode)"
        }
        let layoutLength = CFDataGetLength(data)
        let layoutCapacity = max(1, layoutLength / MemoryLayout<UCKeyboardLayout>.size + 1)
        let keyboardLayout = UnsafeMutablePointer<UCKeyboardLayout>.allocate(capacity: layoutCapacity)
        defer { keyboardLayout.deallocate() }
        memcpy(keyboardLayout, sourceBytes, layoutLength)
        var deadKeyState: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 8)
        var characterCount = 0
        let capacity = characters.count
        let status = withUnsafeMutablePointer(to: &deadKeyState) { deadKeyPointer in
            withUnsafeMutablePointer(to: &characterCount) { countPointer in
                characters.withUnsafeMutableBufferPointer { buffer in
                    UCKeyTranslate(
                        keyboardLayout,
                        UInt16(keyCode),
                        UInt16(kUCKeyActionDown),
                        0,
                        UInt32(LMGetKbdType()),
                        UInt32(kUCKeyTranslateNoDeadKeysBit),
                        deadKeyPointer,
                        capacity,
                        countPointer,
                        buffer.baseAddress
                    )
                }
            }
        }
        guard status == noErr, characterCount > 0, characterCount <= capacity else { return "Key \(keyCode)" }
        let name = String(decoding: characters.prefix(characterCount), as: UTF16.self)
        if name.count == 1, let scalar = name.unicodeScalars.first, CharacterSet.letters.contains(scalar) {
            return name.uppercased()
        }
        return name.isEmpty ? "Key \(keyCode)" : name
    }

    private static let functionKeyCodes: Set<UInt32> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
        105, 107, 106, 113, 110, 64, 79, 80, 90
    ]

    private static func normalizedModifiers(_ value: UInt32) -> UInt32 {
        let carbonMask = UInt32(shiftKey | controlKey | optionKey | cmdKey)
        // NSEvent flags occupy the high bits; legacy values normally contain Carbon flags.
        if value & 0xFFFF_0000 != 0 {
            var result: UInt32 = 0
            if value & UInt32(NSEvent.ModifierFlags.command.rawValue) != 0 { result |= UInt32(cmdKey) }
            if value & UInt32(NSEvent.ModifierFlags.option.rawValue) != 0 { result |= UInt32(optionKey) }
            if value & UInt32(NSEvent.ModifierFlags.control.rawValue) != 0 { result |= UInt32(controlKey) }
            if value & UInt32(NSEvent.ModifierFlags.shift.rawValue) != 0 { result |= UInt32(shiftKey) }
            return result
        }
        return value & carbonMask
    }

    private static func uint32(_ value: Any?) -> UInt32? {
        if let value = value as? NSNumber { return value.uint32Value }
        if let value = value as? Int, value >= 0 { return UInt32(value) }
        if let value = value as? String { return UInt32(value) }
        return nil
    }
}

public enum GlobalHotkeyManagerError: Error, Equatable {
    case notStarted
    case modifierRequired
    case duplicateShortcut(GlobalShortcutAction)
    case systemReservedShortcut
    case carbon(operation: String, status: OSStatus)
}

extension GlobalHotkeyManagerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notStarted: return "Global shortcuts are not ready yet."
        case .modifierRequired: return "Use Command, Control, or Option with a key."
        case .duplicateShortcut: return "That shortcut is already assigned to another action."
        case .systemReservedShortcut: return "That shortcut is reserved by the system."
        case .carbon(let operation, _):
            return "Could not \(operation) the global shortcut. Another app may already be using it."
        }
    }

    /// Carbon status codes remain available to diagnostics without leaking them into
    /// the user-facing explanation.
    public var diagnosticDescription: String {
        if case .carbon(let operation, let status) = self {
            return "Could not \(operation) the global shortcut (Carbon status \(status))."
        }
        return errorDescription ?? String(describing: self)
    }
}

struct GlobalHotkeyCarbonError: Error {
    let operation: String
    let status: OSStatus
}

protocol GlobalHotkeyRegistration: AnyObject {}

@MainActor
protocol GlobalHotkeyCarbonAdapting: AnyObject {
    func installEventHandler(context: UnsafeMutableRawPointer?) throws
    func removeEventHandler() throws
    func registerHotKey(_ shortcut: GlobalHotkey, id: UInt32) throws -> any GlobalHotkeyRegistration
    func unregisterHotKey(_ registration: any GlobalHotkeyRegistration) throws
}

private final class CarbonHotkeyRegistration: GlobalHotkeyRegistration {
    let reference: EventHotKeyRef
    init(reference: EventHotKeyRef) {
        self.reference = reference
    }
}

@MainActor
private final class CarbonGlobalHotkeyAdapter: GlobalHotkeyCarbonAdapting {
    private var eventHandler: EventHandlerRef?

    func installEventHandler(context: UnsafeMutableRawPointer?) throws {
        var types = [
            EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        var handler: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            hotkeyEventHandler,
            2,
            &types,
            context,
            &handler
        )
        guard status == noErr else {
            throw GlobalHotkeyCarbonError(operation: "install the event handler for", status: status)
        }
        eventHandler = handler
    }

    func removeEventHandler() throws {
        guard let eventHandler else { return }
        let status = RemoveEventHandler(eventHandler)
        guard status == noErr else {
            throw GlobalHotkeyCarbonError(operation: "remove the event handler for", status: status)
        }
        self.eventHandler = nil
    }

    func registerHotKey(_ shortcut: GlobalHotkey, id: UInt32) throws -> any GlobalHotkeyRegistration {
        var reference: EventHotKeyRef?
        let hotkeyID = EventHotKeyID(signature: hotkeyCarbonSignature, id: id)
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotkeyID,
            GetApplicationEventTarget(),
            0,
            &reference
        )
        guard status == noErr, let reference else {
            throw GlobalHotkeyCarbonError(operation: "register", status: status == noErr ? -1 : status)
        }
        return CarbonHotkeyRegistration(reference: reference)
    }

    func unregisterHotKey(_ registration: any GlobalHotkeyRegistration) throws {
        guard let registration = registration as? CarbonHotkeyRegistration else {
            throw GlobalHotkeyCarbonError(operation: "unregister", status: -1)
        }
        let status = UnregisterEventHotKey(registration.reference)
        guard status == noErr else {
            throw GlobalHotkeyCarbonError(operation: "unregister", status: status)
        }
    }
}

private let hotkeyCarbonSignature: OSType = 0x484C_4E53

private struct RegisteredHotkey {
    let id: UInt32
    let token: any GlobalHotkeyRegistration
}

@MainActor
public protocol GlobalHotkeyHandling: AnyObject {
    func performGlobalHotkey(_ action: GlobalShortcutAction) async
}

@MainActor
public final class GlobalHotkeyManager: ObservableObject {
    @Published public private(set) var shortcuts: [GlobalShortcutAction: GlobalHotkey] = [:]
    @Published public private(set) var lastError: GlobalHotkeyManagerError?
    @Published public private(set) var registrationErrors: [GlobalShortcutAction: GlobalHotkeyManagerError] = [:]

    private let defaults: UserDefaults
    private weak var handler: (any GlobalHotkeyHandling)?
    private let carbon: any GlobalHotkeyCarbonAdapting
    private var registrations: [GlobalShortcutAction: RegisteredHotkey] = [:]
    // A failed rollback can leave a Carbon reference alive. Keep it alive but ignore
    // its events until a later stop can unregister it successfully.
    private var orphanedRegistrations: [UInt32: any GlobalHotkeyRegistration] = [:]
    private var eventHandlerInstalled = false
    private var callbackContext: HotkeyCallbackContext?
    private static var activeCallbackContexts: [ObjectIdentifier: HotkeyCallbackContext] = [:]
    private var started = false
    private var nextRegistrationID: UInt32 = 1
    private var dispatchedRegistrationIDs: Set<UInt32> = []

    public convenience init(
        defaults: UserDefaults = .standard,
        handler: (any GlobalHotkeyHandling)? = nil
    ) {
        self.init(defaults: defaults, handler: handler, carbon: CarbonGlobalHotkeyAdapter())
    }

    init(
        defaults: UserDefaults,
        handler: (any GlobalHotkeyHandling)? = nil,
        carbon: any GlobalHotkeyCarbonAdapting
    ) {
        self.defaults = defaults
        self.handler = handler
        self.carbon = carbon
        for action in GlobalShortcutAction.allCases {
            shortcuts[action] = GlobalHotkey.decode(defaults.object(forKey: action.userDefaultsKey))
        }
    }

    public func shortcut(for action: GlobalShortcutAction) -> GlobalHotkey {
        shortcuts[action] ?? .unbound
    }

    public func start() {
        guard !started else { return }
        registrationErrors.removeAll()
        var pendingValidation: [GlobalShortcutAction: GlobalHotkey] = [:]
        for action in GlobalShortcutAction.allCases {
            guard let shortcut = shortcuts[action], shortcut.isBound else {
                registrationErrors.removeValue(forKey: action)
                continue
            }
            if let error = validateShortcut(shortcut, for: action) {
                registrationErrors[action] = error
            } else {
                pendingValidation[action] = shortcut
            }
        }
        if !eventHandlerInstalled {
            let context = HotkeyCallbackContext(manager: self)
            callbackContext = context
            do {
                try carbon.installEventHandler(context: Unmanaged.passUnretained(context).toOpaque())
                eventHandlerInstalled = true
                Self.activeCallbackContexts[ObjectIdentifier(context)] = context
            } catch {
                let error = Self.managerError(error)
                for action in pendingValidation.keys {
                    registrationErrors[action] = error
                }
                started = false
                callbackContext = nil
                lastError = registrationErrors.values.first ?? error
                return
            }
        }
        started = true
        for action in GlobalShortcutAction.allCases {
            guard let shortcut = pendingValidation[action], registrations[action] == nil else { continue }
            do {
                registrations[action] = try register(shortcut)
                registrationErrors.removeValue(forKey: action)
            } catch {
                let error = Self.managerError(error)
                registrationErrors[action] = error
                lastError = error
            }
        }
        lastError = registrationErrors.values.first
    }

    public func retryRegistration(for action: GlobalShortcutAction) {
        let shortcut = shortcuts[action] ?? .unbound
        guard shortcut.isBound else {
            registrationErrors.removeValue(forKey: action)
            lastError = registrationErrors.values.first
            return
        }
        if let error = validateShortcut(shortcut, for: action) {
            registrationErrors[action] = error
            lastError = error
            return
        }
        if !started { start() }
        guard started else {
            let error = GlobalHotkeyManagerError.notStarted
            registrationErrors[action] = error
            lastError = error
            return
        }
        if registrations[action] != nil {
            registrationErrors.removeValue(forKey: action)
            lastError = registrationErrors.values.first
            return
        }
        do {
            registrations[action] = try register(shortcut)
            registrationErrors.removeValue(forKey: action)
            lastError = registrationErrors.values.first
        } catch {
            let error = Self.managerError(error)
            registrationErrors[action] = error
            lastError = error
        }
    }

    public func stop() {
        started = false
        var firstError: GlobalHotkeyManagerError?
        for action in Array(registrations.keys) {
            guard let registration = registrations[action] else { continue }
            do {
                try carbon.unregisterHotKey(registration.token)
                registrations.removeValue(forKey: action)
            } catch {
                firstError = firstError ?? Self.managerError(error)
            }
        }
        for id in Array(orphanedRegistrations.keys) {
            guard let registration = orphanedRegistrations[id] else { continue }
            do {
                try carbon.unregisterHotKey(registration)
                orphanedRegistrations.removeValue(forKey: id)
            } catch {
                firstError = firstError ?? Self.managerError(error)
            }
        }
        dispatchedRegistrationIDs.removeAll()
        guard registrations.isEmpty && orphanedRegistrations.isEmpty else {
            lastError = firstError
            return
        }
        if eventHandlerInstalled {
            do {
                try carbon.removeEventHandler()
                eventHandlerInstalled = false
                if let context = callbackContext {
                    Self.activeCallbackContexts.removeValue(forKey: ObjectIdentifier(context))
                }
                callbackContext = nil
                lastError = firstError
            } catch {
                lastError = Self.managerError(error)
            }
        } else {
            callbackContext = nil
            lastError = firstError
        }
    }

    @discardableResult
    public func setShortcut(_ shortcut: GlobalHotkey?, for action: GlobalShortcutAction) -> GlobalHotkeyManagerError? {
        let value = shortcut?.isBound == true ? shortcut! : .unbound
        if let error = validateShortcut(value, for: action) {
            return fail(error, for: action)
        }
        guard started else { return fail(.notStarted, for: action) }
        let previous = shortcuts[action] ?? .unbound
        let previousRegistration = registrations[action]
        if value == previous && ((value.isBound && previousRegistration != nil) || !value.isBound) {
            registrationErrors.removeValue(forKey: action)
            lastError = registrationErrors.values.first
            return nil
        }

        if !value.isBound {
            guard let previousRegistration else {
                commit(value, for: action)
                lastError = nil
                return nil
            }
            do {
                try carbon.unregisterHotKey(previousRegistration.token)
                registrations.removeValue(forKey: action)
                commit(value, for: action)
                lastError = nil
                return nil
            } catch {
                return fail(Self.managerError(error), for: action)
            }
        }

        // Register the replacement under a fresh Carbon ID while the previous
        // registration is still alive. This is the atomic swap boundary.
        let newRegistration: RegisteredHotkey
        do {
            newRegistration = try register(value)
        } catch {
            return fail(Self.managerError(error), for: action)
        }

        if let previousRegistration {
            do {
                try carbon.unregisterHotKey(previousRegistration.token)
                registrations.removeValue(forKey: action)
            } catch {
                let previousError = Self.managerError(error)
                do {
                    try carbon.unregisterHotKey(newRegistration.token)
                } catch {
                    orphanedRegistrations[newRegistration.id] = newRegistration.token
                }
                return fail(previousError, for: action)
            }
        }
        registrations[action] = newRegistration
        commit(value, for: action)
        lastError = nil
        return nil
    }

    func validateShortcut(_ shortcut: GlobalHotkey, for action: GlobalShortcutAction) -> GlobalHotkeyManagerError? {
        guard shortcut.isBound else { return nil }
        guard shortcut.requiresModifier else { return .modifierRequired }
        guard !shortcut.isSystemReserved else { return .systemReservedShortcut }
        if let duplicate = shortcuts.first(where: { $0.key != action && $0.value == shortcut }) {
            return .duplicateShortcut(duplicate.key)
        }
        return nil
    }

    fileprivate func handleHotkeyPressed(id: UInt32) {
        dispatchedRegistrationIDs.remove(id)
    }

    fileprivate func handleHotkey(id: UInt32) {
        guard started, !dispatchedRegistrationIDs.contains(id),
              let registration = registrations.first(where: { $0.value.id == id }) else { return }
        dispatchedRegistrationIDs.insert(id)
        let action = registration.key
        Task { [weak handler] in
            await handler?.performGlobalHotkey(action)
        }
    }

    private func register(_ shortcut: GlobalHotkey) throws -> RegisteredHotkey {
        let id = allocateRegistrationID()
        let token = try carbon.registerHotKey(shortcut, id: id)
        return RegisteredHotkey(id: id, token: token)
    }

    private func allocateRegistrationID() -> UInt32 {
        defer { nextRegistrationID &+= 1 }
        if nextRegistrationID == 0 { nextRegistrationID = 1 }
        return nextRegistrationID
    }

    private func commit(_ value: GlobalHotkey, for action: GlobalShortcutAction) {
        registrationErrors.removeValue(forKey: action)
        shortcuts[action] = value
        if value.isBound {
            defaults.set(value.encodedString(), forKey: action.userDefaultsKey)
        } else {
            defaults.removeObject(forKey: action.userDefaultsKey)
        }
    }

    private func fail(_ error: GlobalHotkeyManagerError, for action: GlobalShortcutAction) -> GlobalHotkeyManagerError {
        registrationErrors[action] = error
        lastError = error
        return error
    }

    private static func managerError(_ error: Error) -> GlobalHotkeyManagerError {
        if let carbonError = error as? GlobalHotkeyCarbonError {
            return .carbon(operation: carbonError.operation, status: carbonError.status)
        }
        return .carbon(operation: "update", status: -1)
    }

}

private func hotkeyEventHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return noErr }
    let kind = GetEventKind(event)
    guard kind == UInt32(kEventHotKeyPressed) || kind == UInt32(kEventHotKeyReleased) else { return noErr }
    var hotkeyID = EventHotKeyID(signature: 0, id: 0)
    let status = GetEventParameter(
        event,
        UInt32(kEventParamDirectObject),
        UInt32(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotkeyID
    )
    guard status == noErr, hotkeyID.signature == hotkeyCarbonSignature else { return noErr }
    let context = Unmanaged<HotkeyCallbackContext>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor in
        if kind == UInt32(kEventHotKeyPressed) {
            context.manager?.handleHotkeyPressed(id: hotkeyID.id)
        } else {
            context.manager?.handleHotkey(id: hotkeyID.id)
        }
    }
    return noErr
}

/// Carbon owns only an unretained callback pointer. The manager keeps this context
/// alive until every Carbon unregister operation and handler removal has succeeded.
private final class HotkeyCallbackContext: @unchecked Sendable {
    weak var manager: GlobalHotkeyManager?

    init(manager: GlobalHotkeyManager) {
        self.manager = manager
    }
}
