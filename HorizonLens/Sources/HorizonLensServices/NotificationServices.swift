@preconcurrency import Foundation
import HorizonLensCore
@preconcurrency import UserNotifications

public enum NotificationActionIdentifiers {
    public static let join = "JOIN_ACTION"
    public static let dismiss = "DISMISS_ACTION"
    public static let eventCategory = "EVENT"
    public static let snoozeEventCategory = "SNOOZE_EVENT"
    public static let snoozeRequestIdentifier = "NEXT_EVENT"
}

@MainActor
public protocol NotificationRequestSink: AnyObject, Sendable {
    func pendingRequests() async -> [UNNotificationRequest]
    func add(_ request: UNNotificationRequest) async throws
    func removePending(identifiers: [String])
    func removeAllDelivered()
}

@MainActor
public final class UserNotificationsAdapter: NotificationRequestSink {
    private var center: UNUserNotificationCenter?
    private var authorizationRequested = false

    public init(center: UNUserNotificationCenter? = nil) {
        self.center = center
    }

    /// Authorization is requested once per adapter/process. Category registration is in defer so
    /// it happens even when the authorization request fails or is denied.
    public func setup() async {
        defer { registerCategories() }
        guard !authorizationRequested, Self.systemNotificationsAvailable else { return }
        authorizationRequested = true
        _ = try? await notificationCenter.requestAuthorization(options: [.alert, .badge, .sound])
    }

    public func registerCategories() {
        guard Self.systemNotificationsAvailable else { return }
        notificationCenter.setNotificationCategories(Set(Self.categories()))
    }

    public static func categories() -> [UNNotificationCategory] {
        let fixedActions = [
            UNNotificationAction(identifier: NotificationActionIdentifiers.join, title: "Join", options: [.foreground]),
            UNNotificationAction(identifier: NotificationActionIdentifiers.dismiss, title: "Dismiss", options: [.foreground])
        ]
        let snoozeActions = NotificationEventTimeAction.allCases.filter { $0 != .snoozeUntilStart }.map { action in
            UNNotificationAction(identifier: action.rawValue, title: snoozeTitle(action), options: [.foreground])
        }
        let untilStart = UNNotificationAction(
            identifier: NotificationEventTimeAction.snoozeUntilStart.rawValue,
            title: snoozeTitle(.snoozeUntilStart),
            options: [.foreground]
        )
        let event = UNNotificationCategory(
            identifier: NotificationActionIdentifiers.eventCategory,
            actions: fixedActions + [untilStart] + snoozeActions,
            intentIdentifiers: [],
            options: [.customDismissAction, .hiddenPreviewsShowTitle]
        )
        let snoozeEvent = UNNotificationCategory(
            identifier: NotificationActionIdentifiers.snoozeEventCategory,
            actions: fixedActions + snoozeActions,
            intentIdentifiers: [],
            options: [.customDismissAction, .hiddenPreviewsShowTitle]
        )
        return [event, snoozeEvent]
    }

    public func pendingRequests() async -> [UNNotificationRequest] {
        guard Self.systemNotificationsAvailable else { return [] }
        return await notificationCenter.pendingNotificationRequests()
    }

    public func add(_ request: UNNotificationRequest) async throws {
        guard Self.systemNotificationsAvailable else { return }
        try await notificationCenter.add(request)
    }

    public func removePending(identifiers: [String]) {
        guard Self.systemNotificationsAvailable else { return }
        notificationCenter.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func removeAllDelivered() {
        guard Self.systemNotificationsAvailable else { return }
        notificationCenter.removeAllDeliveredNotifications()
    }

    private static var systemNotificationsAvailable: Bool {
        // `UNUserNotificationCenter.current()` requires an application bundle. Xcode's
        // command-line XCTest runner has no such bundle; fake sinks cover service tests.
        !Bundle.main.bundleURL.path.contains("/Xcode.app/")
    }

    private var notificationCenter: UNUserNotificationCenter {
        if let center { return center }
        let current = UNUserNotificationCenter.current()
        center = current
        return current
    }

    private static func snoozeTitle(_ action: NotificationEventTimeAction) -> String {
        switch action {
        case .snoozeUntilStart: return "Snooze until start"
        case .snooze5Minutes: return "Snooze for 5 minutes"
        case .snooze10Minutes: return "Snooze for 10 minutes"
        case .snooze15Minutes: return "Snooze for 15 minutes"
        case .snooze30Minutes: return "Snooze for 30 minutes"
        }
    }
}

public enum NotificationRequestFactory {
    public static func request(for plan: PlannedNotification, now: Date? = nil) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.subtitle = plan.subtitle
        content.body = plan.body
        content.sound = plan.soundName.isEmpty ? nil : .default
        content.categoryIdentifier = plan.category
        content.threadIdentifier = plan.thread
        content.interruptionLevel = plan.timeSensitive ? .timeSensitive : .active
        content.userInfo = plan.userInfo
        let triggerInterval = now.map {
            max(plan.fireDate.timeIntervalSince($0), 0.5)
        } ?? plan.triggerInterval
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(triggerInterval, 0.5),
            repeats: false
        )
        return UNNotificationRequest(
            identifier: plan.requestIdentifier,
            content: content,
            trigger: trigger
        )
    }

    public static func snoozeRequest(
        event: EventModel,
        action: NotificationEventTimeAction,
        now: Date,
        title: String? = nil
    ) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title ?? event.title ?? "Meeting"
        content.body = "meeting started"
        content.sound = .default
        content.categoryIdentifier = NotificationActionIdentifiers.snoozeEventCategory
        content.threadIdentifier = "horizonlens"
        content.interruptionLevel = .timeSensitive
        let interval = max(
            action.seconds.map { Double($0) }
                ?? max(event.startDate.timeIntervalSince(now), 0),
            0.5
        )
        let fireDate = now.addingTimeInterval(interval)
        content.userInfo = [
            "eventID": event.id,
            "snoozeFireDate": fireDate.timeIntervalSince1970
        ]
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: interval,
            repeats: false
        )
        return UNNotificationRequest(
            identifier: NotificationActionIdentifiers.snoozeRequestIdentifier,
            content: content,
            trigger: trigger
        )
    }

    static func matches(_ plan: PlannedNotification, _ request: UNNotificationRequest) -> Bool {
        let content = request.content
        return content.title == plan.title
            && content.subtitle == plan.subtitle
            && content.body == plan.body
            && content.categoryIdentifier == plan.category
            && content.threadIdentifier == plan.thread
            && content.interruptionLevel == (plan.timeSensitive ? .timeSensitive : .active)
            && (content.sound == nil) == plan.soundName.isEmpty
            && content.userInfo.count == plan.userInfo.count
            && plan.userInfo.allSatisfy { key, value in
                (content.userInfo[key] as? String) == value
            }
    }
}

@MainActor
public protocol NotificationSleeping: AnyObject, Sendable {
    func sleep(nanoseconds: UInt64) async throws
}

@MainActor
public final class SystemNotificationSleeping: NotificationSleeping {
    public init() {}

    public func sleep(nanoseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: nanoseconds)
    }
}

@MainActor
public final class NotificationScheduler {
    private let sink: any NotificationRequestSink
    private let actionRunner: NotificationActionRunner?
    private let clock: any Clock
    private let sleeper: any NotificationSleeping
    private let settingsStore: (any SettingsStore)?
    public var alertPresenter: (any AlertPresenting)?
    private var generation: UInt64 = 0
    private var stopped = false
    private var delayedTasks: [String: Task<Void, Never>] = [:]
    private var delayedPlanKinds: [String: NotificationKind] = [:]
    private var latestEvents: [String: EventModel] = [:]
    private var lastSettings: NotificationPlanningSettings?
    private var writeTail: Task<Void, Never>?
    private var settingsObservationTask: Task<Void, Never>?

    public init(
        sink: any NotificationRequestSink,
        actionRunner: NotificationActionRunner? = nil,
        clock: any Clock = LiveClock(),
        sleeper: (any NotificationSleeping)? = nil,
        alertPresenter: (any AlertPresenting)? = nil,
        settingsStore: (any SettingsStore)? = nil,
        observesSettings: Bool = true
    ) {
        self.sink = sink
        self.actionRunner = actionRunner
        self.clock = clock
        self.sleeper = sleeper ?? SystemNotificationSleeping()
        self.alertPresenter = alertPresenter
        self.settingsStore = settingsStore
        if let settingsStore, observesSettings {
            settingsObservationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let keys = [
                    SettingsKey.automaticEventJoin.rawValue,
                    SettingsKey.automaticEventJoinTime.rawValue,
                    SettingsKey.selectedCalendarIDs.rawValue,
                    SettingsKey.selectedCalendarIDsByProvider.rawValue,
                    SettingsKey.eventStoreProvider.rawValue
                ]
                for await _ in settingsStore.changes(for: keys) {
                    await self.handleSettingsChange()
                }
            }
        }
    }

    public func reconcile(
        events: [EventModel],
        settings: NotificationPlanningSettings,
        now: Date
    ) async {
        guard !stopped else { return }
        generation &+= 1
        let currentGeneration = generation
        latestEvents = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        lastSettings = settings
        cancelDelayedTasks()
        let plans = NotificationPlanner.plan(events: events, settings: settings, now: now)
        scheduleDelayedActions(plans, generation: currentGeneration)
        await enqueueWrite {
            await self.performReconciliation(plans: plans, generation: currentGeneration)
        }
    }

    /// Calendar refreshes can update the snapshot without changing plan identities. Delayed
    /// actions read this latest value when they become due.
    public func updateEvents(_ events: [EventModel]) {
        latestEvents = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Invalidates every delayed action generation. Calendar/provider changes can change
    /// both eligibility and the event snapshot, so no old task is allowed to fire.
    public func invalidateAutoJoin() {
        generation &+= 1
        cancelDelayedTasks()
        delayedPlanKinds.removeAll()
    }

    private func handleSettingsChange() async {
        guard !stopped, let settingsStore, var settings = lastSettings else { return }
        generation &+= 1
        cancelDelayedTasks()
        delayedPlanKinds.removeAll()
        settings.automaticJoinEnabled = settingsStore.value(for: .automaticEventJoin)
        settings.automaticJoinOffset = settingsStore.value(for: .automaticEventJoinTime)
        settings.alertPresentationStyle = settingsStore.value(for: .alertPresentationStyle)
        let provider = settingsStore.value(for: .eventStoreProvider)
        let byProvider = settingsStore.value(for: .selectedCalendarIDsByProvider)
        let selected = byProvider[provider.rawValue] ?? settingsStore.value(for: .selectedCalendarIDs)
        settings.selectedCalendarIDs = Set(selected)
        settings.respectSelectedCalendars = true
        lastSettings = settings
        await reconcile(
            events: Array(latestEvents.values),
            settings: settings,
            now: clock.now
        )
    }

    public func retryDueActions(now: Date) async {
        guard !stopped, let settings = lastSettings else { return }
        let retryGeneration = self.generation
        for event in latestEvents.values {
            guard !stopped, self.generation == retryGeneration else { return }
            if settings.fullScreenEnabled {
                let processedRecords = actionRunner?.processedRecords(for: .fullScreen)
                    ?? settingsStore.map {
                        ProcessedActionStore(store: $0, kind: .fullScreen).records
                    } ?? []
                let decision = EventActionPolicy.decision(
                    for: .fullScreen,
                    event: event,
                    now: now,
                    actionTime: Double(settings.fullScreenOffset.seconds),
                    isScreenLocked: actionRunner?.isScreenLocked == true,
                    processedRecords: processedRecords,
                    fullScreenForEventsWithoutMeetingLink: settings.fullScreenForEventsWithoutMeetingLink
                )
                let islandAlert = settings.alertPresentationStyle == .island && alertPresenter != nil
                let eligible = !settings.dismissedEventIDs.contains(event.id)
                    && !settings.dismissedEvents.contains(where: { $0.id == event.id })
                    && (!settings.respectSelectedCalendars || settings.selectedCalendarIDs.contains(event.calendar.id))
                if islandAlert {
                    if eligible, decision == .run, let presenter = alertPresenter {
                        await presenter.present(event: event, kind: .fullScreen)
                        recordProcessedFullScreenDelivery(event: event, now: clock.now)
                    }
                } else if decision == .run {
                    _ = await actionRunner?.perform(
                        kind: .fullScreen,
                        event: event,
                        actionTime: Double(settings.fullScreenOffset.seconds),
                        now: now,
                        fullScreenForEventsWithoutMeetingLink: settings.fullScreenForEventsWithoutMeetingLink
                    )
                }
            }
            if settings.automaticJoinEnabled {
                let processedRecords = actionRunner?.processedRecords(for: .autoJoin)
                    ?? settingsStore.map {
                        ProcessedActionStore(store: $0, kind: .autoJoin).records
                    } ?? []
                let liveNow = max(now, clock.now)
                let decision = EventActionPolicy.decision(
                    for: .autoJoin,
                    event: event,
                    now: liveNow,
                    actionTime: Double(settings.automaticJoinOffset.seconds),
                    isScreenLocked: actionRunner?.isScreenLocked == true,
                    processedRecords: processedRecords
                )
                if decision == .run {
                    let beforeOpen = makeAutoJoinBeforeOpenGate(
                        eventAtFire: event,
                        actionTime: Double(settings.automaticJoinOffset.seconds),
                        actionGeneration: retryGeneration,
                        referenceNow: now
                    )
                    _ = await actionRunner?.perform(
                        kind: .autoJoin,
                        event: event,
                        actionTime: Double(settings.automaticJoinOffset.seconds),
                        now: liveNow,
                        revalidateAutoJoin: settingsStore != nil,
                        currentEvent: event,
                        eligibleEventIDs: Set(latestEvents.keys),
                        beforeOpen: beforeOpen
                    )
                }
            }
            if settings.eventStartScriptEnabled, settings.eventStartScriptLocation != nil {
                let processedRecords = actionRunner?.processedRecords(for: .eventStartScript)
                    ?? settingsStore.map {
                        ProcessedActionStore(store: $0, kind: .eventStartScript).records
                    } ?? []
                let decision = EventActionPolicy.decision(
                    for: .startScript,
                    event: event,
                    now: now,
                    actionTime: Double(settings.eventStartScriptOffset.seconds),
                    isScreenLocked: actionRunner?.isScreenLocked == true,
                    processedRecords: processedRecords
                )
                if decision == .run {
                    _ = await actionRunner?.perform(
                        kind: .startScript,
                        event: event,
                        actionTime: Double(settings.eventStartScriptOffset.seconds),
                        now: now
                    )
                }
            }
        }
    }

    @discardableResult
    public func snooze(
        event: EventModel,
        action: NotificationEventTimeAction,
        now: Date = Date(),
        title: String? = nil
    ) async -> Bool {
        await SnoozeService(sink: sink).snooze(event: event, action: action, now: now, title: title)
    }

    public func clearDeliveredNotifications(
        startReminderEnabled: Bool,
        selectedCalendarCount: Int,
        nextEvent: EventModel?
    ) async {
        guard !stopped, startReminderEnabled, selectedCalendarCount > 0, nextEvent == nil else { return }
        sink.removeAllDelivered()
    }

    public func clearDeliveredNotifications(
        events: [EventModel],
        settings: NotificationPlanningSettings,
        selectedCalendarIDs: [String],
        now: Date,
        calendar: Calendar = .current,
        farEventThresholdEnabled: Bool = false,
        farEventThresholdMinutes: Int = 60
    ) async {
        let selection = EventSelectionSettings(dismissedEvents: settings.dismissedEvents)
        var next = EventSelection.nextEvent(
            from: events,
            settings: selection,
            now: now,
            calendar: calendar
        )
        if farEventThresholdEnabled, let event = next,
           event.startDate.timeIntervalSince(now) >= Double(farEventThresholdMinutes * 60) {
            next = nil
        }
        await clearDeliveredNotifications(
            startReminderEnabled: settings.startReminderEnabled,
            selectedCalendarCount: selectedCalendarIDs.count,
            nextEvent: next
        )
    }

    public func stop() async {
        stopped = true
        generation &+= 1
        settingsObservationTask?.cancel()
        settingsObservationTask = nil
        cancelDelayedTasks()
        delayedPlanKinds.removeAll()
        // Pending OS requests are deliberately not removed during termination.
    }

    private func enqueueWrite(_ operation: @escaping @Sendable () async -> Void) async {
        let previous = writeTail
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        writeTail = task
        await task.value
    }

    private func performReconciliation(plans: [PlannedNotification], generation: UInt64) async {
        guard self.generation == generation, !stopped else { return }
        let pending = await sink.pendingRequests()
        guard self.generation == generation, !stopped else { return }
        let desiredIdentifiers = Set(plans.map(\.requestIdentifier))
        var removals = NotificationReconciliation.staleOwnedIdentifiers(
            pendingIdentifiers: Set(pending.map(\.identifier)),
            desiredIdentifiers: desiredIdentifiers
        )
        let pendingByIdentifier = Dictionary(pending.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        var additions: [UNNotificationRequest] = []
        for plan in plans {
            guard let existing = pendingByIdentifier[plan.requestIdentifier] else {
                additions.append(NotificationRequestFactory.request(for: plan, now: clock.now))
                continue
            }
            if !NotificationRequestFactory.matches(plan, existing) {
                removals.append(plan.requestIdentifier)
                additions.append(NotificationRequestFactory.request(for: plan, now: clock.now))
            }
        }
        removals = Array(Set(removals)).sorted()
        if !removals.isEmpty { sink.removePending(identifiers: removals) }
        for request in additions {
            guard self.generation == generation, !stopped else { return }
            do {
                try await sink.add(request)
            } catch {
                // One failed add must not prevent the remaining plans from being written.
            }
        }
    }

    private func scheduleDelayedActions(_ plans: [PlannedNotification], generation: UInt64) {
        let islandAlerts = alertPresenter != nil
            && (lastSettings?.alertPresentationStyle ?? .island) == .island
        for plan in plans {
            let isReminder = plan.kind == .start || plan.kind == .end
            guard plan.kind == .fullScreen || plan.kind == .autoJoin || plan.kind == .eventStartScript
                    || (islandAlerts && isReminder) else {
                continue
            }
            let identifier = plan.requestIdentifier
            delayedPlanKinds[identifier] = plan.kind
            let task = Task { @MainActor [self] in
                do {
                    // Fire dates are absolute. Reconciliation may happen long before the
                    // event, so a stale relative trigger must not move the action later.
                    let remaining = plan.fireDate.timeIntervalSince(self.clock.now)
                    if remaining > 0 {
                        try await sleeper.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                    }
                } catch {
                    return
                }
                guard self.generation == generation, !self.stopped,
                      let event = self.latestEvents[plan.eventID] else { return }
                let eventAtFire = event
                if islandAlerts && (isReminder || plan.kind == .fullScreen) {
                    if let presenter = self.alertPresenter,
                       self.isAlertCurrentlyEligible(plan: plan, event: eventAtFire) {
                        await presenter.present(event: eventAtFire, kind: plan.kind)
                        if plan.kind == .fullScreen {
                            self.recordProcessedFullScreenDelivery(event: eventAtFire, now: self.clock.now)
                        }
                    }
                    // Island eligibility is terminal for reminder/fullscreen plans. In
                    // particular, a failed Island check must never open a fullscreen overlay.
                    if self.generation == generation {
                        self.delayedTasks.removeValue(forKey: identifier)
                        self.delayedPlanKinds.removeValue(forKey: identifier)
                    }
                    return
                }
                let kind: EventActionKind
                switch plan.kind {
                case .fullScreen: kind = .fullScreen
                case .autoJoin: kind = .autoJoin
                case .eventStartScript: kind = .startScript
                case .start, .end: return
                }
                let beforeOpen: (@MainActor () -> Bool)?
                if kind == .autoJoin {
                    beforeOpen = self.makeAutoJoinBeforeOpenGate(
                        eventAtFire: eventAtFire,
                        actionTime: Double(plan.offset),
                        actionGeneration: self.generation
                    )
                } else {
                    beforeOpen = nil
                }
                _ = await self.actionRunner?.perform(
                    kind: kind,
                    event: eventAtFire,
                    actionTime: Double(plan.offset),
                    now: self.clock.now,
                    fullScreenForEventsWithoutMeetingLink: self.lastSettings?.fullScreenForEventsWithoutMeetingLink ?? false,
                    revalidateAutoJoin: kind == .autoJoin && self.settingsStore != nil,
                    currentEvent: eventAtFire,
                    eligibleEventIDs: Set(self.latestEvents.keys),
                    beforeOpen: beforeOpen
                )
                if self.generation == generation {
                    self.delayedTasks.removeValue(forKey: identifier)
                    self.delayedPlanKinds.removeValue(forKey: identifier)
                }
            }
            delayedTasks[identifier] = task
        }
    }

    private func makeAutoJoinBeforeOpenGate(
        eventAtFire: EventModel,
        actionTime: TimeInterval,
        actionGeneration: UInt64,
        referenceNow: Date = .distantPast
    ) -> (@MainActor () -> Bool) {
        let eventID = eventAtFire.id
        return { [weak self] in
            guard let self, !Task.isCancelled,
                  self.generation == actionGeneration, !self.stopped else { return false }
            guard let runner = self.actionRunner else { return false }
            let liveNow = max(referenceNow, self.clock.now)
            if self.settingsStore != nil {
                guard runner.canOpenAutoJoin(
                    event: eventAtFire,
                    actionTime: actionTime,
                    now: liveNow
                ) else { return false }
            }
            guard let liveEvent = self.latestEvents[eventID],
                  liveEvent.id == eventAtFire.id,
                  liveEvent.lastModifiedDate == eventAtFire.lastModifiedDate,
                  liveEvent.meetingLink?.url == eventAtFire.meetingLink?.url,
                  eventAtFire.meetingLink == nil || liveEvent.meetingLink != nil else {
                return false
            }
            return true
        }
    }

    private func recordProcessedFullScreenDelivery(event: EventModel, now: Date) {
        if let store = settingsStore {
            ProcessedActionStore(store: store, kind: .fullScreen).record(event, now: now)
        } else {
            actionRunner?.recordProcessed(event: event, kind: .fullScreen, now: now)
        }
    }

    private func isAlertCurrentlyEligible(plan: PlannedNotification, event: EventModel) -> Bool {
        guard let settings = lastSettings,
              event.endDate > clock.now,
              actionRunner?.isScreenLocked != true,
              !settings.dismissedEventIDs.contains(event.id),
              !settings.dismissedEvents.contains(where: { $0.id == event.id }),
              !settings.respectSelectedCalendars || settings.selectedCalendarIDs.contains(event.calendar.id) else {
            return false
        }
        switch plan.kind {
        case .start: return settings.startReminderEnabled
        case .end: return settings.endReminderEnabled
        case .fullScreen: return settings.fullScreenEnabled
        case .autoJoin, .eventStartScript: return false
        }
    }

    private func cancelDelayedTasks() {
        for task in delayedTasks.values { task.cancel() }
        delayedTasks.removeAll()
        delayedPlanKinds.removeAll()
    }
}

@MainActor
public protocol ScreenLockState: AnyObject {
    var isScreenLocked: Bool { get }
}

@MainActor
public final class InMemoryScreenLockState: ScreenLockState {
    public private(set) var isScreenLocked: Bool

    public init(isScreenLocked: Bool = false) {
        self.isScreenLocked = isScreenLocked
    }

    public func setLocked(_ locked: Bool) {
        isScreenLocked = locked
    }
}

@MainActor
public protocol AlertPresenting: AnyObject {
    func present(event: EventModel, kind: NotificationKind) async
}

public extension AlertPresenting {
    func present(event: EventModel) async {
        await present(event: event, kind: .start)
    }
}

@MainActor
public protocol FullscreenPresenting: AnyObject, Sendable {
    func present(event: EventModel) async
}

public extension FullscreenPresenting {
    func present(event: EventModel, kind: NotificationKind) async {
        await present(event: event)
    }
}

@MainActor
public final class NotificationActionRunner {
    private let store: any SettingsStore
    private let dismissalStore: DismissalStore
    private let opener: SystemMeetingOpener?
    private let scriptRunner: (any ScriptRunning)?
    private let messageCenter: any AppMessageCenter
    private let screenLock: any ScreenLockState
    private let fullscreenPresenter: (any FullscreenPresenting)?

    public init(
        store: any SettingsStore,
        dismissalStore: DismissalStore? = nil,
        opener: SystemMeetingOpener? = nil,
        scriptRunner: (any ScriptRunning)? = nil,
        messageCenter: (any AppMessageCenter)? = nil,
        screenLock: (any ScreenLockState)? = nil,
        fullscreenPresenter: (any FullscreenPresenting)? = nil
    ) {
        self.store = store
        self.dismissalStore = dismissalStore ?? DismissalStore(store: store)
        self.opener = opener
        self.scriptRunner = scriptRunner
        self.messageCenter = messageCenter ?? SystemAppMessageCenter()
        self.screenLock = screenLock ?? InMemoryScreenLockState()
        self.fullscreenPresenter = fullscreenPresenter ?? SystemFullscreenPresenter()
    }

    public var isScreenLocked: Bool { screenLock.isScreenLocked }

    @discardableResult
    public func perform(
        kind: EventActionKind,
        event: EventModel,
        actionTime: TimeInterval,
        now: Date,
        fullScreenForEventsWithoutMeetingLink: Bool = false,
        revalidateAutoJoin: Bool = false,
        currentEvent: EventModel? = nil,
        eligibleEventIDs: Set<String>? = nil,
        beforeOpen: (@MainActor () -> Bool)? = nil,
        canOpen: (@MainActor () -> Bool)? = nil
    ) async -> Bool {
        let openGate = beforeOpen ?? canOpen
        guard !dismissalStore.contains(eventID: event.id) else { return false }
        let notificationKind: NotificationKind
        switch kind {
        case .fullScreen: notificationKind = .fullScreen
        case .autoJoin: notificationKind = .autoJoin
        case .startScript: notificationKind = .eventStartScript
        }
        let processedStore = ProcessedActionStore(store: store, kind: notificationKind)
        let decision = EventActionPolicy.decision(
            for: kind,
            event: event,
            now: now,
            actionTime: actionTime,
            isScreenLocked: screenLock.isScreenLocked,
            processedRecords: processedStore.records,
            fullScreenForEventsWithoutMeetingLink: fullScreenForEventsWithoutMeetingLink
        )
        guard case .run = decision else { return false }
        let eventToOpen = currentEvent ?? event
        if kind == .autoJoin && revalidateAutoJoin,
           !isAutoJoinEligible(
               event: eventToOpen,
               originalEvent: event,
               actionTime: actionTime,
               now: now,
               eligibleEventIDs: eligibleEventIDs,
               processedRecords: processedStore.records
           ) {
            return false
        }

        switch kind {
        case .autoJoin:
            if eventToOpen.meetingLink == nil {
                // No-link auto-join is a deduplication event, not an opening side effect.
                guard openGate?() ?? true else { return false }
                processedStore.record(eventToOpen, now: now)
                return true
            }
            guard let opener else { return false }
            // This check is intentionally adjacent to the URL opening: settings or the
            // calendar snapshot may have changed while earlier policy work was running.
            guard !revalidateAutoJoin || isAutoJoinEligible(
                event: eventToOpen,
                originalEvent: event,
                actionTime: actionTime,
                now: now,
                eligibleEventIDs: eligibleEventIDs,
                processedRecords: processedStore.records
            ) else { return false }
            let opened = await opener.open(event: eventToOpen, beforeOpen: openGate)
            guard opened else { return false }
        case .fullScreen:
            guard let fullscreenPresenter else { return false }
            await fullscreenPresenter.present(event: event, kind: .fullScreen)
        case .startScript:
            guard let scriptRunner else { return false }
            do {
                try await scriptRunner.run(eventStart: event)
            } catch let error as ScriptRunnerError where error == .reported {
                return false
            } catch {
                await messageCenter.present(.scriptFailure(error.localizedDescription))
                return false
            }
        }
        processedStore.record(kind == .autoJoin ? eventToOpen : event, now: now)
        return true
    }

    public func processedRecords(for kind: NotificationKind) -> [ProcessedEventRecord] {
        ProcessedActionStore(store: store, kind: kind).records
    }

    public func recordProcessed(event: EventModel, kind: NotificationKind, now: Date) {
        ProcessedActionStore(store: store, kind: kind).record(event, now: now)
    }

    /// Live auto-join eligibility used by delayed and script-interrupted opens. This
    /// reads the current store and lock rather than a planning-time snapshot.
    public func canOpenAutoJoin(event: EventModel, actionTime: TimeInterval, now: Date) -> Bool {
        let processedStore = ProcessedActionStore(store: store, kind: .autoJoin)
        return isAutoJoinEligible(
            event: event,
            originalEvent: event,
            actionTime: actionTime,
            now: now,
            eligibleEventIDs: nil,
            processedRecords: processedStore.records
        )
    }

    private func isAutoJoinEligible(
        event: EventModel,
        originalEvent: EventModel,
        actionTime: TimeInterval,
        now: Date,
        eligibleEventIDs: Set<String>?,
        processedRecords: [ProcessedEventRecord]
    ) -> Bool {
        guard store.value(for: .automaticEventJoin),
              !screenLock.isScreenLocked,
              !dismissalStore.contains(eventID: event.id),
              eligibleEventIDs?.contains(event.id) ?? true,
              event.id == originalEvent.id,
              event.lastModifiedDate == originalEvent.lastModifiedDate,
              event.meetingLink?.url == originalEvent.meetingLink?.url,
              !processedRecords.contains(where: {
                  $0.id == event.id && $0.lastModifiedDate == event.lastModifiedDate && now < $0.eventEndDate
              })
        else { return false }

        let provider = store.value(for: .eventStoreProvider)
        let byProvider = store.value(for: .selectedCalendarIDsByProvider)
        let selected = byProvider[provider.rawValue] ?? store.value(for: .selectedCalendarIDs)
        guard selected.contains(event.calendar.id) else { return false }

        if event.isAllDay {
            return event.startDate <= now && now < event.endDate
        }
        let lower = event.startDate.addingTimeInterval(-actionTime)
        let upper = event.startDate.addingTimeInterval(15)
        return now > lower && now <= upper
    }
}

@MainActor
public final class SnoozeService {
    private let sink: any NotificationRequestSink

    public init(sink: any NotificationRequestSink) {
        self.sink = sink
    }

    @discardableResult
    public func snooze(
        event: EventModel,
        action: NotificationEventTimeAction,
        now: Date = Date(),
        title: String? = nil
    ) async -> Bool {
        let request = NotificationRequestFactory.snoozeRequest(
            event: event,
            action: action,
            now: now,
            title: title
        )
        // Adding the same identifier replaces the pending snooze atomically. If the
        // write fails, the previous request and the open alert are left untouched.
        do {
            try await sink.add(request)
            return true
        } catch {
            return false
        }
    }

    /// Rewrites only the pending snooze request, preserving its original deadline and
    /// all plan/delivered notifications. When `authoritativeInventory` is `false` (for example,
    /// after an offline restart or failed calendar refresh), a snooze whose event is absent is
    /// kept at its original deadline with a redacted title until a successful refresh confirms
    /// whether the event still exists.
    public func rewritePendingTitles(
        events: [EventModel],
        authoritativeInventory: Bool = true,
        redactedTitle: String = "Meeting",
        now: Date = Date(),
        titleFor: (EventModel) -> String
    ) async {
        let pending = await sink.pendingRequests()
        for request in pending where request.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier {
            guard let eventID = request.content.userInfo["eventID"] as? String else {
                continue
            }
            let updatedTitle: String
            if let event = events.first(where: { $0.id == eventID }) {
                updatedTitle = titleFor(event)
            } else if authoritativeInventory {
                // Cancel orphaned snoozes whose calendar or event was confirmed removed so private titles never leak.
                sink.removePending(identifiers: [request.identifier])
                continue
            } else {
                // Provider is offline or stale: keep the original deadline, but redact the title until confirmed.
                updatedTitle = redactedTitle
            }

            guard let trigger = Self.preservedTrigger(for: request, now: now) else {
                sink.removePending(identifiers: [request.identifier])
                continue
            }
            guard request.content.title != updatedTitle,
                  let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
                continue
            }
            content.title = updatedTitle
            let replacement = UNNotificationRequest(
                identifier: request.identifier,
                content: content,
                trigger: trigger
            )
            do {
                try await sink.add(replacement)
            } catch {
                // A failed title rewrite must not remove the existing snooze request.
                continue
            }
        }
    }

    private static func preservedTrigger(
        for request: UNNotificationRequest,
        now: Date
    ) -> UNNotificationTrigger? {
        if let deadlineTimestamp = request.content.userInfo["snoozeFireDate"] as? Double {
            let remaining = Date(timeIntervalSince1970: deadlineTimestamp).timeIntervalSince(now)
            guard remaining > 0 else { return nil }
            return UNTimeIntervalNotificationTrigger(
                timeInterval: max(remaining, 0.5),
                repeats: false
            )
        }
        return request.trigger
    }
}

public enum NotificationResponseAction: Equatable, Sendable {
    case join
    case dismiss
    case snooze(NotificationEventTimeAction)
}

@MainActor
public final class NotificationResponseRouter {
    private let opener: SystemMeetingOpener?
    private let snoozeService: SnoozeService
    private let dismissalStore: DismissalStore
    private let titleProvider: ((EventModel) -> String)?
    private let nowProvider: @MainActor () -> Date
    private let joinHandler: (@MainActor (EventModel) async -> Void)?

    public init(
        opener: SystemMeetingOpener? = nil,
        snoozeService: SnoozeService,
        dismissalStore: DismissalStore,
        titleProvider: ((EventModel) -> String)? = nil,
        nowProvider: @escaping @MainActor () -> Date = Date.init,
        joinHandler: (@MainActor (EventModel) async -> Void)? = nil
    ) {
        self.opener = opener
        self.snoozeService = snoozeService
        self.dismissalStore = dismissalStore
        self.titleProvider = titleProvider
        self.nowProvider = nowProvider
        self.joinHandler = joinHandler
    }

    public static func parse(category: String, actionIdentifier: String) -> NotificationResponseAction? {
        guard category == NotificationActionIdentifiers.eventCategory
                || category == NotificationActionIdentifiers.snoozeEventCategory else { return nil }
        if actionIdentifier == UNNotificationDefaultActionIdentifier
            || actionIdentifier == NotificationActionIdentifiers.join {
            return .join
        }
        if actionIdentifier == NotificationActionIdentifiers.dismiss
            || actionIdentifier == UNNotificationDismissActionIdentifier { return .dismiss }
        guard let action = NotificationEventTimeAction(rawValue: actionIdentifier) else { return nil }
        return .snooze(action)
    }

    public func route(response: UNNotificationResponse, events: [EventModel]) async {
        let content = response.notification.request.content
        guard let eventID = content.userInfo["eventID"] as? String, !eventID.isEmpty,
              events.contains(where: { $0.id == eventID }) else { return }
        await route(
            category: content.categoryIdentifier,
            actionIdentifier: response.actionIdentifier,
            eventID: eventID,
            events: events
        )
    }

    public func route(
        category: String,
        actionIdentifier: String,
        eventID: String,
        events: [EventModel]
    ) async {
        guard !eventID.isEmpty, let event = events.first(where: { $0.id == eventID }),
              let action = Self.parse(category: category, actionIdentifier: actionIdentifier) else { return }
        switch action {
        case .join:
            if let joinHandler {
                await joinHandler(event)
            } else if event.endDate > nowProvider() {
                await opener?.open(event: event)
            }
        case .dismiss:
            dismissalStore.dismiss(event)
        case .snooze(let snoozeAction):
            await snoozeService.snooze(
                event: event,
                action: snoozeAction,
                now: nowProvider(),
                title: titleProvider?(event) ?? event.title ?? "Meeting"
            )
        }
    }
}
