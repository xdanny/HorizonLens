import AppKit
import Foundation
import HorizonLensCore
import HorizonLensProviders
import HorizonLensServices
import UserNotifications
import XCTest
@testable import HorizonLensApp

private final class Round3Clock: Clock, @unchecked Sendable {
    var now: Date
    init(now: Date) { self.now = now }
}

private final class Round3CalendarProvider: CalendarProvider, @unchecked Sendable {
    let id = CalendarProviderID.macOSEventKit
    let calendar = CalendarModel(title: "Work", id: "calendar", source: "Test")
    var events: [EventModel]
    var failFetches = false

    init(events: [EventModel], failFetches: Bool = false) {
        self.events = events
        self.failFetches = failFetches
    }
    func refreshSources() async {}
    func fetchCalendars() async throws -> [CalendarModel] {
        if failFetches { throw NSError(domain: "Offline", code: -1009) }
        return [calendar]
    }
    func fetchEvents(for calendars: [CalendarModel], from: Date, to: Date) async throws -> [EventModel] {
        if failFetches { throw NSError(domain: "Offline", code: -1009) }
        let ids = Set(calendars.map(\.id))
        return events.filter { ids.contains($0.calendar.id) }
    }
    func cancelPendingOperations() async {}
}

@MainActor
private final class Round3Workspace: WorkspaceOpening {
    var openedURLs: [URL] = []

    func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult {
        openedURLs.append(url)
        return .opened
    }
    func discoverHTTPSHandlers() -> [Browser] { [] }
    func isApplicationInstalled(bundleID: String) -> Bool { false }
    func shareEmail(recipients: [String], subject: String) async -> Bool { true }
}

@MainActor
private final class Round3MessageCenter: AppMessageCenter {
    var messages: [AppMessage] = []
    func present(_ message: AppMessage) async { messages.append(message) }
}

@MainActor
private final class Round3NotificationSink: NotificationRequestSink {
    var requests: [UNNotificationRequest] = []

    func pendingRequests() async -> [UNNotificationRequest] { requests }
    func add(_ request: UNNotificationRequest) async throws {
        requests.removeAll { $0.identifier == request.identifier }
        requests.append(request)
    }
    func removePending(identifiers: [String]) {
        requests.removeAll { identifiers.contains($0.identifier) }
    }
    func removeAllDelivered() {}
}

@MainActor
private final class Round3JoinScriptRunner: ScriptRunning {
    let onJoin: @MainActor () -> Void

    init(onJoin: @escaping @MainActor () -> Void) {
        self.onJoin = onJoin
    }

    func runJoinScript(ifConfigured event: EventModel) async throws {
        await Task.yield()
        onJoin()
        await Task.yield()
    }

    func run(eventStart event: EventModel) async throws {}
}

@MainActor
private final class Round3AlertPresenter: AlertPresenting {
    var presented: [(id: String, kind: NotificationKind)] = []

    func present(event: EventModel) async {
        presented.append((event.id, .start))
    }

    func present(event: EventModel, kind: NotificationKind) async {
        presented.append((event.id, kind))
    }
}

private func round3Event(
    id: String,
    start: Date,
    end: Date? = nil,
    title: String = "Secret"
) -> EventModel {
    EventModel(
        id: id,
        calendar: CalendarModel(title: "Work", id: "calendar", source: "Test"),
        title: title,
        meetingLink: MeetingLink(service: .googleMeet, url: URL(string: "https://meet.google.com/\(id)")!),
        startDate: start,
        endDate: end ?? start.addingTimeInterval(1800),
        attendees: [EventAttendee(name: "Current User", status: .accepted, isCurrentUser: true)]
    )
}

@MainActor
final class Round3ShipFixTests: XCTestCase {
    func testColdExplicitExpansionFromMatteBezelAndAlertOverItReachFullOpacity() async {
        let now = Date()
        let event = round3Event(id: "cold-click", start: now.addingTimeInterval(600), title: "Design Review")
        let settings = InMemorySettingsStore()
        settings.set(true, for: .useMatteBlackRestingNotch)
        settings.set(false, for: .hideIslandInFullScreen)
        settings.set(["calendar"], for: .selectedCalendarIDs)
        let clock = Round3Clock(now: now)
        let sink = Round3NotificationSink()
        let scheduler = NotificationScheduler(sink: sink, clock: clock, settingsStore: settings, observesSettings: false)
        let provider = Round3CalendarProvider(events: [event])
        let coordinator = CalendarCoordinator(provider: provider, selectedCalendarIDs: ["calendar"], clock: clock)
        let app = AppController(
            calendarCoordinator: coordinator,
            settings: settings,
            opener: SystemMeetingOpener(workspace: Round3Workspace(), messageCenter: Round3MessageCenter()),
            notificationScheduler: scheduler,
            snoozeService: SnoozeService(sink: sink),
            clock: clock
        )
        app.updateEventSnapshot([event])

        let controller = IslandWindowController(app: app)
        controller.start()
        defer { controller.stop() }
        try? await Task.sleep(nanoseconds: 100_000_000)

        // Cold explicit expansion (no prior hover) must reach alphaValue == 1.
        app.expandIsland(source: .explicit)
        try? await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertEqual(controller.panel.alphaValue, 1.0, accuracy: 0.01)
        XCTAssertEqual(controller.panel.frame.size, IslandGeometryResolver.expandedSize)

        // Alert presented over cold expansion must also remain fully opaque.
        app.presentIncomingAlert(for: event, kind: .start)
        try? await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertEqual(controller.panel.alphaValue, 1.0, accuracy: 0.01)
        XCTAssertEqual(controller.panel.frame.size, IslandGeometryResolver.alertSize)

        await app.stop()
    }

    func testUnlockRetryHonorsDisabledAutoJoinAndRelockDuringAsyncJoinScript() async {
        for mode in ["disableAutoJoin", "relockScreen"] {
            let now = Date()
            let event = round3Event(id: "unlock-\(mode)", start: now.addingTimeInterval(4))
            let settings = InMemorySettingsStore()
            settings.set(true, for: .automaticEventJoin)
            settings.set(.atStart, for: .automaticEventJoinTime)
            settings.set(true, for: .runJoinEventScript)
            settings.set(["calendar"], for: .selectedCalendarIDs)
            settings.set([EventStoreProvider.macOSEventKit.rawValue: ["calendar"]], for: .selectedCalendarIDsByProvider)

            let clock = Round3Clock(now: now)
            let workspace = Round3Workspace()
            let screenLock = InMemoryScreenLockState(isScreenLocked: true)
            let scriptRunner = Round3JoinScriptRunner {
                if mode == "disableAutoJoin" {
                    settings.set(false, for: .automaticEventJoin)
                } else {
                    screenLock.setLocked(true)
                }
            }
            let opener = SystemMeetingOpener(
                workspace: workspace,
                scriptRunner: scriptRunner,
                messageCenter: Round3MessageCenter(),
                runJoinScript: true
            )
            let sink = Round3NotificationSink()
            let runner = NotificationActionRunner(
                store: settings,
                opener: opener,
                scriptRunner: scriptRunner,
                messageCenter: Round3MessageCenter(),
                screenLock: screenLock
            )
            let scheduler = NotificationScheduler(
                sink: sink,
                actionRunner: runner,
                clock: clock,
                settingsStore: settings,
                observesSettings: false
            )
            let planning = NotificationPlanningSettings(
                startReminderEnabled: false,
                endReminderEnabled: false,
                automaticJoinEnabled: true,
                automaticJoinOffset: .atStart,
                selectedCalendarIDs: ["calendar"],
                respectSelectedCalendars: true
            )
            await scheduler.reconcile(events: [event], settings: planning, now: now)
            scheduler.updateEvents([event])

            screenLock.setLocked(false)
            await scheduler.retryDueActions(now: clock.now)

            XCTAssertTrue(workspace.openedURLs.isEmpty, "Unlock retry must not open when \(mode)")
            XCTAssertTrue(
                ProcessedActionStore(store: settings, kind: .autoJoin).records.isEmpty,
                "Unlock retry must not record processed when \(mode)"
            )
            await scheduler.stop()
        }
    }

    func testOrphanedSnoozeCancelledAndDotFormatUnifiedNotificationTitle() async {
        let now = Date()
        let event = round3Event(id: "secret-1", start: now.addingTimeInterval(1800), title: "Secret")
        let settings = InMemorySettingsStore()
        settings.set(["calendar"], for: .selectedCalendarIDs)
        settings.set(true, for: .joinEventNotification)
        let clock = Round3Clock(now: now)
        let sink = Round3NotificationSink()
        let snooze = SnoozeService(sink: sink)
        let scheduler = NotificationScheduler(sink: sink, clock: clock, settingsStore: settings, observesSettings: false)
        let provider = Round3CalendarProvider(events: [event])
        let coordinator = CalendarCoordinator(provider: provider, selectedCalendarIDs: ["calendar"], clock: clock)
        let app = AppController(
            calendarCoordinator: coordinator,
            settings: settings,
            opener: SystemMeetingOpener(workspace: Round3Workspace(), messageCenter: Round3MessageCenter()),
            notificationScheduler: scheduler,
            snoozeService: snooze,
            clock: clock
        )
        app.updateEventSnapshot([event])

        // 1) "Show a dot" applies one consistent "Meeting" title policy to BOTH planned & snooze requests.
        settings.set(.dot, for: .eventTitleFormat)
        await app.reconcileNotifications()
        _ = await app.snoozeEvent(event)
        let dotSnooze = sink.requests.first { $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier }
        let dotPlanned = sink.requests.first { $0.identifier != NotificationActionIdentifiers.snoozeRequestIdentifier }
        XCTAssertEqual(dotSnooze?.content.title, "Meeting")
        XCTAssertEqual(dotPlanned?.content.title, "Meeting")

        // 2) Snooze "Secret", remove its calendar so feed is empty, enable hideMeetingTitle -> orphaned snooze is removed.
        settings.set(.show, for: .eventTitleFormat)
        _ = await app.snoozeEvent(event)
        XCTAssertEqual(
            sink.requests.first { $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier }?.content.title,
            "Secret"
        )
        app.updateEventSnapshot([])
        settings.set(true, for: .hideMeetingTitle)
        await app.reconcileNotifications()
        XCTAssertNil(sink.requests.first { $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier })

        await app.stop()
    }

    func testOfflineRestartPreservesSnoozeDeadlineAndRedactsTitleUntilConfirmed() async {
        let start = Date()
        let event = round3Event(id: "offline-snooze-1", start: start.addingTimeInterval(1800), title: "Confidential Board Sync")
        let sink = Round3NotificationSink()
        let initialSnooze = SnoozeService(sink: sink)
        let snoozed = await initialSnooze.snooze(
            event: event,
            action: .snooze5Minutes,
            now: start,
            title: "Confidential Board Sync"
        )
        XCTAssertTrue(snoozed)

        // Simulate app restart 2 minutes later while the calendar provider is offline.
        let restartTime = start.addingTimeInterval(120)
        let settings = InMemorySettingsStore()
        settings.set(["calendar"], for: .selectedCalendarIDs)
        let clock = Round3Clock(now: restartTime)
        let offlineProvider = Round3CalendarProvider(events: [event], failFetches: true)
        let coordinator = CalendarCoordinator(
            provider: offlineProvider,
            selectedCalendarIDs: ["calendar"],
            clock: clock,
            refreshThrottle: 0
        )
        let scheduler = NotificationScheduler(sink: sink, clock: clock, settingsStore: settings, observesSettings: false)
        let app = AppController(
            calendarCoordinator: coordinator,
            settings: settings,
            opener: SystemMeetingOpener(workspace: Round3Workspace(), messageCenter: Round3MessageCenter()),
            notificationScheduler: scheduler,
            snoozeService: SnoozeService(sink: sink),
            clock: clock
        )

        await app.refresh()
        XCTAssertTrue(app.providerHealth.isStale)

        // Pending snooze must be preserved with its original 180 s remaining deadline and a redacted title.
        let offlineRequest = sink.requests.first { $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier }
        XCTAssertNotNil(offlineRequest, "Offline restart must not delete a pending snooze")
        XCTAssertEqual(offlineRequest?.content.title, "Meeting")
        let remaining = (offlineRequest?.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval ?? 0
        XCTAssertEqual(remaining, 180, accuracy: 0.5, "Original snooze deadline must be preserved")

        // When provider comes back online 30 s later and confirms the event still exists, title restores with 150 s left.
        clock.now = restartTime.addingTimeInterval(30)
        offlineProvider.failFetches = false
        await app.refresh()
        XCTAssertFalse(app.providerHealth.isStale)
        let restoredRequest = sink.requests.first { $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier }
        XCTAssertEqual(restoredRequest?.content.title, "Confidential Board Sync")
        let restoredRemaining = (restoredRequest?.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval ?? 0
        XCTAssertEqual(restoredRemaining, 150, accuracy: 0.5)

        // When a subsequent authoritative refresh confirms the event was deleted, the snooze is cancelled.
        offlineProvider.events = []
        await app.refresh()
        XCTAssertNil(sink.requests.first { $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier })

        await app.stop()
    }

    func testEndReminderReturnDoesNotJoinAndEndedNotificationJoinBlocked() async {
        let now = Date()
        let event = round3Event(id: "end-1", start: now.addingTimeInterval(-1700), end: now.addingTimeInterval(100))
        let settings = InMemorySettingsStore()
        let clock = Round3Clock(now: now)
        let workspace = Round3Workspace()
        let opener = SystemMeetingOpener(workspace: workspace, messageCenter: Round3MessageCenter())
        let sink = Round3NotificationSink()
        let scheduler = NotificationScheduler(sink: sink, clock: clock, settingsStore: settings, observesSettings: false)
        let provider = Round3CalendarProvider(events: [event])
        let coordinator = CalendarCoordinator(provider: provider, selectedCalendarIDs: ["calendar"], clock: clock)
        let app = AppController(
            calendarCoordinator: coordinator,
            settings: settings,
            opener: opener,
            notificationScheduler: scheduler,
            snoozeService: SnoozeService(sink: sink),
            clock: clock
        )
        app.updateEventSnapshot([event])
        app.presentIncomingAlert(for: event, kind: .end)

        let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.app = app
        let returnKey = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 36
        )!
        panel.keyDown(with: returnKey)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(workspace.openedURLs.isEmpty, "Return must not execute hidden Join on an .end reminder")

        // Advance past event end; stale notification Join must also open zero URLs.
        clock.now = event.endDate.addingTimeInterval(1)
        let router = NotificationResponseRouter(
            opener: opener,
            snoozeService: SnoozeService(sink: Round3NotificationSink()),
            dismissalStore: DismissalStore(store: settings),
            nowProvider: { clock.now },
            joinHandler: { event in await app.join(event) }
        )
        await router.route(
            category: NotificationActionIdentifiers.eventCategory,
            actionIdentifier: NotificationActionIdentifiers.join,
            eventID: event.id,
            events: [event]
        )
        XCTAssertTrue(workspace.openedURLs.isEmpty, "Notification Join must not open an ended meeting")
        await app.stop()
    }

    func testDismissedIslandFullScreenAlertNotReplayedOnUnlockAndSymbolValid() async {
        // Verify the SF Symbol resolves live against AppKit.
        XCTAssertNotNil(NSImage(systemSymbolName: "calendar.badge.exclamationmark", accessibilityDescription: nil))

        let now = Date()
        let event = round3Event(id: "island-fs", start: now.addingTimeInterval(30))
        let settings = InMemorySettingsStore()
        settings.set(true, for: .fullscreenNotification)
        settings.set(.minuteBefore, for: .fullscreenNotificationTime)
        settings.set(.island, for: .alertPresentationStyle)
        settings.set(["calendar"], for: .selectedCalendarIDs)

        let clock = Round3Clock(now: now)
        let screenLock = InMemoryScreenLockState(isScreenLocked: false)
        let presenter = Round3AlertPresenter()
        let sink = Round3NotificationSink()
        let runner = NotificationActionRunner(
            store: settings,
            opener: SystemMeetingOpener(workspace: Round3Workspace(), messageCenter: Round3MessageCenter()),
            messageCenter: Round3MessageCenter(),
            screenLock: screenLock
        )
        let scheduler = NotificationScheduler(
            sink: sink,
            actionRunner: runner,
            clock: clock,
            alertPresenter: presenter,
            settingsStore: settings,
            observesSettings: false
        )
        let planning = NotificationPlanningSettings(
            startReminderEnabled: false,
            endReminderEnabled: false,
            fullScreenEnabled: true,
            fullScreenOffset: .minuteBefore,
            alertPresentationStyle: .island,
            selectedCalendarIDs: ["calendar"],
            respectSelectedCalendars: true
        )
        await scheduler.reconcile(events: [event], settings: planning, now: now)
        scheduler.updateEvents([event])

        await scheduler.retryDueActions(now: clock.now)
        XCTAssertEqual(presenter.presented.count, 1)
        // Transient dismissal preserves FR-103 (empty DismissalStore), yet unlock must not replay.
        XCTAssertTrue(DismissalStore(store: settings).records.isEmpty)

        screenLock.setLocked(true)
        screenLock.setLocked(false)
        await scheduler.retryDueActions(now: clock.now)
        XCTAssertEqual(presenter.presented.count, 1, "Dismissed Island alert must not replay on unlock")
        await scheduler.stop()
    }
}
