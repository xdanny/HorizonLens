import AppKit
import SwiftUI
import UserNotifications
import HorizonLensCore
import HorizonLensServices

@MainActor
struct GeneralSettingsTab: View {
    @ObservedObject var app: AppController
    @ObservedObject var hotkeys: GlobalHotkeyManager
    let localization: LocalizationService
    @State private var language: AppLanguage = .system
    @State private var diagnosticMessage = ""
    @State private var shortcutErrors: [GlobalShortcutAction: String] = [:]

    var body: some View {
        Group {
            Section(header: Text("About HorizonLens")) {
                if #available(macOS 13.0, *) {
                    LabeledContent("Version", value: Self.version)
                    LabeledContent("Support") {
                        Button("Contact") { openExternal("mailto:support@horizonlens.app") }
                    }
                } else {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(Self.version)
                    }
                    HStack {
                        Text("Support")
                        Spacer()
                        Button("Contact") { openExternal("mailto:support@horizonlens.app") }
                    }
                }
                Button("Copy Diagnostics") {
                    Task { await copyDiagnostics() }
                }
                if !diagnosticMessage.isEmpty { Text(diagnosticMessage).foregroundStyle(.secondary) }
                PatronageSection(app: app)
            }
            Section(header: Text("General")) {
                LoginItemToggle(store: app.settings)
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .onSettingChange(of: language) { value in
                    app.settings.set(value, for: .preferredLanguage)
                    localization.language = value
                }
                Picker("Time format", selection: settingsBinding(app, .timeFormat)) {
                    ForEach(TimeFormat.allCases, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
            }
            Section(header: Text("Global Shortcuts")) {
                ForEach(GlobalShortcutAction.allCases, id: \.self) { action in
                    VStack(alignment: .leading, spacing: 4) {
                        if #available(macOS 13.0, *) {
                            LabeledContent(action.title) {
                                shortcutRecorder(for: action)
                            }
                        } else {
                            HStack {
                                Text(action.title)
                                Spacer()
                                shortcutRecorder(for: action)
                            }
                        }
                        if let error = shortcutErrors[action] {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else if let error = hotkeys.registrationErrors[action] {
                            HStack(spacing: 8) {
                                Text(error.localizedDescription)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                Button("Retry") {
                                    hotkeys.retryRegistration(for: action)
                                }
                                .controlSize(.mini)
                            }
                        }
                    }
                }
                Text("Shortcuts start unbound. Click a recorder and press a key combination.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            language = app.settings.value(for: .preferredLanguage)
        }
    }

    private func shortcutRecorder(for action: GlobalShortcutAction) -> some View {
        ShortcutRecorderView(
            action: action,
            manager: hotkeys,
            onError: { message in
                if let message {
                    shortcutErrors[action] = message
                } else {
                    shortcutErrors.removeValue(forKey: action)
                }
            }
        )
        .frame(width: 190)
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? SettingsKey.appVersion.defaultValue
    }

    private func copyDiagnostics() async {
        let notificationSettings = await UNUserNotificationCenter.current().notificationSettings()
        let input = DiagnosticsReportInput(
            appVersion: Self.version,
            build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
            provider: app.calendarCoordinator.activeProvider?.displayName ?? "None",
            health: app.providerHealth,
            selectedCalendarCount: app.selectedCalendarIDs.count,
            totalCalendarCount: app.calendars.count,
            visibleEventCount: app.visibleEvents.count,
            calendarIDs: app.calendars.map(\.id),
            calendarPermissionRequired: app.providerHealth.calendarPermissionRequired,
            notificationPermission: notificationSettings.authorizationStatus.displayName,
            googlePermissionRequired: app.providerHealth.authRequired,
            appStoreInstalled: app.settings.value(for: .isInstalledFromAppStore)
        )
        let report = DiagnosticsReportBuilder.currentReport(input: input)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        diagnosticMessage = "Diagnostics copied."
    }
}

@MainActor
struct LoginItemToggle: View {
    let store: any SettingsStore
    @State private var enabled = false
    @State private var errorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Launch at login", isOn: $enabled)
                .onSettingChange(of: enabled) { value in
                    Task {
                        do {
                            try await SystemLoginItemManager(store: store).setEnabled(value)
                            errorMessage = ""
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            if !errorMessage.isEmpty { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .task { enabled = SystemLoginItemManager(store: store).isEnabled }
    }
}

@MainActor
private struct PatronageSection: View {
    let app: AppController
    @State private var products: Set<String> = []
    @State private var message = ""

    var body: some View {
        Group {
            if app.settings.value(for: .isInstalledFromAppStore), !products.isEmpty {
                Text("Patronage: \(app.settings.value(for: .patronageDuration)) months")
                HStack {
                    ForEach(PatronageProduct.allCases, id: \.self) { product in
                        if products.contains(product.rawValue) {
                            Button("\(product.months) months") {
                                Task { await purchase(product) }
                            }
                        }
                    }
                    Button("Restore") { Task { await restore() } }
                }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .task {
            guard app.settings.value(for: .isInstalledFromAppStore) else { return }
            do {
                products = try await PatronageService(
                    store: StoreKitPatronageStore(),
                    settings: app.settings
                ).loadProducts()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func purchase(_ product: PatronageProduct) async {
        let result = await PatronageService(
            store: StoreKitPatronageStore(),
            settings: app.settings
        ).purchase(product.rawValue)
        message = Self.message(for: result)
    }

    private func restore() async {
        let result = await PatronageService(
            store: StoreKitPatronageStore(),
            settings: app.settings
        ).restore()
        message = Self.message(for: result)
    }

    private static func message(for result: PatronagePurchaseResult) -> String {
        switch result {
        case .purchased: return "Purchase completed."
        case .restored: return "Purchases restored."
        case .cancelled: return "Purchase cancelled."
        case .pending: return "Purchase is pending."
        case .unavailable: return "Products are unavailable."
        case .failed(let error): return error
        }
    }
}
