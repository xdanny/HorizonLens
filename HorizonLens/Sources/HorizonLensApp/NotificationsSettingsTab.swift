import SwiftUI
import UserNotifications
import HorizonLensCore

@MainActor
struct NotificationsSettingsTab: View {
    @ObservedObject var app: AppController
    @State private var permissionStatus = "Checking…"
    @State private var permissionWarning = false

    var body: some View {
        Group {
            Section(header: Text("Notification Permission")) {
                Text(permissionStatus)
                Button("Open Notification Settings…") { openNotificationSettings() }
                if permissionWarning {
                    Text("Notifications are disabled or their alert style is not Alert. Reminders may not appear.")
                        .foregroundStyle(.orange)
                }
            }
            Section(header: Text("Start Reminder")) {
                Toggle("Start reminder", isOn: settingsBinding(app, .joinEventNotification))
                Picker("Timing", selection: settingsBinding(app, .joinEventNotificationTime)) {
                    ForEach(TimeBeforeEvent.allCases, id: \.self) { timing in
                        Text(timing.displayName).tag(timing)
                    }
                }
            }
            Section(header: Text("Incoming Alerts")) {
                Picker("Alert presentation", selection: settingsBinding(app, .alertPresentationStyle)) {
                    ForEach(AlertPresentationStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Toggle("Full-screen event notifications", isOn: settingsBinding(app, .fullscreenNotification))
                Picker("Timing", selection: settingsBinding(app, .fullscreenNotificationTime)) {
                    ForEach(TimeBeforeEvent.allCases, id: \.self) { timing in
                        Text(timing.displayName).tag(timing)
                    }
                }
                Toggle("Include events without a meeting link", isOn: settingsBinding(app, .fullscreenNotificationsForEventsWithoutMeetingLink))
            }
            Section(header: Text("End Reminder")) {
                Toggle("End reminder", isOn: settingsBinding(app, .endOfEventNotification))
                Picker("Timing", selection: settingsBinding(app, .endOfEventNotificationTime)) {
                    ForEach(TimeBeforeEventEnd.allCases, id: \.self) { timing in
                        Text(timing.displayName).tag(timing)
                    }
                }
            }
            Section(header: Text("Automatic Join")) {
                Toggle("Automatically join meetings", isOn: settingsBinding(app, .automaticEventJoin))
                Picker("Timing", selection: settingsBinding(app, .automaticEventJoinTime)) {
                    ForEach(TimeBeforeEvent.allCases, id: \.self) { timing in
                        Text(timing.displayName).tag(timing)
                    }
                }
            }
        }
        .task { await loadPermissionStatus() }
    }

    private func loadPermissionStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        permissionStatus = "Authorization: \(settings.authorizationStatus.displayName)"
        permissionWarning = settings.authorizationStatus == .denied || settings.alertStyle != .alert
    }
}
