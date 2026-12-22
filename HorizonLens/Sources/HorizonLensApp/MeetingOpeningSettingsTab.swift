import AppKit
import SwiftUI
import HorizonLensCore
import HorizonLensServices

struct SettingsOpeningProvider: Hashable {
    let id: MeetingServiceID
    let title: String
    let modes: [MeetingOpeningMode]

    static let allCases: [SettingsOpeningProvider] = [
        SettingsOpeningProvider(id: .googleMeet, title: "Google Meet", modes: [.meetInOne, .googleMeetPWA]),
        SettingsOpeningProvider(id: .zoom, title: "Zoom", modes: [.zoomApp, .zoomWebApp]),
        SettingsOpeningProvider(id: .microsoftTeams, title: "Microsoft Teams", modes: [.teamsApp]),
        SettingsOpeningProvider(id: .slack, title: "Slack", modes: [.slackApp]),
        SettingsOpeningProvider(id: .jitsi, title: "Jitsi Meet", modes: [.jitsiApp])
    ]
}

enum CustomMeetingURLValidator {
    static func validate(_ string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host,
              !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = components.url else { return nil }
        return url
    }

    static func validationMessage(for string: String) -> String? {
        validate(string) == nil ? "Enter a valid HTTP or HTTPS URL with a host." : nil
    }
}

@MainActor
func configureApplicationPickerPanel(_ panel: NSOpenPanel) {
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.treatsFilePackagesAsDirectories = false
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = false
}

@MainActor
struct MeetingOpeningSettingsTab: View {
    @ObservedObject var app: AppController
    @State private var createService: CreateMeetingServices = .zoom
    @State private var createBrowser: Browser = .systemDefault
    @State private var customURLDraft = ""
    @State private var customURLDraftEdited = false
    @State private var customURLValidationMessage = ""

    var body: some View {
        Group {
            Section(header: Text("Meeting Opening")) {
                BrowserPicker(
                    title: "Default browser",
                    options: browserOptions(for: app, current: app.settings.value(for: .defaultBrowser)),
                    selection: settingsBinding(app, .defaultBrowser)
                )
            }
            Section(header: Text("Provider Browsers & Opening Modes")) {
                DisclosureGroup("Per-Service Overrides") {
                    ForEach(SettingsOpeningProvider.allCases, id: \.self) { provider in
                        ProviderOpeningRow(app: app, provider: provider)
                    }
                }
            }
            Section(header: Text("Browser Manager")) {
                BrowserManagerEditor(app: app)
            }
            Section(header: Text("Ad-hoc Meeting")) {
                Picker("Service", selection: serviceBinding) {
                    ForEach(CreateMeetingServices.allCases, id: \.self) { service in
                        Text(service.displayName).tag(service)
                    }
                }
                BrowserPicker(
                    title: "Browser",
                    options: browserOptions(for: app, current: createBrowser),
                    selection: $createBrowser
                )
                .onSettingChange(of: createBrowser) { value in
                    app.settings.set(value, for: .browserForCreateMeeting)
                    updateOpeningPreferences(app)
                }
                TextField("Custom URL", text: $customURLDraft)
                    .onSettingChange(of: customURLDraft) { value in
                        customURLDraftEdited = true
                        validateCustomURL(value)
                    }
                if shouldShowCustomURLValidation, !customURLValidationMessage.isEmpty {
                    Text(customURLValidationMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Button("New Meeting") { app.newMeetingFromUI() }
                    .disabled(createService == .customURL && CustomMeetingURLValidator.validate(customURLDraft) == nil)
            }
            Section(header: Text("Bookmarks")) {
                BookmarkManagerEditor(app: app)
            }
        }
        .task {
            createService = app.settings.value(for: .createMeetingService)
            createBrowser = app.settings.value(for: .browserForCreateMeeting)
            customURLDraft = app.settings.value(for: .createMeetingServiceUrl)
            customURLDraftEdited = false
            customURLValidationMessage = createService == .customURL
                ? CustomMeetingURLValidator.validationMessage(for: customURLDraft) ?? ""
                : ""
        }
    }

    private var shouldShowCustomURLValidation: Bool {
        createService == .customURL
            || (customURLDraftEdited && !customURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var serviceBinding: Binding<CreateMeetingServices> {
        Binding(
            get: { createService },
            set: { value in
                createService = value
                app.settings.set(value, for: .createMeetingService)
                customURLValidationMessage = value == .customURL
                    ? CustomMeetingURLValidator.validationMessage(for: customURLDraft) ?? ""
                    : ""
            }
        )
    }

    private func validateCustomURL(_ value: String) {
        customURLDraftEdited = true
        if let url = CustomMeetingURLValidator.validate(value) {
            app.settings.set(url.absoluteString, for: .createMeetingServiceUrl)
            customURLValidationMessage = ""
        } else {
            // Keep the last valid persisted value, but never enable Custom URL with
            // an invalid draft.
            customURLValidationMessage = CustomMeetingURLValidator.validationMessage(for: value)
                ?? "Enter a valid URL."
        }
    }
}

@MainActor
private struct ProviderOpeningRow: View {
    let app: AppController
    let provider: SettingsOpeningProvider
    @State private var browser: Browser = .systemDefault
    @State private var modeRaw = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(provider.title).font(.headline)
            BrowserPicker(
                title: "Browser",
                options: browserOptions(for: app, current: browser),
                selection: $browser
            )
            .onSettingChange(of: browser) { value in
                var browsers = app.settings.value(for: .providerBrowsers)
                browsers[provider.id.rawValue] = value
                app.settings.set(browsers, for: .providerBrowsers)
                updateOpeningPreferences(app)
            }
            Picker("Opening mode", selection: $modeRaw) {
                Text("Default").tag("")
                ForEach(provider.modes, id: \.self) { mode in
                    Text(mode.displayName).tag(mode.rawValue)
                }
            }
            .onSettingChange(of: modeRaw) { value in
                var modes = app.settings.value(for: .providerOpeningModes)
                if value.isEmpty { modes.removeValue(forKey: provider.id.rawValue) }
                else { modes[provider.id.rawValue] = value }
                app.settings.set(modes, for: .providerOpeningModes)
                updateOpeningPreferences(app)
            }
        }
        .task {
            browser = app.settings.value(for: .providerBrowsers)[provider.id.rawValue] ?? .systemDefault
            modeRaw = app.settings.value(for: .providerOpeningModes)[provider.id.rawValue] ?? ""
        }
    }
}

@MainActor
private struct BrowserManagerEditor: View {
    let app: AppController
    @State private var browsers: [Browser] = []
    @State private var name = ""
    @State private var path = ""
    @State private var arguments = ""
    @State private var editingName: String?
    @State private var errorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(browsers, id: \.self) { browser in
                HStack {
                    VStack(alignment: .leading) {
                        Text(browser.name).font(.headline)
                        Text(browser.path).font(.caption).foregroundStyle(.secondary)
                        if !browser.arguments.isEmpty { Text("Arguments: \(browser.arguments)").font(.caption) }
                    }
                    Spacer()
                    Button("Edit") { edit(browser) }
                    Button("Delete") {
                        BrowserManager(store: app.settings).delete(named: browser.name)
                        load()
                    }
                }
            }
            TextField("Name", text: $name)
            TextField("Application path", text: $path)
            HStack {
                Button("Choose Application…") { choosePath() }
                TextField("Arguments (optional)", text: $arguments)
            }
            HStack {
                Button(editingName == nil ? "Add Browser" : "Save Browser") { save() }
                Button("Add All Installed") {
                    BrowserManager(store: app.settings).addAllDiscovered()
                    load()
                }
                if editingName != nil { Button("Cancel") { clear() } }
            }
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.red) }
        }
        .task { load() }
    }

    private func load() {
        browsers = app.settings.value(for: .browsers)
    }

    private func edit(_ browser: Browser) {
        editingName = browser.name
        name = browser.name
        path = browser.path
        arguments = browser.arguments
        errorMessage = ""
    }

    private func clear() {
        editingName = nil
        name = ""
        path = ""
        arguments = ""
        errorMessage = ""
    }

    private func save() {
        do {
            let browser = Browser(name: name, path: path, arguments: arguments)
            let manager = BrowserManager(store: app.settings)
            if let oldName = editingName, oldName != browser.name {
                manager.delete(named: oldName)
            }
            try manager.replace(browser)
            clear()
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func choosePath() {
        let panel = NSOpenPanel()
        configureApplicationPickerPanel(panel)
        if panel.runModal() == .OK {
            path = panel.url?.path ?? ""
        }
    }
}

@MainActor
private struct BookmarkManagerEditor: View {
    let app: AppController
    @State private var bookmarks: [Bookmark] = []
    @State private var name = ""
    @State private var service = ""
    @State private var address = ""
    @State private var errorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(bookmarks.enumerated()), id: \.offset) { index, bookmark in
                HStack {
                    VStack(alignment: .leading) {
                        Text(bookmark.name)
                        Text(bookmark.url.absoluteString).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Delete") {
                        BookmarkManager(store: app.settings).delete(at: index)
                        load()
                    }
                }
            }
            TextField("Bookmark name", text: $name)
            TextField("Service (optional)", text: $service)
            TextField("https://…", text: $address)
            Button("Add Bookmark") { add() }
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.red) }
        }
        .task { load() }
    }

    private func load() { bookmarks = app.settings.value(for: .bookmarks) }

    private func add() {
        do {
            guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw BookmarkManagerError.invalidURL
            }
            try BookmarkManager(store: app.settings).add(name: name, service: service, url: url)
            name = ""
            service = ""
            address = ""
            errorMessage = ""
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
