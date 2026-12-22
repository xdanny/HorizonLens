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
    public var onAuthorizationFinished: (() -> Void)?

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
            return !isAuthorizing
        case .essentials:
            return customMeetingURLValidationMessage == nil
        case .calendarSource:
            guard let selectedProvider else { return false }
            return app.isCalendarProviderAvailable(selectedProvider) && !isAuthorizing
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
            app.applyCalendarsSelectedSynchronously(selectedCalendarIDs)
            step = .essentials
        case .essentials:
            guard customMeetingURLValidationMessage == nil else {
                completionError = customMeetingURLValidationMessage
                return
            }
            app.applyCalendarsSelectedSynchronously(selectedCalendarIDs)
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
            step = .welcome
        case .calendarSelection:
            step = .welcome
        case .essentials:
            step = .calendarSelection
        case .welcome, .success:
            break
        }
    }

    public func quickConnectMacOSCalendar() async {
        selectProvider(.macOSEventKit)
        await authorize()
    }

    public func connectSelectedProvider() async {
        guard let selectedProvider, app.isCalendarProviderAvailable(selectedProvider) else {
            authorizationError = selectedProvider.flatMap(providerUnavailableReason)
                ?? "Choose an available calendar source."
            return
        }
        await authorize()
    }

    public func selectAllCalendars() {
        let allIDs = Set(calendars.map(\.id))
        selectedCalendarIDs = allIDs
        app.applyCalendarsSelectedSynchronously(allIDs)
        Task { await app.setCalendarsSelected(allIDs) }
    }

    public func deselectAllCalendars() {
        selectedCalendarIDs = []
        app.applyCalendarsSelectedSynchronously([])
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
            onAuthorizationFinished?()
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
            if app.calendars.isEmpty {
                await app.refresh()
                guard generation == authGeneration else { return false }
                if Task.isCancelled { return true }
            }
            let liveIDs = Set(app.calendars.map(\.id))
            var selected = Set(app.selectedCalendarIDs).intersection(liveIDs)
            if selected.isEmpty && !app.calendars.isEmpty {
                selected = Self.defaultPreselectedCalendarIDs(from: app.calendars)
                app.applyCalendarsSelectedSynchronously(selected)
                await app.setCalendarsSelected(selected)
                guard generation == authGeneration else { return false }
                if Task.isCancelled { return true }
            } else {
                app.applyCalendarsSelectedSynchronously(selected)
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
            step = .authorization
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
        app.applyCalendarsSelectedSynchronously(selectedCalendarIDs)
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

// MARK: - Tahoe Liquid Glass Onboarding View

@MainActor
struct OnboardingView: View {
    @ObservedObject var flow: OnboardingFlowModel
    let onDone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            OnboardingBackdrop()
            VStack(spacing: 0) {
                stepBar
                    .padding(.top, 18)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 16)

                Group {
                    switch flow.step {
                    case .welcome:
                        welcomeStep
                    case .calendarSource:
                        calendarSourceStep
                    case .authorization:
                        authorizationStep
                    case .calendarSelection:
                        CalendarSelectionContent(flow: flow)
                    case .essentials:
                        EssentialsContent(flow: flow)
                    case .success:
                        successStep
                    }
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.opacity)

                if let error = flow.completionError {
                    Text(error)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 28)
                        .padding(.bottom, 8)
                }

                Divider()
                    .opacity(0.45)

                footer
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
            }
        }
        .frame(minWidth: 500, minHeight: 480)
        .animation(reduceMotion ? .linear(duration: 0.12) : .easeInOut(duration: 0.22), value: flow.step)
    }

    private var activeSegmentIndex: Int {
        switch flow.step {
        case .welcome, .calendarSource, .authorization: return 0
        case .calendarSelection: return 1
        case .essentials, .success: return 2
        }
    }

    private var stepBar: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(index <= activeSegmentIndex ? Color.accentColor : Color.primary.opacity(0.12))
                    .frame(height: 3.5)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Step 1 — Welcome

    private var welcomeStep: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 4)
            VStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 72, height: 72)
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    .accessibilityHidden(true)

                VStack(spacing: 5) {
                    Text("HorizonLens")
                        .font(.system(size: 25, weight: .bold))
                        .tracking(-0.5)
                    Text("Your next meeting, floating quietly on Liquid Glass.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            OnboardingGlassCard {
                VStack(spacing: 12) {
                    featureRow(
                        icon: "macbook",
                        title: "Notch & Menu Bar",
                        detail: "Blends into MacBook notches; pops from the menu bar on external displays."
                    )
                    Divider().opacity(0.35)
                    featureRow(
                        icon: "video.fill",
                        title: "One-Click Join",
                        detail: "Detects Google Meet, Zoom, Teams, Webex, FaceTime, Slack, and more."
                    )
                    Divider().opacity(0.35)
                    featureRow(
                        icon: "lock.shield.fill",
                        title: "Private on Your Mac",
                        detail: "Reads only your calendar list and upcoming meeting times locally."
                    )
                }
            }

            if flow.app.isCalendarProviderAvailable(.googleCalendar) {
                Button("Or sign in with Google Calendar directly…") {
                    flow.selectProvider(.googleCalendar)
                    Task { await flow.connectSelectedProvider() }
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
                .disabled(flow.isAuthorizing)
            } else {
                Text("iCloud, Google, and Exchange accounts in macOS Calendar work automatically.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let error = flow.authorizationError {
                Text(error)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 4)
        }
    }

    private func featureRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Calendar Source Picker (Secondary Path)

    private var calendarSourceStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                title: "Choose a Calendar Source",
                subtitle: "Pick where HorizonLens should read your upcoming meetings."
            )
            VStack(spacing: 10) {
                ForEach(EventStoreProvider.allCases, id: \.self) { provider in
                    providerCard(for: provider)
                }
            }
            if let error = flow.authorizationError {
                Text(error)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.red)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Authorization / Recovery Step

    private var authorizationStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            stepHeader(
                title: "Allow Calendar Access",
                subtitle: "HorizonLens only reads your calendar list and upcoming meeting times on this Mac."
            )
            OnboardingGlassCard {
                VStack(alignment: .leading, spacing: 14) {
                    if flow.isAuthorizing {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Waiting for \(flow.selectedProvider?.displayName ?? "Calendar") permission…")
                                .font(.system(size: 13, weight: .medium))
                        }
                    } else if let error = flow.authorizationError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.orange)
                        HStack(spacing: 8) {
                            if flow.showsCalendarPrivacySettings {
                                Button("Open Privacy & Security…") { flow.openCalendarPrivacySettings() }
                                    .buttonStyle(.bordered)
                                Button("Check Again") { Task { await flow.authorize() } }
                                    .buttonStyle(.borderedProminent)
                            } else {
                                Button("Try Again") { Task { await flow.authorize() } }
                                    .buttonStyle(.borderedProminent)
                            }
                            if flow.app.isCalendarProviderAvailable(.googleCalendar) {
                                Button("Switch Source") { flow.chooseDifferentSource() }
                                    .buttonStyle(.bordered)
                            }
                        }
                    } else {
                        Button("Authorize \(flow.selectedProvider?.displayName ?? "Calendar")") {
                            Task { await flow.authorize() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Success Step

    private var successStep: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 20)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 46))
                .foregroundStyle(.green)
            Text("HorizonLens Is Ready")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.4)
            Text("Your calendars and preferences are saved. Open Settings anytime with ⌘,.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer(minLength: 20)
        }
    }

    private func providerCard(for provider: EventStoreProvider) -> some View {
        let unavailableReason = flow.providerUnavailableReason(provider)
        let selected = flow.selectedProvider == provider
        return Button {
            flow.selectProvider(provider)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                    if let unavailableReason {
                        Text(unavailableReason)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(14)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .disabled(unavailableReason != nil)
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if flow.step != .welcome && flow.step != .success {
                Button("Back") { flow.back() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
            Spacer()
            switch flow.step {
            case .welcome:
                Button {
                    Task { await flow.quickConnectMacOSCalendar() }
                } label: {
                    HStack(spacing: 8) {
                        if flow.isAuthorizing {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(flow.isAuthorizing ? "Connecting…" : "Connect macOS Calendar")
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(flow.isAuthorizing)
                .keyboardShortcut(.defaultAction)

            case .calendarSource:
                Button {
                    Task { await flow.connectSelectedProvider() }
                } label: {
                    HStack(spacing: 8) {
                        if flow.isAuthorizing {
                            ProgressView().controlSize(.small)
                        }
                        Text(flow.isAuthorizing ? "Connecting…" : "Connect")
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!flow.canContinue)
                .keyboardShortcut(.defaultAction)

            case .authorization:
                EmptyView()

            case .calendarSelection:
                Button {
                    flow.advance()
                } label: {
                    Text("Continue")
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!flow.canContinue)
                .keyboardShortcut(.defaultAction)

            case .essentials:
                Button {
                    flow.advance()
                    if flow.step == .success {
                        flow.app.retryFromUI()
                        onDone()
                        flow.app.expandIsland(source: .explicit)
                    }
                } label: {
                    Text("Finish Setup")
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!flow.canContinue)
                .keyboardShortcut(.defaultAction)

            case .success:
                Button("Done", role: .cancel) { onDone() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: - Step 2 — Calendar Selection

@MainActor
private struct CalendarSelectionContent: View {
    @ObservedObject var flow: OnboardingFlowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom) {
                stepHeader(
                    title: "Choose Your Calendars",
                    subtitle: "Work and personal calendars are pre-selected; holidays and birthdays are skipped."
                )
                Spacer(minLength: 8)
            }

            if !flow.calendars.isEmpty {
                HStack(spacing: 8) {
                    Text("\(flow.selectedCalendarIDs.count) of \(flow.calendars.count) selected")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Select All") { flow.selectAllCalendars() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text("·").foregroundStyle(.tertiary)
                    Button("Clear") { flow.deselectAllCalendars() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            if flow.calendars.isEmpty {
                OnboardingGlassCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("No calendars found yet.")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("If you just granted Calendar access, refresh once or verify accounts in Apple Calendar.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Button("Reload Calendars") {
                            Task { await flow.authorize() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(sources, id: \.self) { source in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(source.uppercased())
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .tracking(0.5)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 4)

                                OnboardingGlassCard(padding: 6) {
                                    VStack(spacing: 2) {
                                        let groupCalendars = flow.calendars.filter { $0.source == source }
                                        ForEach(Array(groupCalendars.enumerated()), id: \.element.id) { index, calendar in
                                            calendarRow(calendar)
                                            if index < groupCalendars.count - 1 {
                                                Divider().opacity(0.28).padding(.leading, 34)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private func calendarRow(_ calendar: CalendarModel) -> some View {
        let selected = flow.selectedCalendarIDs.contains(calendar.id)
        return Button {
            flow.toggleCalendar(calendar.id, selected: !selected)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color(
                        red: calendar.color.red,
                        green: calendar.color.green,
                        blue: calendar.color.blue,
                        opacity: calendar.color.alpha
                    ))
                    .frame(width: 9, height: 9)
                Text(calendar.title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.55))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var sources: [String] {
        Dictionary(grouping: flow.calendars, by: \.source).keys.sorted()
    }
}

// MARK: - Step 3 — Essentials

@MainActor
private struct EssentialsContent: View {
    @ObservedObject var flow: OnboardingFlowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepHeader(
                title: "Make It Yours",
                subtitle: "Quick defaults for new meetings, display style, and reminders. Change anytime in Settings (⌘,)."
            )

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 12) {
                    // Card 1: Quick Meetings
                    OnboardingGlassCard {
                        VStack(alignment: .leading, spacing: 11) {
                            HStack {
                                Label("New Meeting (+) opens", systemImage: "plus.circle.fill")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { flow.createMeetingService },
                                    set: { flow.selectCreateMeetingService($0) }
                                )) {
                                    ForEach(CreateMeetingServices.allCases, id: \.self) { service in
                                        Text(service.displayName).tag(service)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 170)
                            }

                            if flow.createMeetingService == .customURL {
                                TextField("https://meet.example.com/room", text: Binding(
                                    get: { flow.createMeetingCustomURL },
                                    set: { flow.updateCreateMeetingCustomURL($0) }
                                ))
                                .textFieldStyle(.roundedBorder)
                                if let message = flow.customMeetingURLValidationMessage {
                                    Text(message)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.red)
                                }
                            }

                            if let reason = flow.suggestedServiceReason {
                                Label(reason, systemImage: "sparkles")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                            } else if flow.createMeetingService == .ask {
                                Text("HorizonLens will ask which service to open whenever you click +.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }

                            Divider().opacity(0.35)

                            HStack {
                                Label("Open links in", systemImage: "safari.fill")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                BrowserPicker(
                                    title: "",
                                    options: browserOptions(for: flow.app, current: flow.app.settings.value(for: .defaultBrowser)),
                                    selection: settingsBinding(flow.app, .defaultBrowser)
                                )
                                .labelsHidden()
                                .frame(width: 170)
                            }
                        }
                    }

                    // Card 2: Display, Reminders & Startup
                    OnboardingGlassCard {
                        VStack(alignment: .leading, spacing: 11) {
                            HStack {
                                Label("Start reminder", systemImage: "bell.badge.fill")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                if flow.app.settings.value(for: .joinEventNotification) {
                                    Picker("", selection: settingsBinding(flow.app, .joinEventNotificationTime)) {
                                        ForEach(TimeBeforeEvent.allCases, id: \.self) { timing in
                                            Text(timing.displayName).tag(timing)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 140)
                                }
                                Toggle("", isOn: settingsBinding(flow.app, .joinEventNotification))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }

                            Divider().opacity(0.35)

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label("Floating pill on external displays", systemImage: "macwindow")
                                        .font(.system(size: 13, weight: .medium))
                                    Text("Off keeps external monitors clean in the menu bar.")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .padding(.leading, 22)
                                }
                                Spacer()
                                Toggle("", isOn: settingsBinding(flow.app, .showFloatingPillOnNotchlessDisplays))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }

                            Divider().opacity(0.35)

                            HStack {
                                Label("Launch at Login", systemImage: "power")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                LoginItemToggle(store: flow.app.settings)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }

                            Divider().opacity(0.35)

                            HStack {
                                Label("Join Nearest shortcut", systemImage: "keyboard")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                ShortcutRecorderField(action: .joinEvent, manager: flow.hotkeys)
                                    .frame(width: 170)
                            }
                        }
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .task { await flow.requestNotificationPermission() }
    }
}

// MARK: - Shared Glass Primitives

@ViewBuilder
private func stepHeader(title: String, subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title)
            .font(.system(size: 21, weight: .bold))
            .tracking(-0.4)
        Text(subtitle)
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct OnboardingGlassCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.09), lineWidth: 1)
            )
    }
}

private struct OnboardingBackdrop: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.07),
                    Color.clear,
                    Color.primary.opacity(0.02)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .ignoresSafeArea()
    }
}
