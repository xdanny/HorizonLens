import XCTest
@testable import HorizonLensCore

final class NotificationTests: XCTestCase {
    private func futureEvent(
        id: String = "event",
        start: Date = Fixtures.now.addingTimeInterval(3600),
        end: Date = Fixtures.now.addingTimeInterval(7200),
        title: String? = "Meeting",
        link: MeetingLink? = Fixtures.link("https://zoom.us/j/123456"),
        isAllDay: Bool = false,
        lastModifiedDate: Date? = nil,
        participationStatus: ParticipationStatus? = nil,
        status: EventStatus = .confirmed
    ) -> EventModel {
        Fixtures.event(
            id: id,
            start: start,
            end: end,
            title: title,
            status: status,
            link: link,
            participationStatus: participationStatus,
            isAllDay: isAllDay,
            lastModifiedDate: lastModifiedDate
        )
    }

    private func delayedSettings() -> NotificationPlanningSettings {
        var settings = NotificationPlanningSettings()
        settings.endReminderEnabled = false
        settings.fullScreenEnabled = true
        settings.automaticJoinEnabled = true
        settings.eventStartScriptEnabled = true
        settings.eventStartScriptLocation = URL(string: "file:///Scripts")
        return settings
    }

    func testPlannerOffsetsEligibilityAndAllDayExclusion() {
        let event = futureEvent()
        let settings = delayedSettings()
        let plans = NotificationPlanner.plan(events: [event], settings: settings, now: Fixtures.now)
        XCTAssertEqual(Set(plans.map(\.kind)), [.start, .fullScreen, .autoJoin, .eventStartScript])
        XCTAssertTrue(plans.allSatisfy { $0.offset == 5 })
        XCTAssertTrue(plans.allSatisfy { $0.fireDate == event.startDate.addingTimeInterval(-5) })
        XCTAssertTrue(plans.allSatisfy { $0.requestIdentifier.hasPrefix("hl-plan-") })

        let allDay = futureEvent(isAllDay: true)
        XCTAssertTrue(NotificationPlanner.plan(events: [allDay], settings: settings, now: Fixtures.now).isEmpty)

        var startOnly = NotificationPlanningSettings()
        startOnly.endReminderEnabled = false
        let tooSoon = futureEvent(start: Fixtures.now.addingTimeInterval(3), end: Fixtures.now.addingTimeInterval(7200))
        XCTAssertTrue(NotificationPlanner.plan(events: [tooSoon], settings: startOnly, now: Fixtures.now).isEmpty)
    }

    func testPlannerSuppressesByIDOnlyAndKeepsPendingAndTentative() {
        let modified = futureEvent(lastModifiedDate: Fixtures.now)
        let dismissal = EventDismissal(id: modified.id, lastModifiedDate: Fixtures.now.addingTimeInterval(-1))
        var settings = NotificationPlanningSettings()
        settings.endReminderEnabled = false
        settings.dismissedEvents = [dismissal]
        XCTAssertTrue(NotificationPlanner.plan(events: [modified], settings: settings, now: Fixtures.now).isEmpty)

        settings.dismissedEvents = []
        let pending = futureEvent(id: "pending", participationStatus: .pending)
        let tentative = futureEvent(id: "tentative", participationStatus: .tentative)
        let plans = NotificationPlanner.plan(events: [pending, tentative], settings: settings, now: Fixtures.now)
        XCTAssertEqual(Set(plans.map(\.eventID)), ["pending", "tentative"])
    }

    func testFullScreenNoLinkAndScriptLocationGates() {
        let noLink = futureEvent(link: nil)
        var settings = NotificationPlanningSettings()
        settings.startReminderEnabled = false
        settings.endReminderEnabled = false
        settings.fullScreenEnabled = true
        XCTAssertTrue(NotificationPlanner.plan(events: [noLink], settings: settings, now: Fixtures.now).isEmpty)
        settings.fullScreenForEventsWithoutMeetingLink = true
        XCTAssertEqual(NotificationPlanner.plan(events: [noLink], settings: settings, now: Fixtures.now).count, 1)

        settings.fullScreenEnabled = false
        settings.eventStartScriptEnabled = true
        settings.eventStartScriptLocation = nil
        XCTAssertTrue(NotificationPlanner.plan(events: [noLink], settings: settings, now: Fixtures.now).isEmpty)
        settings.eventStartScriptLocation = URL(string: "file:///Scripts")
        XCTAssertEqual(NotificationPlanner.plan(events: [noLink], settings: settings, now: Fixtures.now).count, 1)
    }

    func testPlanIdentityIsStableAcrossContentEditsButNotAnchorKindOrOffset() {
        var settings = NotificationPlanningSettings()
        settings.endReminderEnabled = false
        let original = futureEvent(title: nil)
        let edited = futureEvent(title: "New title", link: Fixtures.link("https://meet.google.com/abc-defg-hij", service: .googleMeet), lastModifiedDate: Fixtures.now)
        let first = NotificationPlanner.plan(events: [original], settings: settings, now: Fixtures.now).first!
        let second = NotificationPlanner.plan(events: [edited], settings: settings, now: Fixtures.now).first!
        XCTAssertEqual(first.requestIdentifier, second.requestIdentifier)
        XCTAssertEqual(first.identity, "\(original.id)|\(Int(original.startDate.timeIntervalSince1970))|start|5")

        let moved = futureEvent(start: original.startDate.addingTimeInterval(1), end: original.endDate)
        XCTAssertNotEqual(NotificationPlanner.plan(events: [moved], settings: settings, now: Fixtures.now).first?.identity, first.identity)
        settings.startReminderOffset = .minuteBefore
        XCTAssertNotEqual(NotificationPlanner.plan(events: [original], settings: settings, now: Fixtures.now).first?.identity, first.identity)
        settings.startReminderOffset = .atStart
        settings.startReminderEnabled = false
        settings.endReminderEnabled = true
        XCTAssertEqual(NotificationPlanner.plan(events: [original], settings: settings, now: Fixtures.now).first?.kind, .end)
    }

    func testPlansAreSortedAndReconciliationOnlyRemovesOwnedStaleIDs() {
        let later = futureEvent(id: "later", start: Fixtures.now.addingTimeInterval(7200), end: Fixtures.now.addingTimeInterval(10800))
        let sooner = futureEvent(id: "sooner")
        var settings = NotificationPlanningSettings()
        settings.endReminderEnabled = false
        let plans = NotificationPlanner.plan(events: [later, sooner], settings: settings, now: Fixtures.now)
        XCTAssertEqual(plans.map(\.eventID), ["sooner", "later"])
        let desired = Set(plans.map(\.requestIdentifier))
        let stale = NotificationReconciliation.staleOwnedIdentifiers(
            pendingIdentifiers: desired.union(["hl-plan-stale", "NEXT_EVENT", "foreign"]),
            desiredIdentifiers: desired
        )
        XCTAssertEqual(stale, ["hl-plan-stale"])
    }

    func testAutoJoinStrictLowerAndInclusiveUpperWindow() {
        let start = Fixtures.now.addingTimeInterval(100)
        let event = futureEvent(start: start, end: start.addingTimeInterval(3600))
        let lower = start.addingTimeInterval(-60)
        let upper = start.addingTimeInterval(15)
        XCTAssertEqual(EventActionPolicy.decision(for: .autoJoin, event: event, now: lower, actionTime: 60), .reject(.outsideWindow))
        XCTAssertEqual(EventActionPolicy.decision(for: .autoJoin, event: event, now: lower.addingTimeInterval(1), actionTime: 60), .run)
        XCTAssertEqual(EventActionPolicy.decision(for: .autoJoin, event: event, now: upper, actionTime: 60), .run)
        XCTAssertEqual(EventActionPolicy.decision(for: .autoJoin, event: event, now: upper.addingTimeInterval(1), actionTime: 60), .reject(.outsideWindow))
    }

    func testScriptWindowAllDayHalfOpenAndProcessedIdentity() {
        let start = Fixtures.now.addingTimeInterval(100)
        let event = futureEvent(start: start, end: start.addingTimeInterval(3600), lastModifiedDate: Fixtures.now)
        XCTAssertEqual(EventActionPolicy.decision(for: .startScript, event: event, now: start.addingTimeInterval(-60), actionTime: 60), .run)
        XCTAssertEqual(EventActionPolicy.decision(for: .startScript, event: event, now: start.addingTimeInterval(-61), actionTime: 60), .reject(.outsideWindow))
        XCTAssertEqual(EventActionPolicy.decision(for: .startScript, event: event, now: start, actionTime: 60), .reject(.outsideWindow))

        let record = EventActionPolicy.processedRecord(for: event)
        XCTAssertEqual(EventActionPolicy.decision(for: .startScript, event: event, now: start.addingTimeInterval(-30), actionTime: 60, processedRecords: [record]), .reject(.alreadyProcessed))
        let changed = futureEvent(start: start, end: start.addingTimeInterval(3600), lastModifiedDate: Fixtures.now.addingTimeInterval(1))
        XCTAssertEqual(EventActionPolicy.decision(for: .startScript, event: changed, now: start.addingTimeInterval(-30), actionTime: 60, processedRecords: [record]), .run)
        XCTAssertEqual(EventActionPolicy.decision(for: .autoJoin, event: event, now: start, actionTime: 60, isScreenLocked: true), .reject(.screenLocked))

        let allDay = futureEvent(start: Fixtures.now.addingTimeInterval(-100), end: Fixtures.now.addingTimeInterval(100), isAllDay: true)
        XCTAssertEqual(EventActionPolicy.decision(for: .startScript, event: allDay, now: Fixtures.now, actionTime: 1), .run)
        XCTAssertEqual(EventActionPolicy.decision(for: .startScript, event: allDay, now: allDay.endDate, actionTime: 1), .reject(.inactiveAllDay))
        XCTAssertTrue(EventActionPolicy.pruneProcessedRecords([ProcessedEventRecord(id: "x", eventEndDate: Fixtures.now)], now: Fixtures.now).isEmpty)
        let expired = ProcessedEventRecord(id: event.id, lastModifiedDate: event.lastModifiedDate, eventEndDate: Fixtures.now)
        XCTAssertEqual(EventActionPolicy.decision(for: .startScript, event: event, now: start.addingTimeInterval(-30), actionTime: 60, processedRecords: [expired]), .run)
    }

    func testDismissalReconciliationPreservesOriginalModificationDate() {
        let originalModification = Fixtures.now.addingTimeInterval(-10)
        let dismissal = ProcessedEventRecord(id: "event", lastModifiedDate: originalModification, eventEndDate: Fixtures.now.addingTimeInterval(100))
        let modified = futureEvent(end: Fixtures.now.addingTimeInterval(500), lastModifiedDate: Fixtures.now)
        let reconciled = EventActionPolicy.reconcileDismissals([dismissal], events: [modified], now: Fixtures.now)
        XCTAssertEqual(reconciled.count, 1)
        XCTAssertEqual(reconciled.first?.lastModifiedDate, originalModification)
        XCTAssertEqual(reconciled.first?.eventEndDate, Optional(modified.endDate))
        XCTAssertTrue(EventActionPolicy.reconcileDismissals([dismissal], events: [], now: Fixtures.now).isEmpty)
    }

    func testModifiedEventCanReselectWhileNotificationsRemainSuppressed() {
        let event = futureEvent(lastModifiedDate: Fixtures.now)
        let dismissal = EventDismissal(id: event.id, lastModifiedDate: Fixtures.now.addingTimeInterval(-1))
        let selection = EventSelectionSettings(dismissedEvents: [dismissal])
        XCTAssertEqual(EventSelection.nextEvent(from: [event], settings: selection, now: Fixtures.now, calendar: Fixtures.calendar())?.id, event.id)
        var notifications = NotificationPlanningSettings()
        notifications.endReminderEnabled = false
        notifications.dismissedEvents = [dismissal]
        XCTAssertTrue(NotificationPlanner.plan(events: [event], settings: notifications, now: Fixtures.now).isEmpty)
    }
}
