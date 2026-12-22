@preconcurrency import Foundation
import AppKit
import HorizonLensCore
@preconcurrency import UserNotifications

public enum AppMessage: Equatable, Sendable {
    case meeting(MeetingOpeningMessage)
    case scriptFailure(String)
    case text(String)

    public var forcedAlert: Bool {
        if case .scriptFailure = self { return true }
        return false
    }

    public var body: String {
        switch self {
        case .meeting(.missingMeeting):
            return "No meeting is available."
        case .meeting(.missingLink):
            return "This event has no meeting link."
        case .meeting(.unavailableNativeApp):
            return "The meeting application is unavailable."
        case .meeting(.browserUnavailable):
            return "The selected browser is unavailable."
        case .meeting(.emptyClipboard):
            return "The clipboard is empty."
        case .meeting(.invalidClipboard):
            return "The clipboard does not contain a valid URL."
        case .meeting(.invalidCreationURL):
            return "Enter a valid custom meeting URL."
        case .scriptFailure(let detail):
            return "The AppleScript could not be run. \(detail)"
        case .text(let text):
            return text
        }
    }
}

@MainActor
public protocol AppMessageCenter: AnyObject, Sendable {
    func present(_ message: AppMessage) async
}

/// Immediate messages use fresh identifiers and never participate in plan reconciliation.
/// Script failures deliberately bypass notification permission and alert-style checks.
@MainActor
public final class SystemAppMessageCenter: AppMessageCenter {
    private var center: UNUserNotificationCenter?

    public init(center: UNUserNotificationCenter? = nil) {
        self.center = center
    }

    public func present(_ message: AppMessage) async {
        if message.forcedAlert {
            showAlert(message.body)
            return
        }
        let center = notificationCenter
        let settings = await center.notificationSettings()
        let canUseNotification = settings.authorizationStatus != .denied
            && (settings.alertStyle == .alert || settings.alertStyle == .banner)
        guard canUseNotification else {
            showAlert(message.body)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "HorizonLens"
        content.body = message.body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    private var notificationCenter: UNUserNotificationCenter {
        if let center { return center }
        let current = UNUserNotificationCenter.current()
        center = current
        return current
    }

    private func showAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "HorizonLens"
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }
}
