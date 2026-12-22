import XCTest
@testable import HorizonLensCore

final class CalendarPolicyTests: XCTestCase {
    func testTodayAndTwoDayRangesUseCalendarMidnightsAcrossDST() {
        let spring = Fixtures.date(2024, 3, 9, 12)
        let springTransitionDay = Fixtures.date(2024, 3, 10, 12)
        let today = CalendarDateRange.today.bounds(now: springTransitionDay, calendar: Fixtures.calendar())
        XCTAssertEqual(today.start, Fixtures.date(2024, 3, 10))
        XCTAssertEqual(today.end, Fixtures.date(2024, 3, 11))
        XCTAssertEqual(today.end.timeIntervalSince(today.start), 23 * 3600, accuracy: 0.001)

        let twoDays = CalendarDateRange.todayAndTomorrow.bounds(now: spring, calendar: Fixtures.calendar())
        XCTAssertEqual(twoDays.end, Fixtures.date(2024, 3, 11))
        XCTAssertEqual(twoDays.end.timeIntervalSince(twoDays.start), 47 * 3600, accuracy: 0.001)

        let fall = Fixtures.date(2024, 11, 2, 12)
        let fallTransitionDay = Fixtures.date(2024, 11, 3, 12)
        let fallToday = CalendarDateRange.today.bounds(now: fallTransitionDay, calendar: Fixtures.calendar())
        XCTAssertEqual(fallToday.end.timeIntervalSince(fallToday.start), 25 * 3600, accuracy: 0.001)
        let fallTwoDays = CalendarDateRange.todayAndTomorrow.bounds(now: fall, calendar: Fixtures.calendar())
        XCTAssertEqual(fallTwoDays.end.timeIntervalSince(fallTwoDays.start), 49 * 3600, accuracy: 0.001)
    }

    func testMidnightIsExclusivePeriodBoundary() {
        let now = Fixtures.date(2024, 1, 1, 12)
        let period = CalendarDateRange.today.bounds(now: now, calendar: Fixtures.calendar())
        let atEnd = Fixtures.event(start: period.end, end: period.end.addingTimeInterval(3600))
        let beforeEnd = Fixtures.event(start: period.end.addingTimeInterval(-1), end: period.end.addingTimeInterval(3600))
        let settings = EventSelectionSettings()
        XCTAssertNil(EventSelection.nextEvent(from: [atEnd], settings: settings, now: now, calendar: Fixtures.calendar()))
        XCTAssertEqual(EventSelection.nextEvent(from: [beforeEnd], settings: settings, now: now, calendar: Fixtures.calendar())?.id, beforeEnd.id)
    }

    func testDeduplicationPrefersResolvedCurrentUserAndKeepsFirstOnTies() {
        let unresolved = Fixtures.event(attendees: [EventAttendee(status: .unknown, isCurrentUser: true)])
        let resolved = Fixtures.event(attendees: [EventAttendee(status: .accepted, isCurrentUser: true)])
        XCTAssertEqual(EventDeduplication.deduplicate([unresolved, resolved]).first?.attendees.first?.status, .accepted)

        let first = Fixtures.event(title: "first", attendees: [EventAttendee(status: .accepted, isCurrentUser: true)])
        let second = Fixtures.event(title: "second", attendees: [EventAttendee(status: .accepted, isCurrentUser: true)])
        XCTAssertEqual(EventDeduplication.deduplicate([first, second]).first?.title, "first")
    }

    func testVisibleOrderingIsStableForEqualStarts() {
        let start = Fixtures.now
        let first = Fixtures.event(id: "first", start: start, end: start.addingTimeInterval(7200), title: "first")
        let second = Fixtures.event(id: "second", start: start, end: start.addingTimeInterval(7200), title: "second")
        let earlier = Fixtures.event(id: "earlier", start: start.addingTimeInterval(-10), end: start.addingTimeInterval(7200))
        XCTAssertEqual(EventDeduplication.sortVisible([second, earlier, first]).map(\.id), ["earlier", "second", "first"])
    }

    func testFilteringIgnoresInvalidRegexAndAppliesAppearanceModes() {
        let linked = Fixtures.event(link: Fixtures.link("https://zoom.us/j/123456"))
        let linkless = Fixtures.event(id: "linkless")
        let allDay = Fixtures.event(id: "all-day", isAllDay: true)
        let pending = Fixtures.event(id: "pending", participationStatus: .pending)
        let declined = Fixtures.event(id: "declined", participationStatus: .declined)
        let canceled = Fixtures.event(id: "canceled", status: .canceled, link: Fixtures.link("https://zoom.us/j/123456"), participationStatus: .declined)
        let titled = Fixtures.event(id: "titled", title: "Secret planning")

        let settings = EventFilterSettings(
            titleFilterRegexes: ["[", "Secret"],
            allDayAppearance: .show_with_meeting_link_only,
            nonAllDayAppearance: .hide_without_meeting_link,
            declinedAppearance: .hide,
            pendingAppearance: .hide,
            tentativeAppearance: .hide
        )
        let result = EventFiltering.filter([linked, linkless, allDay, pending, declined, canceled, titled], settings: settings)
        XCTAssertEqual(result.map(\.id), [linked.id, canceled.id])
    }

    func testSelectionGracePeriodAndDismissalIdentity() {
        let now = Fixtures.now
        let graceBoundary = Fixtures.event(id: "grace", start: now.addingTimeInterval(100), end: now.addingTimeInterval(60))
        let valid = Fixtures.event(id: "valid", start: now.addingTimeInterval(100), end: now.addingTimeInterval(61))
        let modified = Fixtures.event(id: "valid", start: now.addingTimeInterval(100), end: now.addingTimeInterval(61), lastModifiedDate: now)
        let settings = EventSelectionSettings(dismissedEvents: [EventDismissal(id: "valid", lastModifiedDate: now.addingTimeInterval(-1))])
        XCTAssertNil(EventSelection.nextEvent(from: [graceBoundary], settings: settings, now: now, calendar: Fixtures.calendar()))
        XCTAssertEqual(EventSelection.nextEvent(from: [valid], settings: settings, now: now, calendar: Fixtures.calendar())?.id, "valid")
        let dismissing = EventSelectionSettings(dismissedEvents: [EventDismissal(id: "valid", lastModifiedDate: now)])
        XCTAssertNil(EventSelection.nextEvent(from: [modified], settings: dismissing, now: now, calendar: Fixtures.calendar()))
        XCTAssertEqual(EventSelection.nextEvent(from: [modified], settings: settings, now: now, calendar: Fixtures.calendar())?.id, "valid")
    }

    func testSelectionPersonalLinkAndRSVPRules() {
        let now = Fixtures.now
        let personal = Fixtures.event(id: "personal", attendees: [])
        let linked = Fixtures.event(id: "linked", link: Fixtures.link("https://zoom.us/j/123456"))
        let pending = Fixtures.event(id: "pending", participationStatus: .pending)
        let tentative = Fixtures.event(id: "tentative", participationStatus: .tentative)
        let settings = EventSelectionSettings(
            nonAllDayAppearance: .show_inactive_without_meeting_link,
            personalAppearance: .show_inactive,
            pendingAppearance: .show_inactive,
            tentativeAppearance: .show_underlined
        )
        let result = EventSelection.nextEvent(from: [personal, linked, pending, tentative], settings: settings, now: now, calendar: Fixtures.calendar())
        XCTAssertEqual(result?.id, "linked")
        let showLinkless = EventSelectionSettings(nonAllDayAppearance: .show, personalAppearance: .show_active, pendingAppearance: .show, tentativeAppearance: .show)
        XCTAssertEqual(EventSelection.nextEvent(from: [personal], settings: showLinkless, now: now, calendar: Fixtures.calendar())?.id, "personal")
    }

    func testOngoingVisibilityBoundariesAndHandoff() {
        let now = Fixtures.now
        let running = Fixtures.event(id: "running", start: now.addingTimeInterval(-100), end: now.addingTimeInterval(3600))
        let next = Fixtures.event(id: "next", start: now.addingTimeInterval(600), end: now.addingTimeInterval(4200))
        let defaultSettings = EventSelectionSettings()
        XCTAssertEqual(EventSelection.nextEvent(from: [running, next], settings: defaultSettings, now: now, calendar: Fixtures.calendar())?.id, "running")
        XCTAssertEqual(EventSelection.nextEvent(from: [running, next], settings: defaultSettings, now: now.addingTimeInterval(1), calendar: Fixtures.calendar())?.id, "next")

        let immediate = EventSelectionSettings(ongoingEventVisibility: .hideImmediateAfter)
        XCTAssertEqual(EventSelection.nextEvent(from: [running, next], settings: immediate, now: now, calendar: Fixtures.calendar())?.id, "next")
        let atStart = Fixtures.event(id: "at-start", start: now, end: now.addingTimeInterval(3600))
        XCTAssertEqual(EventSelection.nextEvent(from: [atStart], settings: immediate, now: now, calendar: Fixtures.calendar())?.id, "at-start")

        let tenAfter = EventSelectionSettings(ongoingEventVisibility: .showTenMinAfter)
        let oldRunning = Fixtures.event(id: "old", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(3600))
        XCTAssertNil(EventSelection.nextEvent(from: [oldRunning], settings: tenAfter, now: now, calendar: Fixtures.calendar()))
        XCTAssertEqual(EventSelection.nextEvent(from: [oldRunning], settings: tenAfter, now: now.addingTimeInterval(-1), calendar: Fixtures.calendar())?.id, "old")
    }

    func testDefaultOngoingModeHandsOverFromOverlappingRunningEvents() {
        let now = Fixtures.now
        let first = Fixtures.event(id: "first", start: now.addingTimeInterval(-200), end: now.addingTimeInterval(3600))
        let second = Fixtures.event(id: "second", start: now.addingTimeInterval(-100), end: now.addingTimeInterval(3600))
        let next = Fixtures.event(id: "next", start: now.addingTimeInterval(599), end: now.addingTimeInterval(4200))
        let settings = EventSelectionSettings()
        XCTAssertEqual(EventSelection.nextEvent(from: [first, second, next], settings: settings, now: now, calendar: Fixtures.calendar())?.id, "next")
    }
}
