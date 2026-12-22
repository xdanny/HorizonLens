import AppKit
@preconcurrency import Carbon
import Foundation
import HorizonLensCore
import HorizonLensProviders
import HorizonLensServices
import Network
import UserNotifications
import XCTest
@testable import HorizonLensApp

private final class Pass2BTestClock: Clock, @unchecked Sendable {
    var now: Date
    init(now: Date) { self.now = now }
}

private final class Pass2BCalendarProvider: CalendarProvider, @unchecked Sendable {
    let id = CalendarProviderID.macOSEventKit
    let calendar = CalendarModel(title: "Work", id: "calendar", source: "Test")
    let events: [EventModel]

    init(events: [EventModel]) { self.events = events }
    func refreshSources() async {}
    func fetchCalendars() async throws -> [CalendarModel] { [calendar] }
    func fetchEvents(for calendars: [CalendarModel], from: Date, to: Date) async throws -> [EventModel] {
        events
    }
    func cancelPendingOperations() async {}
}

@MainActor
private final class Pass2BWorkspace: WorkspaceOpening {
    var calls: [WorkspaceCall] = []
    var results: [WorkspaceOpenResult] = []

    func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult {
        calls.append(WorkspaceCall(url: url, destination: destination))
        return results.isEmpty ? .opened : results.removeFirst()
    }
    func discoverHTTPSHandlers() -> [Browser] { [] }
    func isApplicationInstalled(bundleID: String) -> Bool { false }
    func shareEmail(recipients: [String], subject: String) async -> Bool { true }
}

private struct WorkspaceCall: Equatable, Sendable {
    let url: URL
    let destination: OpeningDestination
}

@MainActor
private final class Pass2BMessageCenter: AppMessageCenter {
    var messages: [AppMessage] = []
    func present(_ message: AppMessage) async { messages.append(message) }
}

@MainActor
private final class Pass2BNotificationSink: NotificationRequestSink {
    var requests: [UNNotificationRequest] = []
    var addAttempts = 0
    var failAdds = false

    func pendingRequests() async -> [UNNotificationRequest] { requests }

    func add(_ request: UNNotificationRequest) async throws {
        addAttempts += 1
        if failAdds { throw NSError(domain: "Pass2BNotificationSink", code: 1) }
        requests.removeAll { $0.identifier == request.identifier }
        requests.append(request)
    }

    func removePending(identifiers: [String]) {
        requests.removeAll { identifiers.contains($0.identifier) }
    }

    func removeAllDelivered() {}
}

@MainActor
private final class Pass2BManualSleeper: NotificationSleeping {
    private var sleepCount = 0
    private var sleepCursor = 0
    private var releases: [CheckedContinuation<Void, Error>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func sleep(nanoseconds: UInt64) async throws {
        sleepCount += 1
        for waiter in waiters { waiter.resume(returning: ()) }
        waiters.removeAll()
        try await withCheckedThrowingContinuation { releases.append($0) }
    }

    func waitForSleep() async {
        if sleepCursor < sleepCount {
            sleepCursor += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func releaseAll() {
        for release in releases { release.resume() }
        releases.removeAll()
    }
}

@MainActor
private final class Pass2BScriptRunner: ScriptRunning {
    var joinCalls: [String] = []
    var onJoin: (@MainActor () async -> Void)?

    func run(eventStart event: EventModel) async throws {}

    func runJoinScript(ifConfigured event: EventModel) async throws {
        joinCalls.append(event.id)
        if let onJoin { await onJoin() }
    }
}

@MainActor
private final class Pass2BFullscreenPresenter: FullscreenPresenting {
    var eventIDs: [String] = []
    func present(event: EventModel) async { eventIDs.append(event.id) }
}

@MainActor
private final class Pass2BNetwork: NetworkPathObserving {
    func start(handler: @escaping @MainActor (NWPath.Status) -> Void) {}
    func stop() {}
}

@MainActor
private final class Pass2BLifecycleHandler: LifecycleEventHandling {
    var events: [LifecycleEvent] = []
    var onUnlock: (() async -> Void)?

    func handle(_ event: LifecycleEvent) async {
        events.append(event)
        if event == .screenUnlocked, let onUnlock { await onUnlock() }
    }
}

@MainActor
private final class Pass2BCarbonRegistration: GlobalHotkeyRegistration {}

@MainActor
private final class Pass2BCarbonAdapter: GlobalHotkeyCarbonAdapting {
    var failNextRegistration = false
    var registerCount = 0

    func installEventHandler(context: UnsafeMutableRawPointer?) throws {}
    func removeEventHandler() throws {}

    func registerHotKey(_ shortcut: GlobalHotkey, id: UInt32) throws -> any GlobalHotkeyRegistration {
        registerCount += 1
        if failNextRegistration {
            failNextRegistration = false
            throw GlobalHotkeyCarbonError(operation: "register", status: -36)
        }
        return Pass2BCarbonRegistration()
    }

    func unregisterHotKey(_ registration: any GlobalHotkeyRegistration) throws {}
}

private struct Pass2BFixture {
    let app: AppController
    let settings: InMemorySettingsStore
    let clock: Pass2BTestClock
    let workspace: Pass2BWorkspace
    let sink: Pass2BNotificationSink
    let scheduler: NotificationScheduler
    let coordinator: CalendarCoordinator
}

private struct Pass2BActionFixture {
    let settings: InMemorySettingsStore
    let clock: Pass2BTestClock
    let workspace: Pass2BWorkspace
    let sink: Pass2BNotificationSink
    let sleeper: Pass2BManualSleeper
    let opener: SystemMeetingOpener
    let runner: NotificationActionRunner
    let scheduler: NotificationScheduler
}

@MainActor
private func makePass2BFixture(
    events: [EventModel],
    now: Date,
    sink: Pass2BNotificationSink? = nil
) -> Pass2BFixture {
    let settings = InMemorySettingsStore()
    settings.set(["calendar"], for: .selectedCalendarIDs)
    settings.set(ShowEventsForPeriod.today_n_tomorrow, for: .showEventsForPeriod)
    let clock = Pass2BTestClock(now: now)
    let coordinator = CalendarCoordinator(
        provider: Pass2BCalendarProvider(events: events),
        selectedCalendarIDs: ["calendar"],
        clock: clock
    )
    let workspace = Pass2BWorkspace()
    let messages = Pass2BMessageCenter()
    let opener = SystemMeetingOpener(workspace: workspace, messageCenter: messages)
    let notificationSink = sink ?? Pass2BNotificationSink()
    let scheduler = NotificationScheduler(
        sink: notificationSink,
        clock: clock,
        settingsStore: settings,
        observesSettings: false
    )
    let app = AppController(
        calendarCoordinator: coordinator,
        settings: settings,
        opener: opener,
        notificationScheduler: scheduler,
        snoozeService: SnoozeService(sink: notificationSink),
        messageCenter: messages,
        clock: clock
    )
    app.updateEventSnapshot(events)
    return Pass2BFixture(
        app: app,
        settings: settings,
        clock: clock,
        workspace: workspace,
        sink: notificationSink,
        scheduler: scheduler,
        coordinator: coordinator
    )
}

@MainActor
private func makePass2BActionFixture(
    event: EventModel,
    now: Date,
    scriptRunner: (any ScriptRunning)? = nil,
    screenLock: InMemoryScreenLockState? = nil,
    fullscreenPresenter: (any FullscreenPresenting)? = nil
) -> Pass2BActionFixture {
    let settings = InMemorySettingsStore()
    settings.set(true, for: .automaticEventJoin)
    settings.set([event.calendar.id], for: .selectedCalendarIDs)
    let clock = Pass2BTestClock(now: now)
    let workspace = Pass2BWorkspace()
    let messages = Pass2BMessageCenter()
    let opener = SystemMeetingOpener(
        workspace: workspace,
        scriptRunner: scriptRunner,
        messageCenter: messages,
        runJoinScript: scriptRunner != nil
    )
    let sink = Pass2BNotificationSink()
    let sleeper = Pass2BManualSleeper()
    let runner = NotificationActionRunner(
        store: settings,
        opener: opener,
        scriptRunner: scriptRunner,
        messageCenter: messages,
        screenLock: screenLock,
        fullscreenPresenter: fullscreenPresenter
    )
    let scheduler = NotificationScheduler(
        sink: sink,
        actionRunner: runner,
        clock: clock,
        sleeper: sleeper,
        settingsStore: settings,
        observesSettings: false
    )
    return Pass2BActionFixture(
        settings: settings,
        clock: clock,
        workspace: workspace,
        sink: sink,
        sleeper: sleeper,
        opener: opener,
        runner: runner,
        scheduler: scheduler
    )
}

@MainActor
final class Pass2BRegressionTests: XCTestCase {
    func testReturnOnAlertJoinsAlertEventAndNeverFocused() async {
        let now = Date()
        let focused = pass2BEvent(id: "focused", start: now.addingTimeInterval(3600))
        let alert = pass2BEvent(id: "alert", start: now.addingTimeInterval(7200))
        let fixture = makePass2BFixture(events: [focused, alert], now: now)
        fixture.app.selectEvent(focused)
        fixture.app.presentIncomingAlert(for: alert)
        let panel = IslandPanel(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.app = fixture.app

        panel.keyDown(with: pass2BKeyEvent(keyCode: 36))
        panel.keyDown(with: pass2BKeyEvent(keyCode: 36, isARepeat: true))
        await waitForPass2B { fixture.workspace.calls.count == 1 }
        XCTAssertEqual(fixture.workspace.calls.map(\.url.absoluteString), ["https://example.com/alert"])
        panel.keyDown(with: pass2BKeyEvent(keyCode: 125))
        panel.keyDown(with: pass2BKeyEvent(keyCode: 126))
        XCTAssertEqual(fixture.app.islandState, .alert)

        fixture.app.updateEventSnapshot([focused])
        XCTAssertEqual(fixture.app.islandState, .collapsed)
        fixture.app.dismissAlertFromUI()
        fixture.app.updateEventSnapshot([focused, alert])
        fixture.app.presentIncomingAlert(for: alert)
        fixture.clock.now = alert.endDate
        fixture.app.redraw()
        XCTAssertEqual(fixture.app.islandState, .collapsed)
        await fixture.app.stop()
    }

    func testSnoozeFailureKeepsAlertOpen() async {
        let now = Date()
        let event = pass2BEvent(id: "snooze", start: now.addingTimeInterval(3600))
        let sink = Pass2BNotificationSink()
        sink.failAdds = true
        let fixture = makePass2BFixture(events: [event], now: now, sink: sink)
        fixture.app.presentIncomingAlert(for: event)
        fixture.app.snoozeAlertFromUI()
        await waitForPass2B { sink.addAttempts > 0 }
        for _ in 0..<3 { await Task.yield() }
        XCTAssertEqual(fixture.app.islandState, .alert)
        XCTAssertEqual(fixture.app.alertEventID, event.id)

        let presenter = SystemFullscreenPresenter()
        presenter.snoozeHandler = { event in
            await fixture.app.snoozeAlertForFullscreen(event)
        }
        await presenter.present(event: event, kind: .start)
        await presenter.snooze(eventID: event.id)
        XCTAssertNotNil(presenter.window(for: event.id))
        sink.failAdds = false
        await presenter.snooze(eventID: event.id)
        XCTAssertNil(presenter.window(for: event.id))
        XCTAssertEqual(fixture.app.islandState, .collapsed)
        presenter.dismissAll()
        await fixture.app.stop()
    }

    func testAutoJoinCancelledAcrossThrottledDeselectionAndAsyncScript() async {
        let now = Date()
        let event = pass2BEvent(id: "cancelled", start: now.addingTimeInterval(5.2))
        let planning = NotificationPlanningSettings(
            startReminderEnabled: false,
            endReminderEnabled: false,
            automaticJoinEnabled: true,
            automaticJoinOffset: .atStart,
            selectedCalendarIDs: [event.calendar.id],
            respectSelectedCalendars: true
        )

        // Deselect while the coordinator is in its refresh throttle. The selection and
        // generation invalidation happen before the refresh suspension point.
        let deselection = makePass2BActionFixture(event: event, now: now)
        await deselection.scheduler.reconcile(events: [event], settings: planning, now: now)
        await deselection.sleeper.waitForSleep()
        let provider = Pass2BCalendarProvider(events: [event])
        let coordinator = CalendarCoordinator(
            provider: provider,
            selectedCalendarIDs: ["calendar"],
            clock: deselection.clock,
            refreshThrottle: 0.5
        )
        await coordinator.requestRefresh()
        let app = AppController(
            calendarCoordinator: coordinator,
            settings: deselection.settings,
            opener: deselection.opener,
            notificationScheduler: deselection.scheduler,
            snoozeService: SnoozeService(sink: deselection.sink),
            clock: deselection.clock
        )
        app.updateEventSnapshot([event])
        let selectionTask = Task { await app.setCalendarSelected("calendar", selected: false) }
        await Task.yield()
        deselection.clock.now = now.addingTimeInterval(0.3)
        deselection.sleeper.releaseAll()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(deselection.workspace.calls.isEmpty)
        XCTAssertTrue(deselection.settings.value(for: .processedEventsForAutoJoin).isEmpty)
        deselection.clock.now = now.addingTimeInterval(1)
        await selectionTask.value
        await app.stop()
        deselection.sleeper.releaseAll()

        // The join script yields and disables auto-join after the delayed action has
        // started. The post-script gate must prevent both opening and processed writes.
        let script = Pass2BScriptRunner()
        let interrupted = makePass2BActionFixture(event: event, now: now, scriptRunner: script)
        script.onJoin = { [settings = interrupted.settings] in
            await Task.yield()
            settings.set(false, for: .automaticEventJoin)
        }
        await interrupted.scheduler.reconcile(events: [event], settings: planning, now: now)
        await interrupted.sleeper.waitForSleep()
        interrupted.clock.now = now.addingTimeInterval(0.3)
        interrupted.sleeper.releaseAll()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(script.joinCalls, [event.id])
        XCTAssertTrue(interrupted.workspace.calls.isEmpty)
        XCTAssertTrue(interrupted.settings.value(for: .processedEventsForAutoJoin).isEmpty)
        await interrupted.scheduler.stop()
        interrupted.sleeper.releaseAll()
    }

    func testProductionScreenLockBlocksAutoJoinAndUnlockOnlyFiresDue() async {
        let now = Date()
        let actionNow = now.addingTimeInterval(96)
        let due = pass2BEvent(id: "due", start: now.addingTimeInterval(100))
        let nonDue = pass2BEvent(id: "non-due", start: now.addingTimeInterval(3600))
        let settings = InMemorySettingsStore()
        settings.set(true, for: .automaticEventJoin)
        settings.set([due.calendar.id, nonDue.calendar.id], for: .selectedCalendarIDs)
        let clock = Pass2BTestClock(now: now)
        let workspace = Pass2BWorkspace()
        let opener = SystemMeetingOpener(
            workspace: workspace,
            messageCenter: Pass2BMessageCenter()
        )
        let lock = InMemoryScreenLockState()
        let fullscreen = Pass2BFullscreenPresenter()
        let runner = NotificationActionRunner(
            store: settings,
            opener: opener,
            screenLock: lock,
            fullscreenPresenter: fullscreen
        )
        let scheduler = NotificationScheduler(
            sink: Pass2BNotificationSink(),
            actionRunner: runner,
            clock: clock,
            settingsStore: settings,
            observesSettings: false
        )
        let planning = NotificationPlanningSettings(
            startReminderEnabled: false,
            endReminderEnabled: false,
            fullScreenEnabled: true,
            fullScreenOffset: .atStart,
            automaticJoinEnabled: true,
            automaticJoinOffset: .atStart,
            alertPresentationStyle: .fullscreen,
            selectedCalendarIDs: [due.calendar.id, nonDue.calendar.id],
            respectSelectedCalendars: true
        )
        await scheduler.reconcile(events: [], settings: planning, now: now)
        scheduler.updateEvents([due, nonDue])
        let handler = Pass2BLifecycleHandler()
        handler.onUnlock = { await scheduler.retryDueActions(now: actionNow) }
        let observer = LifecycleObserver(
            handler: handler,
            screenLock: lock,
            network: Pass2BNetwork()
        )
        await observer.screenDidLock()
        XCTAssertTrue(lock.isScreenLocked)
        let lockedResult = await runner.perform(
            kind: .autoJoin,
            event: due,
            actionTime: 5,
            now: actionNow
        )
        XCTAssertFalse(lockedResult)
        XCTAssertTrue(workspace.calls.isEmpty)
        await observer.screenDidUnlock()
        XCTAssertFalse(lock.isScreenLocked)
        XCTAssertEqual(workspace.calls.map(\.url.absoluteString), ["https://example.com/due"])
        XCTAssertEqual(fullscreen.eventIDs, [due.id])
        XCTAssertFalse(fullscreen.eventIDs.contains(nonDue.id))
        await observer.stop()
        await scheduler.stop()
    }

    func testNativeAppOpenExecutesExactlyOnce() async {
        let now = Date()
        let url = URL(string: "https://teams.microsoft.com/l/meetup-join/horizon")!
        let event = pass2BEvent(
            id: "teams",
            start: now.addingTimeInterval(3600),
            link: MeetingLink(service: .microsoftTeams, url: url)
        )
        let workspace = Pass2BWorkspace()
        let messages = Pass2BMessageCenter()
        let opener = SystemMeetingOpener(
            workspace: workspace,
            messageCenter: messages,
            settings: MeetingOpeningSettings(
                providerOpeningModes: [MeetingServiceID.microsoftTeams.rawValue: .teamsApp]
            )
        )
        let opened = await opener.open(event: event)
        XCTAssertTrue(opened)
        XCTAssertEqual(workspace.calls.count, 1)
        XCTAssertEqual(workspace.calls.first?.url.scheme, "msteams")
        XCTAssertFalse(workspace.calls.contains { $0.url.scheme == "https" })
        XCTAssertTrue(messages.messages.isEmpty)
    }

    func testAgendaClickSequenceABAFocusesBWithoutJoiningA() async {
        let now = Date()
        let a = pass2BEvent(id: "A", start: now.addingTimeInterval(3600))
        let b = pass2BEvent(id: "B", start: now.addingTimeInterval(7200))
        let fixture = makePass2BFixture(events: [a, b], now: now)
        fixture.app.activateAgendaEvent(a, at: now)
        fixture.app.activateAgendaEvent(b, at: now.addingTimeInterval(0.1))
        fixture.app.activateAgendaEvent(a, at: now.addingTimeInterval(0.2))
        XCTAssertTrue(fixture.workspace.calls.isEmpty)
        XCTAssertEqual(fixture.app.focusedEventID, a.id)
        fixture.app.activateAgendaEvent(a, at: now.addingTimeInterval(0.3))
        await waitForPass2B { fixture.workspace.calls.count == 1 }
        XCTAssertEqual(fixture.workspace.calls.map(\.url.absoluteString), ["https://example.com/A"])
        await fixture.app.stop()
    }

    func testPrivacyHideMeetingTitleCoversNotificationsAndSnooze() async {
        let now = Date()
        let event = pass2BEvent(id: "private", start: now.addingTimeInterval(3600), title: "Secret roadmap")
        let fixture = makePass2BFixture(events: [event], now: now)
        fixture.settings.set(false, for: .endOfEventNotification)
        await fixture.app.start()
        fixture.app.selectEvent(event)
        await fixture.app.snoozeFocused()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(
            fixture.sink.requests.first { $0.identifier.hasPrefix("hl-plan-") }?.content.title,
            event.title
        )
        XCTAssertEqual(
            fixture.sink.requests.first { $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier }?.content.title,
            event.title
        )

        fixture.settings.set(true, for: .hideMeetingTitle)
        await waitForPass2B {
            let plan = fixture.sink.requests.first { $0.identifier.hasPrefix("hl-plan-") }
            let snooze = fixture.sink.requests.first {
                $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier
            }
            return plan?.content.title == "Meeting" && snooze?.content.title == "Meeting"
        }
        XCTAssertEqual(
            fixture.sink.requests.first { $0.identifier.hasPrefix("hl-plan-") }?.content.title,
            "Meeting"
        )
        XCTAssertEqual(
            fixture.sink.requests.first { $0.identifier == NotificationActionIdentifiers.snoozeRequestIdentifier }?.content.title,
            "Meeting"
        )
        await fixture.app.stop()
    }

    func testCommandCommaReservedAndStartupFailureReported() {
        XCTAssertTrue(GlobalHotkey(keyCode: 43, modifiers: UInt32(cmdKey)).isSystemReserved)
        XCTAssertFalse(GlobalHotkey(keyCode: 47, modifiers: UInt32(cmdKey)).isSystemReserved)

        let suiteName = "Pass2B-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let shortcut = GlobalHotkey(keyCode: 2, modifiers: UInt32(cmdKey))
        defaults.set(shortcut.encodedString(), forKey: GlobalShortcutAction.createMeeting.userDefaultsKey)
        let carbon = Pass2BCarbonAdapter()
        carbon.failNextRegistration = true
        let manager = GlobalHotkeyManager(defaults: defaults, carbon: carbon)
        manager.start()
        guard let error = manager.registrationErrors[.createMeeting] else {
            XCTFail("Expected a startup registration error")
            return
        }
        guard case .carbon(let operation, let status) = error else {
            XCTFail("Expected a Carbon registration error")
            return
        }
        XCTAssertEqual(operation, "register")
        XCTAssertEqual(status, -36)
        XCTAssertEqual(
            error.localizedDescription,
            "Could not register the global shortcut. Another app may already be using it."
        )
        XCTAssertTrue(error.diagnosticDescription.contains("-36"))
        manager.retryRegistration(for: .createMeeting)
        XCTAssertNil(manager.registrationErrors[.createMeeting])
        XCTAssertEqual(carbon.registerCount, 2)
        manager.stop()
        defaults.removePersistentDomain(forName: suiteName)
    }
}

private func pass2BEvent(
    id: String,
    start: Date,
    end: Date? = nil,
    title: String? = nil,
    link: MeetingLink? = nil,
    lastModifiedDate: Date? = nil
) -> EventModel {
    EventModel(
        id: id,
        lastModifiedDate: lastModifiedDate,
        calendar: CalendarModel(title: "Work", id: "calendar", source: "Test"),
        title: title ?? "Meeting \(id)",
        meetingLink: link ?? MeetingLink(
            service: .other,
            url: URL(string: "https://example.com/\(id)")!
        ),
        startDate: start,
        endDate: end ?? start.addingTimeInterval(1800),
        attendees: [EventAttendee(name: "Current User", status: .accepted, isCurrentUser: true)]
    )
}

private func pass2BKeyEvent(keyCode: UInt16, isARepeat: Bool = false) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "",
        charactersIgnoringModifiers: "",
        isARepeat: isARepeat,
        keyCode: keyCode
    )!
}

@MainActor
private func waitForPass2B(
    timeout: TimeInterval = 1,
    predicate: @escaping @MainActor () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !predicate(), Date() < deadline {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}
