import SwiftUI
import HorizonLensCore
import HorizonLensServices
@preconcurrency import UserNotifications

public enum OnboardingStep: String, CaseIterable, Sendable {
    case welcome
    case calendarSource
    case authorization
    case calendarSelection
    case essentials
    case success
}

public enum OnboardingProgressStage: String, CaseIterable, Sendable {
    case welcome = "Welcome"
    case sourceAuthorization = "Source"
    case calendarSelection = "Calendar Selection"
    case essentials = "Essentials"
}

public enum OnboardingSelectionPolicy {
    public static func canContinue(selectedIDs: [String], inventoryIDs: [String]) -> Bool {
        let live = Set(inventoryIDs)
        return selectedIDs.contains { live.contains($0) }
    }

    public static func canContinue(selectedIDs: [String], inventory: [CalendarModel]) -> Bool {
        canContinue(selectedIDs: selectedIDs, inventoryIDs: inventory.map(\.id))
    }
}

@MainActor
public final class OnboardingFlowModel: ObservableObject {
    @Published public private(set) var step: OnboardingStep = .welcome
    @Published public var selectedProvider: EventStoreProvider?
    @Published public var attemptedProvider: EventStoreProvider?
    @Published public private(set) var isAuthorizing = false
    @Published public private(set) var selectedCalendarIDs: Set<String> = []
    @Published public var authorizationError: String?
    @Published public var completionError: String?
    @Published public private(set) var showsCalendarPrivacySettings = false
    @Published public var createMeetingService: CreateMeetingServices
    @Published public var createMeetingCustomURL: String
    @Published public private(set) var suggestedServiceReason: String?

    public let app: AppController
    public let hotkeys: GlobalHotkeyManager

    private var authTask: Task<Bool, Never>?
    private var authGeneration: UInt64 = 0
    private var notificationPermissionRequested = false
    private var userCustomizedCreateMeetingService = false
    private let notificationPermissionHandler: (() async -> Void)?

    public init(
        app: AppController,
        hotkeys: GlobalHotkeyManager,
        requestNotificationPermission: (() async -> Void)? = nil
    ) {
        self.app = app
        self.hotkeys = hotkeys
        self.notificationPermissionHandler = requestNotificationPermission
        self.createMeetingService = app.settings.value(for: .createMeetingService)
        self.createMeetingCustomURL = app.settings.value(for: .createMeetingServiceUrl)
        let configured = app.settings.value(for: .eventStoreProvider)
        selectedProvider = app.isCalendarProviderAvailable(configured)
            ? configured
            : EventStoreProvider.allCases.first { app.isCalendarProviderAvailable($0) }
        let provider = app.calendarCoordinator.activeProvider ?? .macOSEventKit
        selectedCalendarIDs = Set(app.settings.value(for: .selectedCalendarIDsByProvider)[provider.rawValue]
            ?? app.selectedCalendarIDs)
        if app.onboardingCompleted { step = .success }
    }

    public var calendars: [CalendarModel] { app.calendars }

    private var committedProvider: EventStoreProvider {
        let configured = app.settings.value(for: .eventStoreProvider)
        if app.isCalendarProviderAvailable(configured) { return configured }
        if let active = app.calendarCoordinator.activeProvider,
           let provider = EventStoreProvider(rawValue: active.rawValue),
           app.isCalendarProviderAvailable(provider) {
            return provider
        }
        return configured
    }

    public var customMeetingURLValidationMessage: String? {
        guard createMeetingService == .customURL else { return nil }
        return CustomMeetingURLValidator.validationMessage(for: createMeetingCustomURL)
    }

    public var canContinue: Bool {
        switch step {
        case .welcome:
            return true
        case .essentials:
            return customMeetingURLValidationMessage == nil
        case .calendarSource:
            guard let selectedProvider else { return false }
            return app.isCalendarProviderAvailable(selectedProvider)
        case .authorization, .success:
            return false
        case .calendarSelection:
            return OnboardingSelectionPolicy.canContinue(
                selectedIDs: Array(selectedCalendarIDs),
                inventory: calendars
            )
        }
    }

    public func providerUnavailableReason(_ provider: EventStoreProvider) -> String? {
        guard !app.isCalendarProviderAvailable(provider) else { return nil }
        if provider == .googleCalendar {
            return "Google Calendar is unavailable because its client ID is not configured."
        }
        return "\(provider.displayName) is unavailable."
    }

    public func selectProvider(_ provider: EventStoreProvider) {
        if let reason = providerUnavailableReason(provider) {
            authorizationError = reason
            return
        }
        selectedProvider = provider
        attemptedProvider = provider
        authorizationError = nil
        showsCalendarPrivacySettings = false
    }

    public func advance() {
        completionError = nil
        switch step {
        case .welcome:
            step = .calendarSource
        case .calendarSource:
            guard let selectedProvider, app.isCalendarProviderAvailable(selectedProvider) else {
                authorizationError = selectedProvider.flatMap(providerUnavailableReason)
                    ?? "Choose an available calendar source."
                return
            }
            step = .authorization
        case .calendarSelection:
            guard canContinue else { return }
            applySuggestedCreateMeetingServiceIfNeeded()
            step = .essentials
        case .essentials:
            guard customMeetingURLValidationMessage == nil else {
                completionError = customMeetingURLValidationMessage
                return
            }
            guard app.completeOnboarding() else {
                completionError = "Select at least one calendar from the live inventory."
                return
            }
            step = .success
        case .authorization, .success:
            break
        }
    }

    public func back() {
        authorizationError = nil
        completionError = nil
        showsCalendarPrivacySettings = false
        switch step {
        case .calendarSource:
            step = .welcome
        case .authorization:
            cancelAuthorization()
            step = .calendarSource
        case .calendarSelection:
            step = .calendarSource
        case .essentials:
            step = .calendarSelection
        case .welcome, .success:
            break
        }
    }

    public func quickConnectMacOSCalendar() async {
        selectProvider(.macOSEventKit)
        step = .authorization
        await authorize()
    }

    public func selectAllCalendars() {
        let allIDs = Set(calendars.map(\.id))
        selectedCalendarIDs = allIDs
        Task { await app.setCalendarsSelected(allIDs) }
    }

    public func deselectAllCalendars() {
        selectedCalendarIDs = []
        Task { await app.setCalendarsSelected([]) }
    }

    private static func defaultPreselectedCalendarIDs(from calendars: [CalendarModel]) -> Set<String> {
        let excludedTerms = ["birthday", "birthdays", "holiday", "holidays", "siri suggestions"]
        let filtered = calendars.filter { calendar in
            let lowered = calendar.title.lowercased()
            return !excludedTerms.contains(where: { lowered.contains($0) })
        }
        let chosen = filtered.isEmpty ? calendars : filtered
        return Set(chosen.map(\.id))
    }

    public func authorize() async {
        authTask?.cancel()
        authGeneration &+= 1
        let generation = authGeneration
        let previousProvider = committedProvider
        guard let provider = attemptedProvider ?? selectedProvider else {
            await restoreProvider(previousProvider)
            authorizationError = "Choose a calendar source first."
            isAuthorizing = false
            return
        }
        if let reason = providerUnavailableReason(provider) {
            await restoreProvider(previousProvider)
            authorizationError = reason
            isAuthorizing = false
            return
        }

        // Keep the attempted choice separate from rollback so Retry uses the same source.
        selectedProvider = provider
        attemptedProvider = provider
        isAuthorizing = true
        authorizationError = nil
        showsCalendarPrivacySettings = false
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            return await self.performAuthorization(
                provider: provider,
                previousProvider: previousProvider,
                generation: generation
            )
        }
        authTask = task
        let needsRestore = await task.value
        if generation == authGeneration {
            if needsRestore {
                // Restore outside the cancelled child task so cancellation does not
                // cancel the provider switch needed to undo it.
                await restoreProvider(previousProvider)
                authorizationError = "Authorization was cancelled. Try again."
            }
            isAuthorizing = false
            authTask = nil
        }
    }

    private func performAuthorization(
        provider: EventStoreProvider,
        previousProvider: EventStoreProvider,
        generation: UInt64
    ) async -> Bool {
        guard generation == authGeneration else { return false }
        guard !Task.isCancelled else { return true }
        let result = await app.authorizeCalendarProvider(provider)
        guard generation == authGeneration else { return false }
        if Task.isCancelled || result == .cancelled { return true }
        switch result {
        case .success:
            selectedProvider = provider
            let liveIDs = Set(app.calendars.map(\.id))
            var selected = Set(app.selectedCalendarIDs).intersection(liveIDs)
            if selected.isEmpty && !app.calendars.isEmpty {
                selected = Self.defaultPreselectedCalendarIDs(from: app.calendars)
                await app.setCalendarsSelected(selected)
                guard generation == authGeneration else { return false }
                if Task.isCancelled { return true }
            }
            selectedCalendarIDs = selected
            step = .calendarSelection
            return false
        case .failure(let message):
            await restoreProvider(previousProvider)
            authorizationError = message
            if provider == .macOSEventKit {
                let permission = await app.calendarPermissionState()
                showsCalendarPrivacySettings = permission == .denied || permission == .restricted
            }
            return false
        case .cancelled:
            return true
        }
    }

    private func restoreProvider(_ provider: EventStoreProvider) async {
        selectedProvider = provider
        app.settings.set(provider, for: .eventStoreProvider)
        let identifier = CalendarProviderID(rawValue: provider.rawValue)
        if app.calendarCoordinator.activeProvider != identifier {
            _ = await app.changeCalendarProvider(provider)
        }
    }

    private func cancelAuthorization() {
        let cancelledTask = authTask
        authGeneration &+= 1
        let generation = authGeneration
        cancelledTask?.cancel()
        authTask = nil
        let previousProvider = committedProvider
        selectedProvider = previousProvider
        attemptedProvider = nil
        isAuthorizing = false
        Task { [weak self] in
            guard let self, self.authGeneration == generation else { return }
            // Restore now, then repeat after the cancelled provider exits. The
            // generation check prevents an older rollback winning a newer attempt.
            await self.restoreProvider(previousProvider)
            if let cancelledTask { _ = await cancelledTask.value }
            guard self.authGeneration == generation else { return }
            await self.restoreProvider(previousProvider)
        }
    }

    public func chooseDifferentSource() {
        cancelAuthorization()
        authorizationError = nil
        showsCalendarPrivacySettings = false
        step = .calendarSource
    }

    public func openCalendarPrivacySettings() {
        openExternal("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
    }

    public func requestNotificationPermission() async {
        guard !notificationPermissionRequested else { return }
        notificationPermissionRequested = true
        if let notificationPermissionHandler {
            await notificationPermissionHandler()
        } else {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .badge, .sound]
            )
        }
    }

    public func toggleCalendar(_ id: String, selected: Bool) {
        if selected { selectedCalendarIDs.insert(id) }
        else { selectedCalendarIDs.remove(id) }
        Task { await app.setCalendarSelected(id, selected: selected) }
    }

    public func selectCreateMeetingService(_ service: CreateMeetingServices) {
        userCustomizedCreateMeetingService = true
        suggestedServiceReason = nil
        createMeetingService = service
        app.settings.set(service, for: .createMeetingService)
        completionError = nil
    }

    public func updateCreateMeetingCustomURL(_ value: String) {
        createMeetingCustomURL = value
        if let url = CustomMeetingURLValidator.validate(value) {
            app.settings.set(url.absoluteString, for: .createMeetingServiceUrl)
            completionError = nil
        }
    }

    public func applySuggestedCreateMeetingServiceIfNeeded() {
        guard !userCustomizedCreateMeetingService else { return }
        let selectedCalendars = calendars.filter { selectedCalendarIDs.contains($0.id) }
        let selectedEvents = app.rawEvents.filter { selectedCalendarIDs.contains($0.calendar.id) }
        guard let suggestion = Self.suggestedCreateMeetingService(
            events: selectedEvents.isEmpty ? app.rawEvents : selectedEvents,
            selectedCalendars: selectedCalendars,
            provider: selectedProvider
        ) else {
            suggestedServiceReason = nil
            return
        }
        createMeetingService = suggestion.service
        suggestedServiceReason = suggestion.reason
        app.settings.set(suggestion.service, for: .createMeetingService)
    }

    public static func suggestedCreateMeetingService(
        events: [EventModel],
        selectedCalendars: [CalendarModel],
        provider: EventStoreProvider?
    ) -> (service: CreateMeetingServices, reason: String)? {
        var counts: [CreateMeetingServices: Int] = [:]
        for event in events {
            switch event.meetingLink?.service {
            case .googleMeet:
                counts[.googleMeet, default: 0] += 1
            case .zoom:
                counts[.zoom, default: 0] += 1
            case .microsoftTeams:
                counts[.microsoftTeams, default: 0] += 1
            default:
                break
            }
        }
        let priority: [CreateMeetingServices] = [.googleMeet, .zoom, .microsoftTeams]
        if let top = priority
            .filter({ (counts[$0] ?? 0) > 0 })
            .max(by: { lhs, rhs in
                let lc = counts[lhs] ?? 0
                let rc = counts[rhs] ?? 0
                if lc != rc { return lc < rc }
                return (priority.firstIndex(of: lhs) ?? 0) > (priority.firstIndex(of: rhs) ?? 0)
            }) {
            return (top, "Matched from your upcoming \(top.displayName) events")
        }

        if provider == .googleCalendar {
            return (.googleMeet, "Matched from your connected Google Calendar")
        }
        let calendarHints = selectedCalendars
            .flatMap { [$0.source.lowercased(), $0.title.lowercased()] }
        if calendarHints.contains(where: { $0.contains("google") || $0.contains("gmail") }) {
            return (.googleMeet, "Matched from your connected Google Calendar")
        }
        if calendarHints.contains(where: {
            $0.contains("exchange") || $0.contains("office 365") || $0.contains("microsoft") || $0.contains("outlook")
        }) {
            return (.microsoftTeams, "Matched from your connected Microsoft calendar")
        }
        return nil
    }
}

@MainActor
struct OnboardingView: View {
    @ObservedObject var flow: OnboardingFlowModel
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            progressHeader
            content
            Spacer(minLength: 0)
            footer
        }
        .padding(24)
        .frame(minWidth: 500, minHeight: 420)
    }

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(OnboardingProgressStage.allCases, id: \.self) { stage in
                    let stages = OnboardingProgressStage.allCases
                    let currentIndex = stages.firstIndex(of: currentStage) ?? 0
                    let completed = flow.step == .success
                        || (stages.firstIndex(of: stage) ?? stages.count) < currentIndex
                    VStack(alignment: .leading, spacing: 4) {
                        Image(systemName: completed
                            ? "checkmark.circle.fill"
                            : (stage == currentStage ? "circle.fill" : "circle"))
                            .font(.system(size: 9))
                            .foregroundStyle(completed || stage == currentStage ? Color.accentColor : Color.secondary)
                        Text(stage.rawValue).font(.caption2)
                    }
                    if stage != OnboardingProgressStage.allCases.last {
                        Rectangle().fill(Color.secondary.opacity(0.35)).frame(height: 1)
                    }
                }
            }
            Text(title(for: flow.step)).font(.title2.bold())
        }
    }

    private var currentStage: OnboardingProgressStage {
        switch flow.step {
        case .welcome: return .welcome
        case .calendarSource, .authorization: return .sourceAuthorization
        case .calendarSelection: return .calendarSelection
        case .essentials, .success: return .essentials
        }
    }

    @ViewBuilder
    private var content: some View {
        switch flow.step {
        case .welcome:
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 52, height: 52)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your next meeting, without the clutter.")
                            .font(.headline)
                        Text("Connect your calendar to see upcoming meetings in your notch or menu bar, and join calls in one click. Stays quiet when your schedule is clear.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if flow.app.isCalendarProviderAvailable(.googleCalendar) {
                    Button("Use Google Calendar directly instead…") {
                        flow.selectProvider(.googleCalendar)
                        flow.advance()
                    }
                    .buttonStyle(.link)
                } else {
                    Text("Tip: iCloud, Google, and Exchange calendars already added in System Settings → Internet Accounts work automatically with macOS Calendar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = flow.authorizationError {
                    Text(error).foregroundStyle(.red)
                }
            }
        case .calendarSource:
            VStack(alignment: .leading, spacing: 10) {
                ForEach(EventStoreProvider.allCases, id: \.self) { provider in
                    providerCard(for: provider)
                }
                if let error = flow.authorizationError {
                    Text(error).foregroundStyle(.red)
                }
            }
        case .authorization:
            VStack(alignment: .leading, spacing: 12) {
                Text("Horizon Lens only reads your calendar list and upcoming meeting times. You can cancel or switch sources anytime.")
                if let error = flow.authorizationError {
                    Text(error).foregroundStyle(.red)
                    HStack {
                        if flow.showsCalendarPrivacySettings {
                            Button("Open Privacy & Security…") { flow.openCalendarPrivacySettings() }
                            Button("Check Again") { Task { await flow.authorize() } }
                                .buttonStyle(.borderedProminent)
                                .disabled(flow.isAuthorizing)
                        } else {
                            Button("Retry") { Task { await flow.authorize() } }
                                .buttonStyle(.borderedProminent)
                                .disabled(flow.isAuthorizing)
                        }
                        Button("Choose different source") { flow.chooseDifferentSource() }
                    }
                } else {
                    Button("Authorize \(flow.selectedProvider?.displayName ?? "Calendar")") {
                        Task { await flow.authorize() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(flow.isAuthorizing)
                }
            }
        case .calendarSelection:
            CalendarSelectionContent(flow: flow)
        case .essentials:
            EssentialsContent(flow: flow)
        case .success:
            VStack(alignment: .leading, spacing: 12) {
                Text("Horizon Lens is ready.")
                Text("Your calendar selection and essentials have been saved.")
                    .foregroundStyle(.secondary)
            }
        }
        if let error = flow.completionError {
            Text(error).foregroundStyle(.red)
        }
    }

    private func providerCard(for provider: EventStoreProvider) -> some View {
        let unavailableReason = flow.providerUnavailableReason(provider)
        let selected = flow.selectedProvider == provider
        return Button {
            flow.selectProvider(provider)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    Text(provider.displayName)
                    Spacer()
                }
                if let unavailableReason {
                    Text(unavailableReason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .disabled(unavailableReason != nil)
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(selected ? 0.08 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private var footer: some View {
        HStack {
            if flow.step != .welcome && flow.step != .success {
                Button("Back") { flow.back() }
            }
            Spacer()
            if flow.step == .welcome {
                Button(flow.isAuthorizing ? "Connecting…" : "Connect macOS Calendar") {
                    Task { await flow.quickConnectMacOSCalendar() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(flow.isAuthorizing)
                .keyboardShortcut(.defaultAction)
            } else if flow.step == .success {
                Button("Done", role: .cancel) { onDone() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else if flow.step == .authorization {
                EmptyView()
            } else {
                Button(flow.step == .essentials ? "Start Using HorizonLens" : "Continue") {
                    let wasEssentials = flow.step == .essentials
                    flow.advance()
                    if wasEssentials && flow.step == .success {
                        flow.app.retryFromUI()
                        onDone()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!flow.canContinue)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func title(for step: OnboardingStep) -> String {
        switch step {
        case .welcome: return "Welcome to Horizon Lens"
        case .calendarSource: return "Choose a Calendar Source"
        case .authorization: return "Authorize Calendar Access"
        case .calendarSelection: return "Select Calendars"
        case .essentials: return "Essentials"
        case .success: return "You’re Ready"
        }
    }
}

@MainActor
private struct CalendarSelectionContent: View {
    @ObservedObject var flow: OnboardingFlowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !flow.calendars.isEmpty {
                HStack {
                    Text("\(flow.selectedCalendarIDs.count) of \(flow.calendars.count) selected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Select All") { flow.selectAllCalendars() }
                        .buttonStyle(.link)
                        .font(.caption)
                    Button("Deselect All") { flow.deselectAllCalendars() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sources, id: \.self) { source in
                        Section(header: Text(source).font(.caption).foregroundStyle(.secondary)) {
                            ForEach(flow.calendars.filter { $0.source == source }, id: \.id) { calendar in
                                Toggle(isOn: Binding(
                                    get: { flow.selectedCalendarIDs.contains(calendar.id) },
                                    set: { flow.toggleCalendar(calendar.id, selected: $0) }
                                )) {
                                    HStack {
                                        Circle()
                                            .fill(Color(
                                                red: calendar.color.red,
                                                green: calendar.color.green,
                                                blue: calendar.color.blue,
                                                opacity: calendar.color.alpha
                                            ))
                                            .frame(width: 10, height: 10)
                                        Text(calendar.title)
                                    }
                                }
                            }
                        }
                    }
                    if flow.calendars.isEmpty {
                        Text("No calendars are available yet. Choose a different source or retry authorization.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var sources: [String] {
        Dictionary(grouping: flow.calendars, by: \.source).keys.sorted()
    }
}

@MainActor
private struct EssentialsContent: View {
    @ObservedObject var flow: OnboardingFlowModel

    var body: some View {
        if #available(macOS 13.0, *) {
            groupedForm
        } else {
            form
        }
    }

    @available(macOS 13.0, *)
    private var groupedForm: some View {
        form.formStyle(.grouped)
    }

    private var form: some View {
        Form {
            Section("Quick Meetings") {
                Picker("New Meeting (+) opens", selection: Binding(
                    get: { flow.createMeetingService },
                    set: { flow.selectCreateMeetingService($0) }
                )) {
                    ForEach(CreateMeetingServices.allCases, id: \.self) { service in
                        Text(service.displayName).tag(service)
                    }
                }
                if flow.createMeetingService == .customURL {
                    TextField("Custom meeting URL", text: Binding(
                        get: { flow.createMeetingCustomURL },
                        set: { flow.updateCreateMeetingCustomURL($0) }
                    ))
                    if let message = flow.customMeetingURLValidationMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Text(quickMeetingCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                BrowserPicker(
                    title: "Default meeting browser",
                    options: browserOptions(for: flow.app, current: flow.app.settings.value(for: .defaultBrowser)),
                    selection: settingsBinding(flow.app, .defaultBrowser)
                )
            }
            Section("Display & Startup") {
                LoginItemToggle(store: flow.app.settings)
                Toggle("Show floating pill on external displays", isOn: settingsBinding(flow.app, .showFloatingPillOnNotchlessDisplays))
                Text("Notched MacBooks blend into the camera bezel. External displays stay in your menu bar and open the Island when clicked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Reminders & Shortcuts") {
                Toggle("Start reminder", isOn: settingsBinding(flow.app, .joinEventNotification))
                Picker("Start reminder timing", selection: settingsBinding(flow.app, .joinEventNotificationTime)) {
                    ForEach(TimeBeforeEvent.allCases, id: \.self) { timing in
                        Text(timing.displayName).tag(timing)
                    }
                }
                HStack {
                    Text("Join Nearest Meeting shortcut")
                    Spacer()
                    ShortcutRecorderField(action: .joinEvent, manager: flow.hotkeys)
                        .frame(width: 190)
                }
                Text("You can adjust notification permissions and per-service browsers anytime in Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task { await flow.requestNotificationPermission() }
    }

    private var quickMeetingCaption: String {
        if let reason = flow.suggestedServiceReason {
            return "\(reason). Used when you click + in the Island — change anytime in Settings."
        }
        if flow.createMeetingService == .ask {
            return "No default set — HorizonLens will ask which service to open when you click +. Pick one above or change anytime in Settings."
        }
        return "Used when you click + in the Island or choose New Meeting — change anytime in Settings."
    }
}
