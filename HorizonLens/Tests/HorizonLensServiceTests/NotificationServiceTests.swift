import Foundation
import HorizonLensCore
@testable import HorizonLensServices
import UserNotifications
import XCTest

@MainActor
final class NotificationServiceTests: XCTestCase {
    func testReconciliationPreservesForeignAndSnoozeRequestsAndIsolatesAddFailure() async {
        let now = ServiceFixtures.now
        let event = ServiceFixtures.event(start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200))
        let settings = NotificationPlanningSettings(
            startReminderEnabled: true,
            endReminderEnabled: true,
            fullScreenEnabled: false,
            automaticJoinEnabled: false,
            eventStartScriptEnabled: false
        )
        let plans = NotificationPlanner.plan(events: [event], settings: settings, now: now)
        XCTAssertEqual(plans.count, 2)
        let startPlan = plans.first { $0.kind == .start }!
        let endPlan = plans.first { $0.kind == .end }!
        let sink = FakeNotificationSink()
        sink.requests = [
            ServiceFixtures.request("hl-plan-stale"),
            ServiceFixtures.request("NEXT_EVENT", category: "SNOOZE_EVENT"),
            ServiceFixtures.request("foreign-request"),
            ServiceFixtures.request(startPlan.requestIdentifier, title: "Old title")
        ]
        sink.addFailureIdentifiers.insert(endPlan.requestIdentifier)
        let scheduler = NotificationScheduler(sink: sink)
        await scheduler.reconcile(events: [event], settings: settings, now: now)

        let identifiers = Set(sink.requests.map(\.identifier))
        XCTAssertFalse(identifiers.contains("hl-plan-stale"))
        XCTAssertTrue(identifiers.contains("NEXT_EVENT"))
        XCTAssertTrue(identifiers.contains("foreign-request"))
        XCTAssertEqual(sink.requests.first { $0.identifier == startPlan.requestIdentifier }?.content.title, event.title)
        XCTAssertFalse(identifiers.contains(endPlan.requestIdentifier))
        XCTAssertTrue(sink.addedIdentifiers.contains(startPlan.requestIdentifier))
        XCTAssertTrue(sink.addedIdentifiers.contains(endPlan.requestIdentifier))
    }

    func testNewestPlanWinsAndStopLeavesPendingRequests() async {
        let now = ServiceFixtures.now
        let settings = NotificationPlanningSettings(endReminderEnabled: false)
        let first = ServiceFixtures.event(start: now.addingTimeInterval(3600))
        let second = ServiceFixtures.event(start: now.addingTimeInterval(7200))
        let sink = FakeNotificationSink()
        sink.requests = [ServiceFixtures.request("NEXT_EVENT", category: "SNOOZE_EVENT")]
        let scheduler = NotificationScheduler(sink: sink)
        await scheduler.reconcile(events: [first], settings: settings, now: now)
        await scheduler.reconcile(events: [second], settings: settings, now: now)
        let identifiers = Set(sink.requests.map(\.identifier))
        XCTAssertTrue(identifiers.contains("NEXT_EVENT"))
        XCTAssertFalse(identifiers.contains(NotificationPlanner.plan(events: [first], settings: settings, now: now).first!.requestIdentifier))
        XCTAssertTrue(identifiers.contains(NotificationPlanner.plan(events: [second], settings: settings, now: now).first!.requestIdentifier))
        let beforeStop = sink.requests
        await scheduler.stop()
        XCTAssertEqual(sink.requests.map(\.identifier), beforeStop.map(\.identifier))
    }

    func testDelayedAutoJoinReadsLatestEventSnapshot() async throws {
        let now = ServiceFixtures.now
        let clock = ServiceTestClock(now: now)
        let oldEvent = ServiceFixtures.event(
            start: now.addingTimeInterval(5.2),
            end: now.addingTimeInterval(3600),
            link: ServiceFixtures.link("https://example.com/old", service: .other)
        )
        let newEvent = ServiceFixtures.event(
            start: oldEvent.startDate,
            end: oldEvent.endDate,
            link: ServiceFixtures.link("https://example.com/new", service: .other)
        )
        let settings = NotificationPlanningSettings(
            startReminderEnabled: false,
            endReminderEnabled: false,
            automaticJoinEnabled: true,
            automaticJoinOffset: .atStart
        )
        let workspace = FakeWorkspace()
        let opener = SystemMeetingOpener(workspace: workspace, messageCenter: FakeMessageCenter(), clipboard: FakeClipboard())
        let store = InMemorySettingsStore()
        let runner = NotificationActionRunner(store: store, opener: opener)
        let sleeper = ManualNotificationSleeper()
        let scheduler = NotificationScheduler(
            sink: FakeNotificationSink(),
            actionRunner: runner,
            clock: clock,
            sleeper: sleeper
        )
        await scheduler.reconcile(events: [oldEvent], settings: settings, now: now)
        await sleeper.waitForSleep()
        scheduler.updateEvents([newEvent])
        clock.now = now.addingTimeInterval(0.3)
        let call = Task { await workspace.waitForCall() }
        sleeper.releaseAll()
        await call.value
        await Task.yield()
        XCTAssertEqual(workspace.calls.last?.url.absoluteString, "https://example.com/new")
        XCTAssertEqual(store.value(for: .processedEventsForAutoJoin).count, 1)
        await scheduler.stop()
    }

    func testScreenLockRejectionDoesNotWriteAndUnlockRetries() async {
        let now = ServiceFixtures.now
        let event = ServiceFixtures.event(start: now.addingTimeInterval(100), link: ServiceFixtures.link())
        let workspace = FakeWorkspace()
        let opener = SystemMeetingOpener(workspace: workspace, messageCenter: FakeMessageCenter(), clipboard: FakeClipboard())
        let store = InMemorySettingsStore()
        let lock = InMemoryScreenLockState(isScreenLocked: true)
        let runner = NotificationActionRunner(store: store, opener: opener, screenLock: lock)
        let actionTime = now.addingTimeInterval(96)
        let lockedResult = await runner.perform(kind: .autoJoin, event: event, actionTime: 5, now: actionTime)
        XCTAssertFalse(lockedResult)
        XCTAssertTrue(store.value(for: .processedEventsForAutoJoin).isEmpty)
        XCTAssertTrue(workspace.calls.isEmpty)

        lock.setLocked(false)
        let unlockedResult = await runner.perform(kind: .autoJoin, event: event, actionTime: 5, now: actionTime)
        XCTAssertTrue(unlockedResult)
        XCTAssertEqual(store.value(for: .processedEventsForAutoJoin).count, 1)
        XCTAssertEqual(workspace.calls.count, 1)

        let noLink = ServiceFixtures.event(id: "no-link", start: now.addingTimeInterval(100))
        let noLinkResult = await runner.perform(kind: .autoJoin, event: noLink, actionTime: 5, now: actionTime)
        XCTAssertTrue(noLinkResult)
        XCTAssertEqual(workspace.calls.count, 1)
        XCTAssertEqual(store.value(for: .processedEventsForAutoJoin).count, 2)
    }

    func testSnoozeFloorReplacementAndResponseParsing() async {
        let now = ServiceFixtures.now
        let sink = FakeNotificationSink()
        sink.requests = [
            ServiceFixtures.request("NEXT_EVENT", category: "EVENT"),
            ServiceFixtures.request("hl-plan-keep")
        ]
        let service = SnoozeService(sink: sink)
        let event = ServiceFixtures.event(start: now.addingTimeInterval(-10))
        await service.snooze(event: event, action: .snoozeUntilStart, now: now)
        let snoozed = sink.requests.first { $0.identifier == "NEXT_EVENT" }
        XCTAssertEqual(snoozed?.content.categoryIdentifier, "SNOOZE_EVENT")
        XCTAssertEqual(snoozed?.content.body, "meeting started")
        XCTAssertEqual((snoozed?.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval, 0.5)
        XCTAssertTrue(sink.requests.contains { $0.identifier == "hl-plan-keep" })
        XCTAssertEqual(sink.deliveredRemovalCount, 0)

        XCTAssertEqual(NotificationResponseRouter.parse(category: "EVENT", actionIdentifier: UNNotificationDefaultActionIdentifier), .join)
        XCTAssertEqual(NotificationResponseRouter.parse(category: "SNOOZE_EVENT", actionIdentifier: "JOIN_ACTION"), .join)
        XCTAssertEqual(NotificationResponseRouter.parse(category: "EVENT", actionIdentifier: "DISMISS_ACTION"), .dismiss)
        XCTAssertEqual(
            NotificationResponseRouter.parse(category: "EVENT", actionIdentifier: "SNOOZE_FOR_5_MIN"),
            .snooze(.snooze5Minutes)
        )
        XCTAssertNil(NotificationResponseRouter.parse(category: "unknown", actionIdentifier: "JOIN_ACTION"))
    }

    func testNotificationCategoriesHaveExactActionsAndOptions() {
        let categories = UserNotificationsAdapter.categories()
        XCTAssertEqual(categories.map(\.identifier), ["EVENT", "SNOOZE_EVENT"])
        let eventActions = categories[0].actions.map(\.identifier)
        XCTAssertEqual(eventActions, [
            "JOIN_ACTION",
            "DISMISS_ACTION",
            "SNOOZE_UNTIL_START_TIME",
            "SNOOZE_FOR_5_MIN",
            "SNOOZE_FOR_10_MIN",
            "SNOOZE_FOR_15_MIN",
            "SNOOZE_FOR_30_MIN"
        ])
        let snoozeActions = categories[1].actions.map(\.identifier)
        XCTAssertFalse(snoozeActions.contains("SNOOZE_UNTIL_START_TIME"))
        for category in categories {
            XCTAssertTrue(category.options.contains(.customDismissAction))
            XCTAssertTrue(category.options.contains(.hiddenPreviewsShowTitle))
            for action in category.actions {
                XCTAssertTrue(action.options.contains(.foreground))
            }
        }
    }

    func testDeliveredCleanupGuardAndStop() async {
        let sink = FakeNotificationSink()
        let scheduler = NotificationScheduler(sink: sink)
        await scheduler.clearDeliveredNotifications(startReminderEnabled: true, selectedCalendarCount: 1, nextEvent: nil)
        XCTAssertEqual(sink.deliveredRemovalCount, 1)
        await scheduler.clearDeliveredNotifications(startReminderEnabled: false, selectedCalendarCount: 1, nextEvent: nil)
        await scheduler.clearDeliveredNotifications(startReminderEnabled: true, selectedCalendarCount: 0, nextEvent: nil)
        await scheduler.clearDeliveredNotifications(startReminderEnabled: true, selectedCalendarCount: 1, nextEvent: ServiceFixtures.event())
        XCTAssertEqual(sink.deliveredRemovalCount, 1)
        await scheduler.stop()
        await scheduler.clearDeliveredNotifications(startReminderEnabled: true, selectedCalendarCount: 1, nextEvent: nil)
        XCTAssertEqual(sink.deliveredRemovalCount, 1)
    }
}
