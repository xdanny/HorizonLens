import Foundation
import XCTest
@testable import HorizonLensCore
@testable import HorizonLensProviders

actor FakeEventKitBackend: EventKitBackend {
    var permission: EventKitPermissionState
    var calendarSnapshots: [EventKitCalendarSnapshot]
    var eventSnapshots: [EventKitEventSnapshot]
    var missingIDs: Set<String>
    private(set) var queryCount = 0

    init(
        permission: EventKitPermissionState = .fullAccess,
        calendars: [EventKitCalendarSnapshot] = [],
        events: [EventKitEventSnapshot] = [],
        missingIDs: Set<String> = []
    ) {
        self.permission = permission
        self.calendarSnapshots = calendars
        self.eventSnapshots = events
        self.missingIDs = missingIDs
    }

    func setInventory(calendars: [EventKitCalendarSnapshot], missingIDs: Set<String>) {
        calendarSnapshots = calendars
        self.missingIDs = missingIDs
    }

    func permissionState() -> EventKitPermissionState { permission }
    func requestPermission() -> EventKitPermissionState { permission }

    func fetchCalendars() -> [EventKitCalendarSnapshot] { calendarSnapshots }

    func fetchEvents(calendarIDs: Set<String>, from: Date, to: Date) throws -> [EventKitEventSnapshot] {
        queryCount += 1
        let missing = missingIDs.intersection(calendarIDs)
        if !missing.isEmpty { throw EventKitBackendError.missingSelectedCalendars(missing) }
        return eventSnapshots.filter { calendarIDs.contains($0.calendarID) }
    }
}

final class EventKitProviderTests: XCTestCase {
    private var calendar = Calendar(identifier: .gregorian)

    override func setUp() {
        super.setUp()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        self.calendar = calendar
    }

    func testWriteOnlyIsNotReadAccess() async throws {
        let backend = FakeEventKitBackend(permission: .writeOnly)
        let provider = EventKitCalendarProvider(backend: backend, calendar: calendar)
        do {
            _ = try await provider.fetchCalendars()
            XCTFail("write-only must not enumerate calendars as readable")
        } catch EventKitBackendError.permissionRequired(let state) {
            XCTAssertEqual(state, .writeOnly)
        }
        let queryCount = await backend.queryCount
        XCTAssertEqual(queryCount, 0)
    }

    func testOccurrenceIdentityScriptIdentifierAndLocalMidnightInference() async throws {
        let start = Date(timeIntervalSince1970: 1_704_067_200) // 2024-01-01 00:00:00 UTC
        let end = start.addingTimeInterval(86_400)
        let snapshot = EventKitEventSnapshot(
            calendarID: "cal-1",
            calendarItemIdentifier: "series-item",
            startDate: start,
            endDate: end
        )
        let calendarModel = CalendarModel(title: "Work", id: "cal-1")
        let backend = FakeEventKitBackend(
            calendars: [EventKitCalendarSnapshot(title: "Work", id: "cal-1")],
            events: [snapshot]
        )
        let provider = EventKitCalendarProvider(backend: backend, calendar: calendar)
        let events = try await provider.fetchEvents(for: [calendarModel], from: start, to: end.addingTimeInterval(1))
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].id, "series-item:\(Int(start.timeIntervalSince1970))")
        XCTAssertEqual(events[0].scriptIdentifier, "series-item")
        XCTAssertEqual(events[0].calendarOpenURL?.absoluteString, "ical://ekevent/series-item")
        XCTAssertTrue(events[0].isAllDay)
    }

    func testMissingSelectionReturnsFreshInventoryAndDoesNotReturnPartialEvents() async throws {
        let calendarModel = CalendarModel(title: "Work", id: "missing")
        let backend = FakeEventKitBackend(
            calendars: [EventKitCalendarSnapshot(title: "Fresh", id: "fresh")],
            events: [EventKitEventSnapshot(calendarID: "other", calendarItemIdentifier: "other", startDate: Date(), endDate: Date())],
            missingIDs: ["missing"]
        )
        let provider = EventKitCalendarProvider(backend: backend, calendar: calendar)
        do {
            _ = try await provider.fetchEvents(for: [calendarModel], from: Date(), to: Date().addingTimeInterval(60))
            XCTFail("missing selection must fail")
        } catch let error as EventKitMissingSelectionError {
            XCTAssertEqual(error.missingCalendarIDs, ["missing"])
            XCTAssertEqual(error.freshCalendars.map(\.id), ["fresh"])
        }
    }

    func testGmailHeuristicIsBestEffort() {
        XCTAssertEqual(
            EventKitCalendarProvider.gmailAccountEmail(from: "Source mailto:Person+tag@gmail.com"),
            "Person+tag@gmail.com"
        )
        XCTAssertNil(EventKitCalendarProvider.gmailAccountEmail(from: "not an account"))
    }
}
