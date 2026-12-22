import AppKit
import SwiftUI
import HorizonLensCore
import HorizonLensServices
import UserNotifications

extension UNAuthorizationStatus {
    var displayName: String {
        switch self {
        case .notDetermined: return "Not Determined"
        case .denied: return "Denied"
        case .authorized: return "Authorized"
        case .provisional: return "Provisional"
        case .ephemeral: return "Ephemeral"
        @unknown default: return "Unknown"
        }
    }
}

@MainActor
func settingsBinding<Value>(
    _ app: AppController,
    _ key: SettingsKey<Value>
) -> Binding<Value> {
    Binding(
        get: { app.settings.value(for: key) },
        set: { value in
            app.settings.set(value, for: key)
            updateOpeningPreferences(app)
            app.redraw()
        }
    )
}

@MainActor
func openExternal(_ address: String) {
    guard let url = URL(string: address) else { return }
    NSWorkspace.shared.open(url)
}

@MainActor
func openCalendarSettings() {
    openExternal("x-apple.systempreferences:com.apple.preference.internetaccounts")
}

@MainActor
func openNotificationSettings() {
    openExternal("x-apple.systempreferences:com.apple.preference.notifications")
}

@MainActor
func browserOptions(for app: AppController, current: Browser? = nil) -> [Browser] {
    BrowserManager(store: app.settings).pickerOptions(current: current)
}

@MainActor
func updateOpeningPreferences(_ app: AppController) {
    var modes: [String: MeetingOpeningMode] = [:]
    for (provider, raw) in app.settings.value(for: .providerOpeningModes) {
        if let mode = MeetingOpeningMode(rawValue: raw) { modes[provider] = mode }
    }
    app.updateOpeningSettings(MeetingOpeningSettings(
        providerBrowsers: app.settings.value(for: .providerBrowsers),
        defaultBrowser: app.settings.value(for: .defaultBrowser),
        providerOpeningModes: modes,
        providerOpeningModeRawValues: app.settings.value(for: .providerOpeningModes),
        createMeetingBrowser: app.settings.value(for: .browserForCreateMeeting),
        chromePWAInstalled: NSWorkspaceAdapter().isApplicationInstalled(bundleID: "com.google.Chrome")
    ))
}
