import Foundation
import XCTest
@testable import HorizonLensCore
@testable import HorizonLensProviders

enum FakeCalendarProviderError: Error {
    case failed
}

actor FakeCalendarProvider: CalendarProvider {
    let id: CalendarProviderID
    var calendarsResult: Result<[CalendarModel], Error>
    var eventsResult: Result<[EventModel], Error>
    private(set) var calendarCalls = 0
    private(set) var eventCalls = 0
    private(set) var activeCalls = 0
    private(set) var maximumActiveCalls = 0
    private(set) var cancelCount = 0
    private var holdNextCalendars = false
    private var calendarReleases: [CheckedContinuation<Void, Never>] = []
    private var calendarWaiters: [CheckedContinuation<Int, Never>] = []
    private var calendarWaitCursor = 0

    init(
        id: CalendarProviderID,
        calendars: [CalendarModel],
        events: [EventModel]
    ) {
        self.id = id
        calendarsResult = .success(calendars)
        eventsResult = .success(events)
    }

    func refreshSources() async {}

    func fetchCalendars() async throws -> [CalendarModel] {
        calendarCalls += 1
        activeCalls += 1
        maximumActiveCalls = max(maximumActiveCalls, activeCalls)
        defer { activeCalls -= 1 }
        if holdNextCalendars {
            holdNextCalendars = false
            for waiter in calendarWaiters { waiter.resume(returning: calendarCalls) }
            calendarWaiters.removeAll()
            await withCheckedContinuation { calendarReleases.append($0) }
        } else if !calendarWaiters.isEmpty {
            for waiter in calendarWaiters { waiter.resume(returning: calendarCalls) }
            calendarWaiters.removeAll()
        }
        return try calendarsResult.get()
    }

    func fetchEvents(for calendars: [CalendarModel], from: Date, to: Date) async throws -> [EventModel] {
        eventCalls += 1
        return try eventsResult.get()
    }

    func cancelPendingOperations() async {
        cancelCount += 1
    }

    func setCalendarsResult(_ result: Result<[CalendarModel], Error>) {
        calendarsResult = result
    }

    func setEventsResult(_ result: Result<[EventModel], Error>) {
        eventsResult = result
    }

    func holdNextCalendarFetch() {
        holdNextCalendars = true
    }

    func waitForCalendarCall() async -> Int {
        if calendarWaitCursor < calendarCalls {
            defer { calendarWaitCursor += 1 }
            return calendarCalls
        }
        return await withCheckedContinuation { calendarWaiters.append($0) }
    }

    func releaseCalendarFetch() {
        guard !calendarReleases.isEmpty else { return }
        calendarReleases.removeFirst().resume(returning: ())
    }
}

@MainActor
final class CalendarCoordinatorTests: XCTestCase {
    private let calendarModel = CalendarModel(title: "Calendar", id: "cal")
    private let event = EventModel(
        id: "event",
        calendar: CalendarModel(title: "Calendar", id: "cal"),
        startDate: Date(timeIntervalSince1970: 100),
        endDate: Date(timeIntervalSince1970: 200)
    )

    private func coordinator(
        _ provider: any CalendarProvider,
        throttle: TimeInterval = 0,
        timeout: TimeInterval = 0.2
    ) -> CalendarCoordinator {
        CalendarCoordinator(
            provider: provider,
            selectedCalendarIDs: ["cal"],
            refreshThrottle: throttle,
            phaseTimeout: timeout
        )
    }

    func testFailedRefreshPreservesLastKnownGoodAndLaterSuccessClearsStale() async {
        let provider = FakeCalendarProvider(id: .macOSEventKit, calendars: [calendarModel], events: [event])
        let coordinator = coordinator(provider)
        await coordinator.requestRefresh()
        XCTAssertEqual(coordinator.events.map(\.id), ["event"])
        let firstSuccess = coordinator.health.lastSuccessfulRefresh

        await provider.setCalendarsResult(.failure(FakeCalendarProviderError.failed))
        await coordinator.requestRefresh()
        XCTAssertEqual(coordinator.events.map(\.id), ["event"])
        XCTAssertEqual(coordinator.calendars.map(\.id), ["cal"])
        XCTAssertTrue(coordinator.health.isStale)
        XCTAssertEqual(coordinator.health.lastSuccessfulRefresh, firstSuccess)

        await provider.setCalendarsResult(.success([calendarModel]))
        await coordinator.requestRefresh()
        XCTAssertFalse(coordinator.health.isStale)
        XCTAssertNil(coordinator.health.lastErrorDescription)
    }

    func testPhaseTimeoutPreservesLastKnownGoodEvents() async {
        let provider = FakeCalendarProvider(id: .macOSEventKit, calendars: [calendarModel], events: [event])
        let coordinator = coordinator(provider, timeout: 0.01)
        await coordinator.requestRefresh()
        await provider.holdNextCalendarFetch()
        await coordinator.requestRefresh()
        XCTAssertEqual(coordinator.events.map(\.id), ["event"])
        XCTAssertTrue(coordinator.health.isStale)
        await provider.releaseCalendarFetch()
    }

    func testMissingEventKitSelectionExposesInventoryButPreservesEvents() async {
        let start = Date(timeIntervalSince1970: 100)
        let snapshot = EventKitEventSnapshot(
            calendarID: "cal",
            calendarItemIdentifier: "item",
            startDate: start,
            endDate: start.addingTimeInterval(100)
        )
        let backend = FakeEventKitBackend(
            calendars: [EventKitCalendarSnapshot(title: "Calendar", id: "cal")],
            events: [snapshot]
        )
        let provider = EventKitCalendarProvider(backend: backend, calendar: .current)
        let coordinator = CalendarCoordinator(provider: provider, selectedCalendarIDs: ["cal"], refreshThrottle: 0)
        await coordinator.requestRefresh()
        XCTAssertEqual(coordinator.events.count, 1)

        await backend.setInventory(
            calendars: [EventKitCalendarSnapshot(title: "Fresh", id: "fresh")],
            missingIDs: ["cal"]
        )
        await coordinator.requestRefresh()
        XCTAssertEqual(coordinator.calendars.map(\.id), ["fresh"])
        XCTAssertEqual(coordinator.events.count, 1)
        XCTAssertTrue(coordinator.health.isStale)
    }

    func testFailedProviderSwitchPreservesActiveProviderDataAndSelections() async {
        let old = FakeCalendarProvider(id: .macOSEventKit, calendars: [calendarModel], events: [event])
        let candidate = FakeCalendarProvider(id: .googleCalendar, calendars: [], events: [])
        await candidate.setCalendarsResult(.failure(FakeCalendarProviderError.failed))
        let coordinator = CalendarCoordinator(
            providers: [.macOSEventKit: old, .googleCalendar: candidate],
            initialProvider: .macOSEventKit,
            selectedCalendarIDsByProvider: [.macOSEventKit: ["cal"], .googleCalendar: ["google"]],
            refreshThrottle: 0
        )
        await coordinator.requestRefresh()
        let result = await coordinator.changeProvider(.googleCalendar, signOut: false)
        if case .failure = result {} else { XCTFail("Expected candidate failure") }
        XCTAssertEqual(coordinator.activeProvider, .macOSEventKit)
        XCTAssertEqual(coordinator.calendars.map(\.id), ["cal"])
        XCTAssertEqual(coordinator.events.map(\.id), ["event"])
        XCTAssertEqual(coordinator.selectedCalendarIDs, ["cal"])
    }

    func testRefreshBurstHasOnePipelineAndOneTrailingRequest() async {
        let provider = FakeCalendarProvider(id: .macOSEventKit, calendars: [calendarModel], events: [event])
        let coordinator = coordinator(provider, throttle: 0.01)
        await provider.holdNextCalendarFetch()
        let first = Task { await coordinator.requestRefresh() }
        _ = await provider.waitForCalendarCall()
        let second = Task { await coordinator.requestRefresh() }
        let third = Task { await coordinator.requestRefresh() }
        await provider.releaseCalendarFetch()
        _ = await provider.waitForCalendarCall()
        await first.value
        await second.value
        await third.value
        await coordinator.waitForIdle()
        let calls = await provider.calendarCalls
        let maximum = await provider.maximumActiveCalls
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(maximum, 1)
    }

    func testSuccessfulSwitchInvalidatesLateOldRefreshAndPreservesCandidateSelection() async {
        let oldCalendar = calendarModel
        let newCalendar = CalendarModel(title: "New", id: "new")
        let newEvent = EventModel(
            id: "new-event",
            calendar: newCalendar,
            startDate: Date(timeIntervalSince1970: 300),
            endDate: Date(timeIntervalSince1970: 400)
        )
        let old = FakeCalendarProvider(id: .macOSEventKit, calendars: [oldCalendar], events: [event])
        let candidate = FakeCalendarProvider(id: .googleCalendar, calendars: [newCalendar], events: [newEvent])
        let coordinator = CalendarCoordinator(
            providers: [.macOSEventKit: old, .googleCalendar: candidate],
            initialProvider: .macOSEventKit,
            selectedCalendarIDsByProvider: [.macOSEventKit: ["cal"], .googleCalendar: ["new"]],
            refreshThrottle: 0
        )
        await coordinator.requestRefresh()
        await old.holdNextCalendarFetch()
        let oldRefresh = Task { await coordinator.requestRefresh() }
        _ = await old.waitForCalendarCall()

        let selection = await coordinator.changeProvider(.googleCalendar, signOut: false)
        XCTAssertEqual(selection, .success)
        XCTAssertEqual(coordinator.activeProvider, .googleCalendar)
        XCTAssertEqual(coordinator.selectedCalendarIDs, ["new"])
        XCTAssertEqual(coordinator.events.map(\.id), ["new-event"])

        await old.releaseCalendarFetch()
        await oldRefresh.value
        XCTAssertEqual(coordinator.activeProvider, .googleCalendar)
        XCTAssertEqual(coordinator.events.map(\.id), ["new-event"])
        XCTAssertEqual(coordinator.selectedCalendarIDs, ["new"])
    }

    func testCancelledCandidateAndLateResponseDoNotReplaceActiveData() async {
        let old = FakeCalendarProvider(id: .macOSEventKit, calendars: [calendarModel], events: [event])
        let candidate = FakeCalendarProvider(id: .googleCalendar, calendars: [CalendarModel(title: "New", id: "new")], events: [])
        let coordinator = CalendarCoordinator(
            providers: [.macOSEventKit: old, .googleCalendar: candidate],
            initialProvider: .macOSEventKit,
            selectedCalendarIDsByProvider: [.macOSEventKit: ["cal"]],
            refreshThrottle: 0
        )
        await coordinator.requestRefresh()
        await candidate.holdNextCalendarFetch()
        let switching = Task { await coordinator.changeProvider(.googleCalendar, signOut: false) }
        _ = await candidate.waitForCalendarCall()
        await coordinator.stop()
        await candidate.releaseCalendarFetch()
        let result = await switching.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(coordinator.activeProvider, .macOSEventKit)
        XCTAssertEqual(coordinator.events.map(\.id), ["event"])
    }
}
