import Combine
import Foundation
import AppKit
import UserNotifications
import HorizonLensCore
import HorizonLensProviders
import HorizonLensServices

/// Main-actor application state and the single entry point for Island and status-item actions.
/// Calendar and notification work is deliberately asynchronous; redraws never fetch calendars.
@MainActor
public final class AppController: ObservableObject, LifecycleEventHandling, AlertPresenting {
    @Published public private(set) var rawEvents: [EventModel] = []
    @Published public private(set) var calendars: [CalendarModel] = []
    @Published public private(set) var providerHealth = ProviderHealth()
    @Published public private(set) var selectedCalendarIDs: [String] = []
    @Published public private(set) var calendarState = CalendarCoordinatorState.idle
    @Published public private(set) var islandState: IslandState = .collapsed
    @Published public private(set) var focusedEventID: String?
    @Published public private(set) var alertEventID: String?
    @Published public private(set) var alertKind: NotificationKind = .start
    @Published public private(set) var islandActivationSource: IslandActivationSource = .explicit
    @Published public private(set) var now: Date
    @Published public private(set) var demoMode = false

    public let calendarCoordinator: CalendarCoordinator
    public let settings: any SettingsStore
    public let opener: SystemMeetingOpener
    public let notificationScheduler: NotificationScheduler
    public let snoozeService: SnoozeService
    public let dismissalStore: DismissalStore
    public let messageCenter: any AppMessageCenter

    public private(set) var lifecycleObserver: LifecycleObserver?
    public var changeHandler: (() -> Void)?
    public var openSettingsHandler: (() -> Void)?
    public var openMenuHandler: (() -> Void)?
    public var chooseNewMeetingServiceHandler: (() -> Void)?
    public var clockChangeHandler: (() -> Void)?

    private let clock: any Clock
    private let calendar: Calendar
    private let interactiveProviders: [CalendarProviderID: any InteractiveCalendarProvider]
    private let eventKitProvider: EventKitCalendarProvider?
    private var ownedTasks: [UUID: Task<Void, Never>] = [:]
    private var changeObservers: [ObjectIdentifier: () -> Void] = [:]
    private var hasManualFocus = false
    private var lastAgendaClick: (id: String, date: Date)?
    private var settingsObservationTask: Task<Void, Never>?
    private var settingsReconcileTask: Task<Void, Never>?
    private var settingsReconcileGeneration: UInt64 = 0
    private var hasConfirmedCalendarSnapshot = false
    private var stopped = false

    public init(
        calendarCoordinator: CalendarCoordinator,
        settings: any SettingsStore,
        opener: SystemMeetingOpener,
        notificationScheduler: NotificationScheduler,
        snoozeService: SnoozeService,
        dismissalStore: DismissalStore? = nil,
        messageCenter: (any AppMessageCenter)? = nil,
        interactiveProviders: [CalendarProviderID: any InteractiveCalendarProvider] = [:],
        eventKitProvider: EventKitCalendarProvider? = nil,
        clock: any Clock = LiveClock(),
        calendar: Calendar = .current
    ) {
        self.calendarCoordinator = calendarCoordinator
        self.settings = settings
        self.opener = opener
        self.notificationScheduler = notificationScheduler
        self.snoozeService = snoozeService
        self.dismissalStore = dismissalStore ?? DismissalStore(store: settings)
        self.messageCenter = messageCenter ?? SystemAppMessageCenter()
        self.interactiveProviders = interactiveProviders
        self.eventKitProvider = eventKitProvider
        self.clock = clock
        self.calendar = calendar
        self.now = clock.now
        syncSnapshot()
    }

    public func attachLifecycle(_ observer: LifecycleObserver) {
        lifecycleObserver = observer
    }

    public func addChangeObserver(_ observer: AnyObject, handler: @escaping () -> Void) {
        changeObservers[ObjectIdentifier(observer)] = handler
    }

    public func removeChangeObserver(_ observer: AnyObject) {
        changeObservers.removeValue(forKey: ObjectIdentifier(observer))
    }

    /// Called once by the composition root after the status item and windows exist.
    public func start() async {
        stopped = false
        syncSnapshot()
        startSettingsObservation()
        guard !demoMode else {
            notifyChange()
            return
        }
        await refresh()
    }

    /// A calendar refresh also reconciles reminders. This is never called by a minute tick.
    public func refresh() async {
        guard !stopped else { return }
        now = clock.now
        if demoMode {
            loadDemoMeetings()
            return
        }
        calendarCoordinator.updateDateRange(calendarDateRange)
        await eventKitProvider?.refreshSources()
        await calendarCoordinator.requestRefresh()
        syncSnapshot()
        dismissalStore.reconcile(events: rawEvents, now: now)
        await reconcileNotifications()
        notifyChange()
    }

    /// Time-only redraw used by the minute boundary and the live alert countdown.
    public func redraw() {
        guard !stopped else { return }
        now = clock.now
        syncSnapshot()
        reconcileActiveAlert()
        notifyChange()
    }

    public func reconcileNotifications() async {
        guard !stopped, !demoMode else { return }
        let liveNow = clock.now
        now = liveNow
        await notificationScheduler.reconcile(
            events: rawEvents,
            settings: notificationPlanningSettings,
            now: liveNow
        )
        notificationScheduler.updateEvents(rawEvents)
        let authoritativeInventory = hasConfirmedCalendarSnapshot && !providerHealth.isStale
        await snoozeService.rewritePendingTitles(
            events: rawEvents,
            authoritativeInventory: authoritativeInventory,
            now: liveNow
        ) { event in
            self.notificationTitle(for: event)
        }
    }

    public func toggleIsland() {
        if islandState == .collapsed || islandState == .expanded {
            if islandState == .expanded { collapseIsland() } else { expandIsland(source: .explicit) }
        } else {
            collapseIsland()
        }
    }

    public func expandIsland(source: IslandActivationSource = .explicit) {
        alertEventID = nil
        islandActivationSource = source
        if focusedEventID == nil {
            focusedEventID = restingEvent?.id
        }
        islandState = .expanded
        notifyChange()
    }

    public func collapseIsland() {
        islandState = .collapsed
        alertEventID = nil
        focusedEventID = nil
        hasManualFocus = false
        lastAgendaClick = nil
        alertKind = .start
        notifyChange()
    }

    public func presentIncomingAlert(for event: EventModel, kind: NotificationKind = .start) {
        guard event.endDate > clock.now else {
            if alertEventID == event.id { collapseIsland() }
            return
        }
        alertEventID = event.id
        alertKind = kind
        islandActivationSource = .alert
        islandState = .alert
        notifyChange()
    }

    /// Collapses a vanished, dismissed, deselected, or expired alert without persisting
    /// a transient dismissal (FR-103).
    public func reconcileActiveAlert() {
        guard islandState == .alert else { return }
        guard let id = alertEventID,
              let event = rawEvents.first(where: { $0.id == id }),
              event.endDate > clock.now,
              !dismissalStore.contains(eventID: id),
              demoMode || selectedCalendarIDs.contains(event.calendar.id) else {
            collapseIsland()
            return
        }
    }

    /// AlertPresenting bridge used by NotificationScheduler. Scheduled reminders do not
    /// need to know anything about the AppKit panel or its focus policy.
    public func present(event: EventModel) async {
        await present(event: event, kind: .start)
    }

    public func present(event: EventModel, kind: NotificationKind) async {
        presentIncomingAlert(for: event, kind: kind)
    }

    /// Escape is transient: it never writes an event dismissal (FR-103/FR-104).
    public func handleEscape() {
        if islandState == .alert || islandState == .expanded {
            // Escape is transient (FR-103): it never writes dismissedEvents.
            collapseIsland()
        }
    }

    public func selectEvent(_ event: EventModel, resetAgendaClickHistory: Bool = true) {
        if resetAgendaClickHistory { lastAgendaClick = nil }
        hasManualFocus = true
        focusedEventID = event.id
        islandActivationSource = .explicit
        islandState = .expanded
        alertEventID = nil
        notifyChange()
    }

    /// A single global click slot prevents A → B → A from being mistaken for two
    /// consecutive clicks on A. Keyboard and accessibility activation do not use it.
    public func activateAgendaEvent(_ event: EventModel, at date: Date = Date()) {
        if let last = lastAgendaClick, last.id == event.id, date.timeIntervalSince(last.date) < 0.4 {
            lastAgendaClick = nil
            joinFromUI(event)
        } else {
            lastAgendaClick = (event.id, date)
            selectEvent(event, resetAgendaClickHistory: false)
        }
    }

    public func activateAgendaEventFromAccessibility(_ event: EventModel) {
        lastAgendaClick = nil
        joinFromUI(event)
    }

    public func moveFocus(direction: Int) {
        lastAgendaClick = nil
        let events = agendaEvents
        guard !events.isEmpty else { return }
        let currentID = focusedEventID ?? restingEvent?.id
        let currentIndex = events.firstIndex { $0.id == currentID }
        let nextIndex: Int
        if direction > 0 {
            nextIndex = min(events.count - 1, (currentIndex ?? -1) + 1)
        } else {
            nextIndex = max(0, (currentIndex ?? events.count) - 1)
        }
        hasManualFocus = true
        focusedEventID = events[nextIndex].id
        islandActivationSource = .explicit
        islandState = .expanded
        alertEventID = nil
        notifyChange()
    }

    public func joinFocused() async {
        guard let event = focusedEvent else {
            await opener.reportMissingMeeting()
            return
        }
        await join(event)
    }

    public func joinNext() async {
        guard let event = nextEvent else {
            await opener.reportMissingMeeting()
            return
        }
        await join(event)
    }

    public func join(_ event: EventModel) async {
        await joinLiveEvent(eventID: event.id, expected: event)
    }

    private func joinLiveEvent(
        eventID: String,
        expected: EventModel,
        reportMissingLink: Bool = true,
        fromAlert: Bool = false
    ) async {
        guard let live = rawEvents.first(where: {
            $0.id == eventID && $0.endDate > clock.now
        }), live.lastModifiedDate == expected.lastModifiedDate,
           live.meetingLink?.url == expected.meetingLink?.url else {
            if fromAlert, alertEventID == eventID { collapseIsland() }
            return
        }
        guard live.meetingLink != nil else {
            if fromAlert {
                if alertEventID == eventID { collapseIsland() }
            } else if reportMissingLink {
                await opener.reportMissingMeeting()
            }
            return
        }
        _ = await opener.open(event: live, beforeOpen: { [weak self] in
            guard let self else { return false }
            guard let current = self.rawEvents.first(where: { $0.id == eventID }),
                  current.endDate > self.clock.now,
                  current.lastModifiedDate == live.lastModifiedDate,
                  current.meetingLink?.url == live.meetingLink?.url,
                  current.meetingLink != nil else {
                if fromAlert, self.alertEventID == eventID { self.collapseIsland() }
                return false
            }
            return true
        })
    }

    public func copyFocusedLink() async {
        guard let event = focusedEvent, let link = event.meetingLink else {
            await messageCenter.present(.meeting(.missingLink))
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
    }

    public func snoozeFocused() async {
        guard let event = focusedEvent else { return }
        _ = await snoozeService.snooze(
            event: event,
            action: .snooze5Minutes,
            now: clock.now,
            title: displayTitle(for: event)
        )
    }

    public func dismissFocused() async {
        guard let event = focusedEvent else { return }
        dismissalStore.dismiss(event)
        focusedEventID = nil
        notificationScheduler.updateEvents(rawEvents)
        await reconcileNotifications()
        if islandState == .alert {
            islandState = .collapsed
            alertEventID = nil
        }
        syncSnapshot()
        notifyChange()
    }

    public func tooltip(for action: GlobalShortcutAction, base: String) -> String {
        guard let shortcut = GlobalHotkey.decode(
            UserDefaults.standard.object(forKey: action.userDefaultsKey)
        ), shortcut.isBound else { return base }
        return "\(base) (\(shortcut.displayString))"
    }

    public var newMeetingActionTitle: String {
        let service = settings.value(for: .createMeetingService)
        switch service {
        case .ask:
            return "New Meeting…"
        case .customURL:
            return "New Meeting"
        default:
            return "New \(service.displayName)"
        }
    }

    public func newMeeting(service overrideService: CreateMeetingServices? = nil) async {
        let service = overrideService ?? settings.value(for: .createMeetingService)
        if service == .ask {
            if let chooseNewMeetingServiceHandler {
                chooseNewMeetingServiceHandler()
            } else {
                openSettings()
            }
            return
        }
        let customURL = service == .customURL ? settings.value(for: .createMeetingServiceUrl) : nil
        await opener.createMeeting(service: service, customURL: customURL)
    }

    public func newMeetingFromUI(service: CreateMeetingServices, setAsDefault: Bool = false) {
        if setAsDefault && service != .ask {
            settings.set(service, for: .createMeetingService)
            redraw()
        }
        performAsync { [weak self] in await self?.newMeeting(service: service) }
    }

    public func openClipboard() async {
        await opener.openFromClipboard()
    }

    public func openSettings() {
        openSettingsHandler?()
    }

    public func retry() async {
        await refresh()
    }

    public func connectCalendar() async {
        if providerHealth.calendarPermissionRequired, let eventKitProvider {
            _ = await eventKitProvider.requestPermission()
        }
        if selectedCalendarIDs.isEmpty && !providerHealth.calendarPermissionRequired {
            openSettings()
            return
        }
        let provider = calendarCoordinator.activeProvider ?? .macOSEventKit
        notificationScheduler.invalidateAutoJoin()
        _ = await calendarCoordinator.changeProvider(provider, signOut: false)
        syncSnapshot()
        await reconcileNotifications()
        notifyChange()
    }

    public func isCalendarProviderAvailable(_ provider: EventStoreProvider) -> Bool {
        guard let identifier = CalendarProviderID(rawValue: provider.rawValue) else { return false }
        return calendarCoordinator.hasProvider(identifier)
    }

    public func calendarPermissionState() async -> EventKitPermissionState? {
        await eventKitProvider?.permissionState
    }

    /// Changes the active provider and commits its persisted selection only after the
    /// coordinator accepts the change. Authorization failures remain retryable.
    @discardableResult
    public func changeCalendarProvider(_ provider: EventStoreProvider) async -> ProviderSelectionResult {
        notificationScheduler.invalidateAutoJoin()
        guard let identifier = CalendarProviderID(rawValue: provider.rawValue) else {
            await rebuildAfterCalendarProviderChange()
            return .failure("Calendar source is unavailable")
        }
        guard isCalendarProviderAvailable(provider) else {
            await rebuildAfterCalendarProviderChange()
            return .failure(provider == .googleCalendar
                ? "Google Calendar is unavailable because its client ID is not configured."
                : "Calendar source is unavailable")
        }
        let result = await calendarCoordinator.changeProvider(identifier, signOut: false)
        if result == .success {
            settings.set(provider, for: .eventStoreProvider)
            persistActiveProviderSelection()
        }
        await rebuildAfterCalendarProviderChange()
        return result
    }

    @discardableResult
    public func authorizeCalendarProvider(_ provider: EventStoreProvider) async -> ProviderSelectionResult {
        guard isCalendarProviderAvailable(provider) else {
            return .failure(provider == .googleCalendar
                ? "Google Calendar is unavailable because its client ID is not configured."
                : "Calendar source is unavailable")
        }
        if provider == .macOSEventKit, let eventKitProvider {
            let permission = await eventKitProvider.requestPermission()
            guard permission.canReadEvents else {
                return .failure("Calendar access was not granted")
            }
        }
        return await changeCalendarProvider(provider)
    }

    public func setCalendarSelected(_ id: String, selected: Bool) async {
        calendarCoordinator.applyCalendarSelection(id, selected: selected)
        notificationScheduler.invalidateAutoJoin()
        persistActiveProviderSelection()
        syncSnapshot()
        notifyChange()
        await calendarCoordinator.requestRefresh()
        syncSnapshot()
        await reconcileNotifications()
        notifyChange()
    }

    public func applyCalendarsSelectedSynchronously(_ ids: Set<String>) {
        let allIDs = Set(calendars.map(\.id)).union(selectedCalendarIDs).union(ids)
        for id in allIDs {
            calendarCoordinator.applyCalendarSelection(id, selected: ids.contains(id))
        }
        notificationScheduler.invalidateAutoJoin()
        persistActiveProviderSelection()
        syncSnapshot()
        notifyChange()
    }

    public func setCalendarsSelected(_ ids: Set<String>) async {
        applyCalendarsSelectedSynchronously(ids)
        await calendarCoordinator.requestRefresh()
        syncSnapshot()
        await reconcileNotifications()
        notifyChange()
    }

    public func changeGoogleAccount() async {
        guard let provider = interactiveProviders[.googleCalendar] else { return }
        await provider.signOut()
        do {
            try await provider.signIn(forcePrompt: true)
            await refresh()
        } catch {
            providerHealth.failed(at: clock.now, description: error.localizedDescription, category: .authentication)
            syncSnapshot()
            notifyChange()
        }
    }

    /// Revalidates both the active provider and the live inventory before completing setup.
    @discardableResult
    public func completeOnboarding() -> Bool {
        syncSnapshot()
        let inventory = Set(calendars.map(\.id))
        guard calendarCoordinator.activeProvider != nil,
              selectedCalendarIDs.contains(where: inventory.contains) else {
            return false
        }
        settings.set(true, for: .onboardingCompleted)
        return true
    }

    public var onboardingCompleted: Bool {
        settings.value(for: .onboardingCompleted)
    }

    public func updateOpeningSettings(_ value: MeetingOpeningSettings) {
        opener.settings = value
        opener.customRegexes = settings.value(for: .customRegexes)
        opener.configureJoinScript(
            location: settings.value(for: .joinEventScriptLocation),
            enabled: settings.value(for: .runJoinEventScript)
        )
    }

    public func dismissNearest() async {
        guard let event = nextEvent else { return }
        dismissalStore.dismiss(event)
        notificationScheduler.updateEvents(rawEvents)
        await reconcileNotifications()
        syncSnapshot()
        notifyChange()
    }

    public func testNextEventScript() async {
        guard let event = nextEventForScript else {
            await opener.reportMissingMeeting()
            return
        }
        await opener.runEventStartScript(event: event)
    }

    public func setDemoMode(_ enabled: Bool) async {
        if enabled {
            loadDemoMeetings()
            return
        }
        demoMode = false
        rawEvents = []
        calendars = []
        providerHealth = ProviderHealth()
        selectedCalendarIDs = []
        calendarState = .idle
        hasManualFocus = false
        focusedEventID = nil
        notifyChange()
        await refresh()
    }

    public func loadDemoMeetings() {
        demoMode = true
        now = clock.now
        rawEvents = Self.demoEvents(now: now)
        calendars = [Self.demoCalendar]
        selectedCalendarIDs = [Self.demoCalendar.id]
        providerHealth.succeeded(at: now)
        calendarState = .idle
        hasManualFocus = false
        focusedEventID = restingEvent?.id
        notifyChange()
    }

    public func handleURL(_ url: URL) async {
        switch URLRouter.route(for: url) {
        case .preferences:
            openSettings()
        case .ignored:
            break
        case .oauthCallback(let callbackURL):
            guard let provider = interactiveProviders[.googleCalendar] else { return }
            _ = await provider.resumeAuthorization(callbackURL)
            syncSnapshot()
            notifyChange()
        }
    }

    public func handleNotification(_ response: UNNotificationResponse) async {
        let router = NotificationResponseRouter(
            opener: opener,
            snoozeService: snoozeService,
            dismissalStore: dismissalStore,
            titleProvider: { [weak self] event in
                self?.notificationTitle(for: event) ?? "Meeting"
            },
            nowProvider: { [weak self] in
                self?.clock.now ?? Date()
            },
            joinHandler: { [weak self] event in
                await self?.join(event)
            }
        )
        await router.route(response: response, events: rawEvents)
        syncSnapshot()
        notifyChange()
    }

    public func handle(_ event: LifecycleEvent) async {
        switch event {
        case .screenUnlocked:
            await refresh()
            await notificationScheduler.retryDueActions(now: clock.now)
        case .wake, .calendarDayChanged, .networkBecameUsable, .calendarStoreChanged:
            await refresh()
        case .clockOrTimezoneChanged:
            now = clock.now
            clockChangeHandler?()
            await refresh()
        case .screenLocked:
            break
        }
    }

    /// Owns UI-initiated asynchronous actions so termination can cancel them.
    public func performAsync(_ work: @escaping @MainActor () async -> Void) {
        let identifier = UUID()
        let task = Task { @MainActor [weak self] in
            await work()
            self?.ownedTasks.removeValue(forKey: identifier)
        }
        ownedTasks[identifier] = task
    }

    public func joinFocusedFromUI() {
        guard let event = focusedEvent else {
            performAsync { [weak self] in await self?.opener.reportMissingMeeting() }
            return
        }
        joinFromUI(event)
    }

    public func joinNextFromUI() {
        performAsync { [weak self] in await self?.joinNext() }
    }

    public func joinFromUI(_ event: EventModel) {
        performAsync { [weak self] in await self?.join(event) }
    }

    public func joinRestingFromUI() {
        guard let event = restingEvent else { return }
        joinFromUI(event)
    }

    public func joinAlertFromUI() {
        // End reminders do not offer a Join action; gate Return/Enter identically.
        guard alertKind != .end else { return }
        // Capture the displayed identity before any async work. Never fall back to the
        // focused/resting event if this alert disappears or expires.
        guard let targetID = alertEventID, let displayedEvent = alertEvent else {
            if alertEventID != nil { collapseIsland() }
            return
        }
        performAsync { [weak self] in
            await self?.joinLiveEvent(
                eventID: targetID,
                expected: displayedEvent,
                reportMissingLink: false,
                fromAlert: true
            )
        }
    }

    public func snoozeAlertFromUI() {
        performAsync { [weak self] in
            if let self { _ = await self.snoozeAlert() }
        }
    }

    public func snoozeEventFromUI(_ event: EventModel) {
        performAsync { [weak self] in
            if let self { _ = await self.snoozeEvent(event) }
        }
    }

    /// Transient alert dismissal deliberately does not touch DismissalStore (FR-103).
    public func dismissAlertFromUI() {
        if islandState == .alert || alertEventID != nil {
            collapseIsland()
        }
    }

    public func copyFocusedLinkFromUI() {
        performAsync { [weak self] in await self?.copyFocusedLink() }
    }

    public func snoozeFocusedFromUI() {
        performAsync { [weak self] in await self?.snoozeFocused() }
    }

    private func snoozeAlert() async -> Bool {
        guard let event = alertEvent else { return false }
        return await snoozeEvent(event)
    }

    @discardableResult
    public func snoozeEvent(_ event: EventModel) async -> Bool {
        let snoozed = await snoozeService.snooze(
            event: event,
            action: .snooze5Minutes,
            now: clock.now,
            title: notificationTitle(for: event)
        )
        guard snoozed else { return false }
        if alertEventID == event.id { collapseIsland() }
        return true
    }

    @discardableResult
    public func snoozeAlertForFullscreen(_ event: EventModel) async -> Bool {
        await snoozeEvent(event)
    }

    public func dismissFocusedFromUI() {
        performAsync { [weak self] in await self?.dismissFocused() }
    }

    public func newMeetingFromUI() {
        performAsync { [weak self] in await self?.newMeeting() }
    }

    public func openClipboardFromUI() {
        performAsync { [weak self] in await self?.openClipboard() }
    }

    public func retryFromUI() {
        performAsync { [weak self] in await self?.retry() }
    }

    public func connectCalendarFromUI() {
        performAsync { [weak self] in await self?.connectCalendar() }
    }

    public func setDemoModeFromUI(_ enabled: Bool) {
        performAsync { [weak self] in await self?.setDemoMode(enabled) }
    }

    private func startSettingsObservation() {
        settingsObservationTask?.cancel()
        settingsReconcileTask?.cancel()
        settingsReconcileGeneration &+= 1
        let keys = [
            SettingsKey.automaticEventJoin.rawValue,
            SettingsKey.automaticEventJoinTime.rawValue,
            SettingsKey.selectedCalendarIDs.rawValue,
            SettingsKey.selectedCalendarIDsByProvider.rawValue,
            SettingsKey.eventStoreProvider.rawValue,
            SettingsKey.joinEventNotification.rawValue,
            SettingsKey.joinEventNotificationTime.rawValue,
            SettingsKey.endOfEventNotification.rawValue,
            SettingsKey.endOfEventNotificationTime.rawValue,
            SettingsKey.fullscreenNotification.rawValue,
            SettingsKey.fullscreenNotificationTime.rawValue,
            SettingsKey.fullscreenNotificationsForEventsWithoutMeetingLink.rawValue,
            SettingsKey.alertPresentationStyle.rawValue,
            SettingsKey.hideMeetingTitle.rawValue,
            SettingsKey.eventTitleFormat.rawValue,
            SettingsKey.runEventStartScript.rawValue,
            SettingsKey.eventStartScriptTime.rawValue,
            SettingsKey.eventStartScriptLocation.rawValue,
            SettingsKey.runJoinEventScript.rawValue,
            SettingsKey.joinEventScript.rawValue,
            SettingsKey.joinEventScriptLocation.rawValue,
            SettingsKey.hideIslandInFullScreen.rawValue,
            SettingsKey.islandHoverToExpand.rawValue,
            SettingsKey.islandHoverDelayMs.rawValue,
            SettingsKey.islandAnchorScreenMode.rawValue,
            SettingsKey.useMatteBlackRestingNotch.rawValue,
            SettingsKey.hideRestingNotchWhenIdle.rawValue,
            SettingsKey.showFloatingPillOnNotchlessDisplays.rawValue,
            SettingsKey.showStatusBarTextWithIsland.rawValue,
            SettingsKey.createMeetingService.rawValue,
            SettingsKey.islandEnabled.rawValue,
            SettingsKey.showEventsForPeriod.rawValue
        ]
        let autoJoinKeys: Set<String> = [
            SettingsKey.automaticEventJoin.rawValue,
            SettingsKey.automaticEventJoinTime.rawValue,
            SettingsKey.selectedCalendarIDs.rawValue,
            SettingsKey.selectedCalendarIDsByProvider.rawValue,
            SettingsKey.eventStoreProvider.rawValue,
            SettingsKey.runJoinEventScript.rawValue,
            SettingsKey.joinEventScript.rawValue,
            SettingsKey.joinEventScriptLocation.rawValue
        ]
        settingsObservationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await change in self.settings.changes(for: keys) {
                if autoJoinKeys.contains(change.key) {
                    // This invalidation is synchronous, before any refresh or reconcile await.
                    self.notificationScheduler.invalidateAutoJoin()
                }
                if change.key == SettingsKey.runJoinEventScript.rawValue
                    || change.key == SettingsKey.joinEventScriptLocation.rawValue {
                    self.opener.configureJoinScript(
                        location: self.settings.value(for: .joinEventScriptLocation),
                        enabled: self.settings.value(for: .runJoinEventScript)
                    )
                }
                if change.key == SettingsKey.showEventsForPeriod.rawValue {
                    self.calendarCoordinator.updateDateRange(self.calendarDateRange)
                    self.performAsync { [weak self] in await self?.refresh() }
                }
                self.settingsReconcileGeneration &+= 1
                let generation = self.settingsReconcileGeneration
                self.settingsReconcileTask?.cancel()
                self.syncSnapshot()
                self.notifyChange()
                self.settingsReconcileTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try await Task.sleep(nanoseconds: 50_000_000)
                    } catch {
                        return
                    }
                    guard generation == self.settingsReconcileGeneration, !Task.isCancelled else { return }
                    self.syncSnapshot()
                    await self.reconcileNotifications()
                    guard generation == self.settingsReconcileGeneration, !Task.isCancelled else { return }
                    self.notifyChange()
                }
            }
        }
    }

    public func cancelOwnedTasks() {
        stopped = true
        settingsObservationTask?.cancel()
        settingsObservationTask = nil
        settingsReconcileTask?.cancel()
        settingsReconcileTask = nil
        settingsReconcileGeneration &+= 1
        for task in ownedTasks.values { task.cancel() }
        ownedTasks.removeAll()
    }

    public func stop() async {
        cancelOwnedTasks()
        await calendarCoordinator.stop()
        await notificationScheduler.stop()
        await lifecycleObserver?.stop()
        // Pending UserNotifications requests are intentionally left untouched (FR-012).
    }

    public var visibleEvents: [EventModel] {
        EventFiltering.visibleRows(rawEvents, settings: filterSettings, now: now)
    }

    public var nextEvent: EventModel? {
        EventSelection.nextEvent(
            from: EventFiltering.filter(rawEvents, settings: filterSettings),
            settings: selectionSettings,
            now: now,
            calendar: calendar
        )
    }

    /// The one resting source of truth: active or upcoming, never a manually focused
    /// expired event and never a one-minute expiry floor.
    public var restingEvent: EventModel? { nextEvent }

    /// Script testing deliberately ignores both the explicit link requirement and any
    /// appearance mode that would hide events without links.
    public var nextEventForScript: EventModel? {
        var settings = selectionSettings
        settings.requireMeetingLink = false
        settings.nonAllDayAppearance = .show
        return EventSelection.nextEvent(
            from: EventFiltering.filter(rawEvents, settings: filterSettings),
            settings: settings,
            now: now,
            calendar: calendar
        )
    }

    public var focusedEvent: EventModel? {
        if hasManualFocus, let focusedEventID,
           let event = agendaEvents.first(where: { $0.id == focusedEventID && $0.endDate > now }) {
            return event
        }
        return restingEvent
    }

    public var agendaEvents: [EventModel] {
        let dismissed = Set(dismissalStore.records.map(\.id))
        return EventDeduplication.sortVisible(visibleEvents.filter {
            $0.endDate > now && !dismissed.contains($0.id)
        })
    }

    public var alertEvent: EventModel? {
        guard let alertEventID else { return nil }
        return rawEvents.first(where: { $0.id == alertEventID && $0.endDate > clock.now })
    }

    public var statusPresentation: StatusBarPresentation {
        var presentation = StatusBarPresentationPolicy.presentation(
            nextEvent: nextEvent,
            settings: statusBarSettings,
            now: now,
            calendar: calendar
        )
        if presentation.mode == .nextEvent, let event = nextEvent {
            let title = displayTitle(for: event)
            let visibleTitle: String
            if settings.value(for: .eventTitleFormat) == .show
                && !settings.value(for: .hideMeetingTitle) {
                visibleTitle = StatusBarTitlePolicy.shorten(
                    title,
                    limit: settings.value(for: .statusbarEventTitleLength)
                )
            } else {
                visibleTitle = title
            }
            presentation = StatusBarPresentation(
                mode: presentation.mode,
                title: visibleTitle,
                time: presentation.time,
                tooltip: title,
                icon: presentation.icon,
                titleLayout: presentation.titleLayout,
                timeLayout: presentation.timeLayout,
                participationStyle: presentation.participationStyle
            )
        }
        return presentation
    }

    public var hasCalendarIssue: Bool {
        selectedCalendarIDs.isEmpty || providerHealth.calendarPermissionRequired
            || providerHealth.authRequired
    }

    public var calendarActionTitle: String {
        hasCalendarIssue ? "Connect Calendar" : "Retry"
    }

    public var calendarMessage: String {
        if selectedCalendarIDs.isEmpty { return "Connect a calendar to see your meetings." }
        if providerHealth.calendarPermissionRequired { return "Calendar access is needed to show meetings." }
        if providerHealth.authRequired { return "Reconnect your calendar account to continue." }
        if providerHealth.isStale { return "Showing the last known meetings. Retry to refresh." }
        return "No upcoming meetings. Enjoy the quiet."
    }

    public var restingCountdown: String {
        guard let event = restingEvent else { return "—" }
        return Self.compactCountdown(for: event, now: now)
    }

    public var restingServiceName: String {
        guard let event = restingEvent, let service = event.meetingLink?.service else {
            return "Event"
        }
        switch service {
        case .googleMeet: return "Meet"
        case .microsoftTeams: return "Teams"
        case .ciscoWebex: return "Webex"
        case .jitsi: return "Jitsi"
        case .facetime, .facetimeAudio: return "FaceTime"
        default:
            return MeetingProviderCatalog.provider(for: service)?.displayName ?? "Meeting"
        }
    }

    public var restingStatus: RestingStatus {
        if hasCalendarIssue { return .issue }
        guard let event = restingEvent else { return .idle }
        let service = restingServiceName
        let countdown = restingCountdown
        if event.startDate <= now && event.endDate > now {
            return .live(service: service, remaining: countdown)
        }
        if event.startDate.timeIntervalSince(now) <= 300 {
            return .soon(service: service, countdown: countdown)
        }
        return .upcoming(service: service, countdown: countdown)
    }

    public func displayTitle(for event: EventModel) -> String {
        let format = settings.value(for: .eventTitleFormat)
        if settings.value(for: .hideMeetingTitle) || format == .generic {
            return "Meeting"
        }
        if format == .none { return "" }
        if format == .dot { return "•" }
        guard let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return "Meeting"
        }
        return title
    }

    public func notificationTitle(for event: EventModel) -> String {
        let format = settings.value(for: .eventTitleFormat)
        if settings.value(for: .hideMeetingTitle)
            || format == .generic
            || format == .none
            || format == .dot {
            return "Meeting"
        }
        guard let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return "Meeting"
        }
        return title
    }

    public func focusStatusText(for event: EventModel) -> String {
        if event.startDate <= now && event.endDate > now {
            return "Live · \(Self.compactCountdown(for: event, now: now)) left"
        }
        let countdown = Self.compactCountdown(for: event, now: now)
        if event.startDate.timeIntervalSince(now) <= 300 {
            return "Starting in \(countdown)"
        }
        return "Later · in \(countdown)"
    }

    public var staleAge: String {
        guard let date = providerHealth.lastSuccessfulRefresh else { return "—" }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }

    public func alertProgress(for event: EventModel) -> Double {
        guard event.endDate > event.startDate else { return 0 }
        if now < event.startDate { return 1 }
        if now >= event.endDate { return 0 }
        return min(1, max(0, (event.endDate.timeIntervalSince(now)) / event.endDate.timeIntervalSince(event.startDate)))
    }

    public func isAlertInFinal30Seconds(for event: EventModel) -> Bool {
        let active = event.startDate <= now && event.endDate > now
        let target = active ? event.endDate : event.startDate
        return target.timeIntervalSince(now) <= 30
    }

    public var alertCountdown: String {
        guard let event = alertEvent else { return "00:00" }
        let active = event.startDate <= now && event.endDate > now
        let target = active ? event.endDate : event.startDate
        let seconds = Int(ceil(max(0, target.timeIntervalSince(now))))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    public func progress(for event: EventModel) -> Double {
        guard event.endDate > event.startDate else { return 0 }
        if now < event.startDate { return 0 }
        if now >= event.endDate { return 1 }
        return min(1, max(0, now.timeIntervalSince(event.startDate) / event.endDate.timeIntervalSince(event.startDate)))
    }

    public func serviceName(for event: EventModel) -> String {
        guard let service = event.meetingLink?.service else { return "Meeting link" }
        return MeetingProviderCatalog.provider(for: service)?.displayName ?? "Meeting"
    }

    public var filterSettings: EventFilterSettings {
        EventFilterSettings(
            titleFilterRegexes: settings.value(for: .filterEventRegexes),
            allDayAppearance: settings.value(for: .allDayEvents),
            nonAllDayAppearance: settings.value(for: .nonAllDayEvents),
            declinedAppearance: settings.value(for: .declinedEventsAppereance),
            pastAppearance: settings.value(for: .pastEventsAppereance),
            personalAppearance: settings.value(for: .personalEventsAppereance),
            pendingAppearance: settings.value(for: .showPendingEvents),
            tentativeAppearance: settings.value(for: .showTentativeEvents)
        )
    }

    public var selectionSettings: EventSelectionSettings {
        EventSelectionSettings(
            period: calendarDateRange,
            nonAllDayAppearance: settings.value(for: .nonAllDayEvents),
            personalAppearance: settings.value(for: .personalEventsAppereance),
            pendingAppearance: settings.value(for: .showPendingEvents),
            tentativeAppearance: settings.value(for: .showTentativeEvents),
            dismissedEvents: dismissalStore.records.map {
                EventDismissal(id: $0.id, lastModifiedDate: $0.lastModifiedDate)
            },
            ongoingEventVisibility: settings.value(for: .ongoingEventVisibility)
        )
    }

    public var notificationPlanningSettings: NotificationPlanningSettings {
        let records = dismissalStore.records
        return NotificationPlanningSettings(
            startReminderEnabled: settings.value(for: .joinEventNotification),
            startReminderOffset: settings.value(for: .joinEventNotificationTime),
            endReminderEnabled: settings.value(for: .endOfEventNotification),
            endReminderOffset: settings.value(for: .endOfEventNotificationTime),
            fullScreenEnabled: settings.value(for: .fullscreenNotification),
            fullScreenOffset: settings.value(for: .fullscreenNotificationTime),
            fullScreenForEventsWithoutMeetingLink: settings.value(for: .fullscreenNotificationsForEventsWithoutMeetingLink),
            automaticJoinEnabled: settings.value(for: .automaticEventJoin),
            automaticJoinOffset: settings.value(for: .automaticEventJoinTime),
            eventStartScriptEnabled: settings.value(for: .runEventStartScript),
            eventStartScriptOffset: settings.value(for: .eventStartScriptTime),
            eventStartScriptLocation: settings.value(for: .eventStartScriptLocation),
            dismissedEventIDs: Set(records.map(\.id)),
            dismissedEvents: records.map { EventDismissal(id: $0.id, lastModifiedDate: $0.lastModifiedDate) },
            titleFormat: settings.value(for: .hideMeetingTitle)
                ? .generic
                : settings.value(for: .eventTitleFormat),
            genericTitle: "Meeting",
            locale: .current,
            alertPresentationStyle: settings.value(for: .alertPresentationStyle),
            selectedCalendarIDs: Set(selectedCalendarIDs),
            respectSelectedCalendars: true
        )
    }

    public var statusBarSettings: StatusBarPresenterSettings {
        let iconFormat: StatusBarIconFormat
        switch settings.value(for: .eventTitleIconFormat) {
        case .none: iconFormat = .none
        case .appIcon: iconFormat = .appicon
        case .iconCalendar: iconFormat = .calendar
        case .msTeamsIcon, .noOnlineSession: iconFormat = .eventtype
        }
        let configuredTitleFormat = settings.value(for: .eventTitleFormat)
        let titleFormat = settings.value(for: .hideMeetingTitle) || configuredTitleFormat == .generic
            ? EventTitleFormat.generic
            : configuredTitleFormat
        return StatusBarPresenterSettings(
            hasSelectedCalendars: !selectedCalendarIDs.isEmpty,
            titleFormat: titleFormat,
            timeFormat: settings.value(for: .eventTimeFormat),
            iconFormat: iconFormat,
            titleLength: settings.value(for: .statusbarEventTitleLength),
            farEventEnabled: settings.value(for: .showEventMaxTimeUntilEventEnabled),
            farEventThresholdMinutes: settings.value(for: .showEventMaxTimeUntilEventThreshold),
            pendingAppearance: settings.value(for: .showPendingEvents),
            tentativeAppearance: settings.value(for: .showTentativeEvents)
        )
    }

    private var calendarDateRange: CalendarDateRange {
        settings.value(for: .showEventsForPeriod) == .today_n_tomorrow
            ? .todayAndTomorrow
            : .today
    }

    private func rebuildAfterCalendarProviderChange() async {
        syncSnapshot()
        await reconcileNotifications()
        notifyChange()
    }

    private func persistActiveProviderSelection() {
        guard let provider = calendarCoordinator.activeProvider else { return }
        var selections = settings.value(for: .selectedCalendarIDsByProvider)
        selections[provider.rawValue] = calendarCoordinator.selectedCalendarIDs
        settings.set(selections, for: .selectedCalendarIDsByProvider)
        settings.set(calendarCoordinator.selectedCalendarIDs, for: .selectedCalendarIDs)
    }

    private func syncSnapshot(preservingEventSnapshot: Bool = false) {
        if !demoMode && !preservingEventSnapshot {
            rawEvents = calendarCoordinator.events
            calendars = calendarCoordinator.calendars
            providerHealth = calendarCoordinator.health
            selectedCalendarIDs = calendarCoordinator.selectedCalendarIDs
            calendarState = calendarCoordinator.state
            if providerHealth.lastSuccessfulRefresh != nil && !providerHealth.isStale {
                hasConfirmedCalendarSnapshot = true
            }
        }
        if hasManualFocus {
            if let focusedEventID,
               agendaEvents.contains(where: { $0.id == focusedEventID && $0.endDate > now }) {
                // Keep the valid manual focus.
            } else {
                hasManualFocus = false
                focusedEventID = restingEvent?.id
            }
        } else {
            focusedEventID = restingEvent?.id
        }
        reconcileActiveAlert()
    }

    /// Supplies a fresh snapshot without performing a calendar fetch. This is also a
    /// useful deterministic seam for interaction tests.
    public func updateEventSnapshot(_ events: [EventModel]) {
        hasConfirmedCalendarSnapshot = true
        rawEvents = events
        syncSnapshot(preservingEventSnapshot: true)
        notifyChange()
    }

    private func notifyChange() {
        changeHandler?()
        for handler in Array(changeObservers.values) { handler() }
    }

    private static let demoCalendar = CalendarModel(
        title: "Horizon Lens Demo",
        id: "horizonlens.demo",
        source: "Demo Calendar",
        color: CalendarColor(red: 0.20, green: 0.45, blue: 0.95)
    )

    public static func demoEvents(now: Date) -> [EventModel] {
        [
            demoEvent(
                id: "demo-q4-architecture",
                title: "Q4 Platform Architecture Review",
                start: now.addingTimeInterval(-12 * 60),
                end: now.addingTimeInterval(28 * 60),
                service: .googleMeet,
                url: "https://meet.google.com/horizon-q4-review"
            ),
            demoEvent(
                id: "demo-maya-one-on-one",
                title: "1:1 with Maya",
                start: now.addingTimeInterval(18 * 60),
                end: now.addingTimeInterval(48 * 60),
                service: .zoom,
                url: "https://zoom.us/j/12345678901"
            ),
            demoEvent(
                id: "demo-design-qa",
                title: "Design QA Sync",
                start: now.addingTimeInterval(55 * 60),
                end: now.addingTimeInterval(85 * 60),
                service: .microsoftTeams,
                url: "https://teams.microsoft.com/l/meetup-join/horizon-design-qa"
            ),
            demoEvent(
                id: "demo-release-readiness",
                title: "Release Readiness Huddle",
                start: now.addingTimeInterval(90 * 60),
                end: now.addingTimeInterval(120 * 60),
                service: .googleMeet,
                url: "https://meet.google.com/horizon-release-readiness"
            )
        ]
    }

    private static func demoEvent(
        id: String,
        title: String,
        start: Date,
        end: Date,
        service: MeetingServiceID,
        url: String
    ) -> EventModel {
        let link = MeetingLink(service: service, url: URL(string: url)!)
        return EventModel(
            id: id,
            calendar: demoCalendar,
            title: title,
            status: .confirmed,
            meetingLink: link,
            url: link.url,
            startDate: start,
            endDate: end
        )
    }

    private static func compactCountdown(for event: EventModel, now: Date) -> String {
        let active = event.startDate <= now && event.endDate > now
        let target = active ? event.endDate : event.startDate
        let seconds = target.timeIntervalSince(now)
        guard seconds > 0 else { return "—" }
        if active && seconds < 60 { return "now" }
        let minutes = Int(ceil(seconds / 60))
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}

extension AppController: GlobalHotkeyHandling {
    public func performGlobalHotkey(_ action: GlobalShortcutAction) async {
        switch action {
        case .createMeeting:
            await newMeeting()
        case .openMenu:
            if let openMenuHandler {
                openMenuHandler()
            } else if settings.value(for: .islandEnabled) {
                toggleIsland()
            }
        case .joinEvent:
            await joinNext()
        case .openClipboard:
            await openClipboard()
        case .toggleMeetingTitleVisibility:
            let current = settings.value(for: .eventTitleFormat)
            settings.set(current == .show ? EventTitleFormat.generic : EventTitleFormat.show, for: .eventTitleFormat)
            notifyChange()
        }
    }
}
