@preconcurrency import Foundation
import AppKit
import SwiftUI
import HorizonLensCore

/// An alert window must be able to receive Escape and keyboard focus. In particular, it
/// must not use `.screenSaver`, which can trap the user without a usable exit path.
public final class KeyableAlertWindow: NSWindow {
    public var escapeHandler: (() -> Void)?

    public override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        isReleasedWhenClosed = false
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            escapeHandler?()
            return
        }
        super.keyDown(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        escapeHandler?()
    }
}

@MainActor
private struct FullscreenAlertCard: View {
    let title: String
    let countdown: String
    let kind: NotificationKind
    let hasMeetingLink: Bool
    let onJoin: () -> Void
    let onSnooze: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(kind == .end ? "Meeting ending" : "Incoming meeting")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.system(size: 28, weight: .semibold))
                        .lineLimit(2)
                        .help(title)
                    Text(countdown)
                        .font(.system(size: 22, weight: .semibold))
                        .monospacedDigit()
                }
                HStack(spacing: 10) {
                    if kind != .end && hasMeetingLink {
                        Button("Join", action: onJoin)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                    Button("Snooze 5m", action: onSnooze)
                    Button("Dismiss", action: onDismiss)
                    Spacer(minLength: 0)
                }
            }
            .padding(28)
            .frame(maxWidth: 480)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.28), radius: 24, y: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityLabel(title)
    }
}

private final class FullscreenAlertRecord {
    let event: EventModel
    let kind: NotificationKind
    let window: KeyableAlertWindow
    var hostingView: NSHostingView<FullscreenAlertCard>?
    var expiryTask: Task<Void, Never>?
    var countdownTask: Task<Void, Never>?

    init(event: EventModel, kind: NotificationKind, window: KeyableAlertWindow) {
        self.event = event
        self.kind = kind
        self.window = window
    }
}

/// A small AppKit-hosted full-screen surface for the in-app action runner. The window is
/// retained by event ID so repeated actions do not create an unbounded window stack.
@MainActor
public final class SystemFullscreenPresenter: FullscreenPresenting {
    private var records: [String: FullscreenAlertRecord] = [:]

    /// Composition-root callbacks keep title privacy and UI actions in AppController while
    /// the services layer remains independent of the app executable.
    public var titleProvider: ((EventModel) -> String)?
    public var joinHandler: ((EventModel) -> Void)?
    public var snoozeHandler: ((EventModel) async -> Bool)?
    public var dismissHandler: ((EventModel) -> Void)?
    public var settingsStore: (any SettingsStore)?
    public var clock: any Clock = LiveClock()

    public init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public func present(event: EventModel) async {
        await present(event: event, kind: .fullScreen)
    }

    public func present(event: EventModel, kind: NotificationKind) async {
        dismiss(eventID: event.id)
        let frame = resolvedScreen()?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let window = KeyableAlertWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = NSColor.black.withAlphaComponent(0.88)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let record = FullscreenAlertRecord(event: event, kind: kind, window: window)
        records[event.id] = record
        window.escapeHandler = { [weak self] in
            self?.dismiss(eventID: event.id)
        }
        updateCard(for: record)
        window.makeKeyAndOrderFront(nil)
        scheduleExpiry(for: record)
        scheduleCountdown(for: record)
    }

    @objc private func screenParametersDidChange(_ notification: Notification) {
        relocateDetachedAlerts()
    }

    private func resolvedScreen() -> NSScreen? {
        let screens = NSScreen.screens
        if let screen = NSApp.keyWindow?.screen, Self.contains(screen, in: screens) {
            return screen
        }
        if let screen = NSScreen.main, Self.contains(screen, in: screens) {
            return screen
        }
        return screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? screens.first
    }

    private static func contains(_ candidate: NSScreen, in screens: [NSScreen]) -> Bool {
        guard let identifier = displayID(for: candidate) else {
            return screens.contains { $0 === candidate }
        }
        return screens.contains { $0 === candidate || displayID(for: $0) == identifier }
    }

    private func relocateDetachedAlerts() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        for record in records.values {
            let window = record.window
            let screenID = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            let screenIsValid = window.screen.map { candidate in
                screens.contains { screen in
                    screen === candidate || Self.displayID(for: screen) == screenID
                }
            } ?? false
            let intersectsScreen = screens.contains { $0.frame.intersects(window.frame) }
            if !screenIsValid || !intersectsScreen {
                if let fallback = resolvedScreen() {
                    window.setFrame(fallback.visibleFrame, display: true)
                }
            }
        }
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    public func window(for eventID: String) -> KeyableAlertWindow? {
        records[eventID]?.window
    }

    public func snooze(eventID: String) async {
        guard let record = records[eventID], let snoozeHandler else { return }
        if await snoozeHandler(record.event) {
            dismiss(eventID: eventID)
        }
    }

    public func dismiss(eventID: String) {
        guard let record = records.removeValue(forKey: eventID) else { return }
        record.expiryTask?.cancel()
        record.countdownTask?.cancel()
        record.window.escapeHandler = nil
        record.window.close()
    }

    public func dismissAll() {
        for eventID in Array(records.keys) {
            dismiss(eventID: eventID)
        }
    }

    private func expire(eventID: String) {
        guard let record = records.removeValue(forKey: eventID) else { return }
        record.expiryTask = nil
        record.countdownTask?.cancel()
        record.window.escapeHandler = nil
        record.window.close()
    }

    private func updateCard(for record: FullscreenAlertRecord) {
        let event = record.event
        let hideTitle = settingsStore?.value(for: .hideMeetingTitle) == true
            || settingsStore?.value(for: .eventTitleFormat) == .generic
        let title = hideTitle ? "Meeting" : (titleProvider?(event) ?? event.title ?? "Meeting")
        let card = FullscreenAlertCard(
            title: title,
            countdown: Self.countdown(for: event, now: clock.now),
            kind: record.kind,
            hasMeetingLink: event.meetingLink != nil,
            onJoin: { [weak self] in
                guard let self else { return }
                if let joinHandler {
                    joinHandler(event)
                } else if let url = event.meetingLink?.url {
                    NSWorkspace.shared.open(url)
                }
            },
            onSnooze: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.snooze(eventID: event.id)
                }
            },
            onDismiss: { [weak self] in
                guard let self else { return }
                self.dismissHandler?(event)
                self.dismiss(eventID: event.id)
            }
        )
        if let hostingView = record.hostingView {
            hostingView.rootView = card
        } else {
            let hostingView = NSHostingView(rootView: card)
            hostingView.frame = record.window.contentRect(forFrameRect: record.window.frame).insetBy(dx: 0, dy: 0)
            hostingView.autoresizingMask = [.width, .height]
            record.window.contentView = hostingView
            record.hostingView = hostingView
        }
    }

    private func scheduleExpiry(for record: FullscreenAlertRecord) {
        let event = record.event
        let now = clock.now
        let expiry = event.endDate > event.startDate ? event.endDate : event.startDate.addingTimeInterval(15 * 60)
        guard expiry > now else {
            dismiss(eventID: event.id)
            return
        }
        let delay = expiry.timeIntervalSince(now)
        record.expiryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(max(0.01, delay) * 1_000_000_000))
            } catch {
                return
            }
            self?.expire(eventID: event.id)
        }
    }

    private func scheduleCountdown(for record: FullscreenAlertRecord) {
        let eventID = record.event.id
        record.countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.records[eventID] != nil {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                guard let record = self.records[eventID] else { return }
                self.updateCard(for: record)
            }
        }
    }

    private static func countdown(for event: EventModel, now: Date) -> String {
        let active = event.startDate <= now && event.endDate > now
        let target = active ? event.endDate : event.startDate
        let seconds = Int(ceil(max(0, target.timeIntervalSince(now))))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
