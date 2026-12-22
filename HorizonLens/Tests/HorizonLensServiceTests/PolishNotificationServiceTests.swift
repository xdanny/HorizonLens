import Foundation
import HorizonLensCore
@testable import HorizonLensServices
import XCTest

@MainActor
private final class FakeAlertPresenter: AlertPresenting {
    var eventIDs: [String] = []

    func present(event: EventModel) async {
        eventIDs.append(event.id)
    }

    func present(event: EventModel, kind: NotificationKind) async {
        eventIDs.append(event.id)
    }
}

@MainActor
final class PolishNotificationServiceTests: XCTestCase {
    func testDisablingAutoJoinCancelsQueuedJoinBeforeFire() async {
        let now = ServiceFixtures.now
        let clock = ServiceTestClock(now: now)
        let event = ServiceFixtures.event(
            start: now.addingTimeInterval(5.2),
            end: now.addingTimeInterval(3600),
            link: ServiceFixtures.link("https://example.com/stale", service: .other)
        )
        let store = InMemorySettingsStore()
        store.set(true, for: .automaticEventJoin)
        store.set([event.calendar.id], for: .selectedCalendarIDs)
        let workspace = FakeWorkspace()
        let opener = SystemMeetingOpener(workspace: workspace, messageCenter: FakeMessageCenter(), clipboard: FakeClipboard())
        let runner = NotificationActionRunner(store: store, opener: opener)
        let sleeper = ManualNotificationSleeper()
        let scheduler = NotificationScheduler(
            sink: FakeNotificationSink(),
            actionRunner: runner,
            clock: clock,
            sleeper: sleeper,
            settingsStore: store
        )
        let planning = NotificationPlanningSettings(
            startReminderEnabled: false,
            endReminderEnabled: false,
            automaticJoinEnabled: true,
            automaticJoinOffset: .atStart,
            selectedCalendarIDs: [event.calendar.id],
            respectSelectedCalendars: true
        )
        await scheduler.reconcile(events: [event], settings: planning, now: now)
        await sleeper.waitForSleep()
        store.set(false, for: .automaticEventJoin)
        clock.now = now.addingTimeInterval(0.3)
        sleeper.releaseAll()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(workspace.calls.count, 0)
        await scheduler.stop()
    }

    func testSwitchingCalendarsInvalidatesQueuedAutoJoin() async {
        let now = ServiceFixtures.now
        let clock = ServiceTestClock(now: now)
        let event = ServiceFixtures.event(
            start: now.addingTimeInterval(5.2),
            end: now.addingTimeInterval(3600),
            link: ServiceFixtures.link("https://example.com/stale-calendar", service: .other)
        )
        let store = InMemorySettingsStore()
        store.set(true, for: .automaticEventJoin)
        store.set([event.calendar.id], for: .selectedCalendarIDs)
        let workspace = FakeWorkspace()
        let opener = SystemMeetingOpener(workspace: workspace, messageCenter: FakeMessageCenter(), clipboard: FakeClipboard())
        let runner = NotificationActionRunner(store: store, opener: opener)
        let sleeper = ManualNotificationSleeper()
        let scheduler = NotificationScheduler(
            sink: FakeNotificationSink(),
            actionRunner: runner,
            clock: clock,
            sleeper: sleeper,
            settingsStore: store
        )
        let planning = NotificationPlanningSettings(
            startReminderEnabled: false,
            endReminderEnabled: false,
            automaticJoinEnabled: true,
            automaticJoinOffset: .atStart,
            selectedCalendarIDs: [event.calendar.id],
            respectSelectedCalendars: true
        )
        await scheduler.reconcile(events: [event], settings: planning, now: now)
        await sleeper.waitForSleep()
        store.set(["another-calendar"], for: .selectedCalendarIDs)
        clock.now = now.addingTimeInterval(0.3)
        sleeper.releaseAll()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(workspace.calls.count, 0)
        await scheduler.stop()
    }

    func testScheduledAlertRoutesToIslandByDefault() async {
        let now = ServiceFixtures.now
        let clock = ServiceTestClock(now: now)
        let event = ServiceFixtures.event(start: now.addingTimeInterval(5.2), end: now.addingTimeInterval(3600))
        let presenter = FakeAlertPresenter()
        let sleeper = ManualNotificationSleeper()
        let scheduler = NotificationScheduler(
            sink: FakeNotificationSink(),
            clock: clock,
            sleeper: sleeper,
            alertPresenter: presenter
        )
        let planning = NotificationPlanningSettings(
            startReminderEnabled: true,
            endReminderEnabled: false,
            automaticJoinEnabled: false,
            alertPresentationStyle: .island
        )
        await scheduler.reconcile(events: [event], settings: planning, now: now)
        await sleeper.waitForSleep()
        clock.now = now.addingTimeInterval(0.3)
        sleeper.releaseAll()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(presenter.eventIDs, [event.id])
        await scheduler.stop()
    }

    func testFullscreenIsKeyCapableClosesOnEscapeAndExpiry() async {
        let presenter = SystemFullscreenPresenter()
        let escapeEvent = ServiceFixtures.event(
            id: "escape",
            start: Date().addingTimeInterval(-1),
            end: Date().addingTimeInterval(30),
            link: ServiceFixtures.link()
        )
        await presenter.present(event: escapeEvent)
        guard let window = presenter.window(for: escapeEvent.id) else {
            return XCTFail("Expected a full-screen alert window")
        }
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertTrue(window.canBecomeMain)
        XCTAssertEqual(window.level, .floating)
        window.escapeHandler?()
        XCTAssertNil(presenter.window(for: escapeEvent.id))

        let expiryEvent = ServiceFixtures.event(
            id: "expiry",
            start: Date().addingTimeInterval(-1),
            end: Date().addingTimeInterval(0.05),
            link: ServiceFixtures.link()
        )
        await presenter.present(event: expiryEvent)
        XCTAssertNotNil(presenter.window(for: expiryEvent.id))
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(presenter.window(for: expiryEvent.id))
        presenter.dismissAll()
    }
}
