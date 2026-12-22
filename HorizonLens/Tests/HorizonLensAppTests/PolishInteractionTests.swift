import AppKit
import Foundation
import HorizonLensCore
import HorizonLensProviders
import HorizonLensServices
import XCTest
@testable import HorizonLensApp

private final class PolishTestClock: Clock, @unchecked Sendable {
    var now: Date
    init(now: Date) { self.now = now }
}

@MainActor
private final class PolishMessageCenter: AppMessageCenter {
    func present(_ message: AppMessage) async {}
}

@MainActor
private final class PolishWorkspace: WorkspaceOpening {
    var calls: [(url: URL, destination: OpeningDestination)] = []

    func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult {
        calls.append((url, destination))
        return .opened
    }

    func discoverHTTPSHandlers() -> [Browser] { [] }
    func isApplicationInstalled(bundleID: String) -> Bool { false }
    func shareEmail(recipients: [String], subject: String) async -> Bool { true }
}

private final class PolishCalendarProvider: CalendarProvider, @unchecked Sendable {
    let id = CalendarProviderID.macOSEventKit
    let calendar = CalendarModel(title: "Work", id: "calendar", source: "Test")
    let events: [EventModel]

    init(events: [EventModel]) { self.events = events }

    func refreshSources() async {}
    func fetchCalendars() async throws -> [CalendarModel] { [calendar] }
    func fetchEvents(for calendars: [CalendarModel], from: Date, to: Date) async throws -> [EventModel] { events }
    func cancelPendingOperations() async {}
}

@MainActor
final class PolishInteractionTests: XCTestCase {
    func testTrackingAreasUseActiveAlwaysOnBothHostsAndCorridorBridgesGap() async {
        let host = TrackingHostView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        host.updateTrackingAreas()
        let bezel = NotchBezelView(frame: NSRect(x: 0, y: 0, width: 300, height: 32))
        bezel.updateTrackingAreas()
        for view in [host, bezel] {
            XCTAssertTrue(view.trackingAreas.contains { area in
                area.options.contains(.activeAlways) && area.options.contains(.inVisibleRect)
            })
        }

        let fixture = makeFixture(events: [], now: Date())
        let controller = IslandWindowController(app: fixture.app)
        controller.panel.setFrame(NSRect(x: 0, y: 100, width: 576, height: 176), display: true)
        controller.panel.orderFront(nil)
        controller.hoverAnchorRect = NSRect(x: 0, y: 284, width: 316, height: 36)
        XCTAssertTrue(controller.corridorContains(CGPoint(x: 100, y: 280)))
        XCTAssertGreaterThan(
            IslandGeometryResolver.collapseGrace,
            IslandGeometryResolver.morphDuration
        )
        controller.stop()
        await fixture.app.stop()
    }

    func testPassiveHoverDoesNotBecomeKeyWhileExplicitActivationDoes() async {
        let fixture = makeFixture(events: [makeEvent(id: "event", start: Date().addingTimeInterval(3600))], now: Date())
        fixture.settings.set(false, for: .hideIslandInFullScreen)
        let controller = IslandWindowController(app: fixture.app)
        controller.start()
        fixture.app.expandIsland(source: .passiveHover)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(controller.keyRequestCount, 0)
        XCTAssertFalse(controller.panel.isKeyWindow)

        fixture.app.collapseIsland()
        fixture.app.expandIsland(source: .explicit)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(controller.keyRequestCount, 1)
        fixture.app.collapseIsland()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertFalse(controller.panel.isKeyWindow)
        controller.stop()
        await fixture.app.stop()
    }

    func testStaleFocusClearedOnCollapseAndExpiredEventCannotBeJoined() async {
        let now = Date()
        let fixture = makeFixture(events: [], now: now)
        let expired = makeEvent(
            id: "expired",
            title: "Expired",
            start: now.addingTimeInterval(-7200),
            end: now.addingTimeInterval(-3600)
        )
        let next = makeEvent(id: "next", start: now.addingTimeInterval(3600))
        fixture.app.updateEventSnapshot([expired, next])
        fixture.app.selectEvent(expired)
        fixture.app.collapseIsland()
        XCTAssertNil(fixture.app.focusedEventID)
        fixture.app.updateEventSnapshot([expired, next])
        XCTAssertEqual(fixture.app.restingEvent?.id, next.id)
        XCTAssertEqual(fixture.app.focusedEvent?.id, next.id)
        fixture.app.joinRestingFromUI()
        await waitForCalls(fixture.workspace, count: 1)
        XCTAssertEqual(fixture.workspace.calls.count, 1)
        XCTAssertEqual(fixture.workspace.calls.first?.url.absoluteString, "https://example.com/next")
        await fixture.app.stop()
    }

    func testKeyboardNavigationAcrossMoreThanFourAgendaRowsAndDoubleClickJoinOnce() async {
        let now = Date()
        let events = (0..<6).map { index in
            makeEvent(
                id: "event-\(index)",
                start: now.addingTimeInterval(3600 + Double(index) * 60),
                end: now.addingTimeInterval(5400 + Double(index) * 60)
            )
        }
        let fixture = makeFixture(events: events, now: now)
        fixture.app.expandIsland()
        let panel = IslandPanel(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.app = fixture.app
        for _ in 0..<4 {
            panel.keyDown(with: keyEvent(keyCode: 125))
        }
        XCTAssertEqual(fixture.app.focusedEventID, "event-4")
        panel.keyDown(with: keyEvent(keyCode: 36))
        await waitForCalls(fixture.workspace, count: 1)
        XCTAssertEqual(fixture.workspace.calls.count, 1)
        XCTAssertEqual(fixture.workspace.calls.first?.url.absoluteString, "https://example.com/event-4")

        fixture.app.activateAgendaEvent(events[5], at: now)
        fixture.app.activateAgendaEvent(events[5], at: now.addingTimeInterval(0.1))
        await waitForCalls(fixture.workspace, count: 2)
        XCTAssertEqual(fixture.workspace.calls.count, 2)
        XCTAssertEqual(fixture.workspace.calls.last?.url.absoluteString, "https://example.com/event-5")
        await fixture.app.stop()
    }

    func testHideMeetingNamesAppliesAcrossIslandStatusAlertAndAccessibilityPolicy() {
        let now = Date()
        let event = makeEvent(id: "private", title: "Secret roadmap", start: now.addingTimeInterval(3600))
        let fixture = makeFixture(events: [event], now: now)
        fixture.settings.set(true, for: .hideMeetingTitle)
        fixture.app.presentIncomingAlert(for: event)
        XCTAssertEqual(fixture.app.displayTitle(for: event), "Meeting")
        XCTAssertEqual(fixture.app.statusPresentation.title, "Meeting")
        XCTAssertEqual(fixture.app.displayTitle(for: fixture.app.restingEvent!), "Meeting")
        XCTAssertEqual(fixture.app.displayTitle(for: fixture.app.alertEvent!), "Meeting")
    }

    func testAlertJoinUsesAlertEventInsteadOfFocusedEvent() async {
        let now = Date()
        let focused = makeEvent(id: "focused", start: now.addingTimeInterval(3600))
        let alert = makeEvent(id: "alert-target", start: now.addingTimeInterval(7200))
        let fixture = makeFixture(events: [focused, alert], now: now)
        fixture.app.selectEvent(focused)
        fixture.app.presentIncomingAlert(for: alert)
        fixture.app.joinAlertFromUI()
        await waitForCalls(fixture.workspace, count: 1)
        XCTAssertEqual(fixture.workspace.calls.count, 1)
        XCTAssertEqual(fixture.workspace.calls.first?.url.absoluteString, "https://example.com/alert-target")
        await fixture.app.stop()
    }

    func testTransientAlertDismissalDoesNotPersistDismissedEvents() async {
        let now = Date()
        let event = makeEvent(id: "alert", start: now.addingTimeInterval(3600))
        let fixture = makeFixture(events: [event], now: now)
        fixture.app.presentIncomingAlert(for: event)
        fixture.app.dismissAlertFromUI()
        XCTAssertEqual(fixture.app.islandState, .collapsed)
        XCTAssertNil(fixture.app.alertEventID)
        XCTAssertTrue(fixture.app.dismissalStore.records.isEmpty)
        await fixture.app.stop()
    }

    private func makeFixture(events: [EventModel], now: Date) -> (
        app: AppController,
        workspace: PolishWorkspace,
        settings: InMemorySettingsStore,
        scheduler: NotificationScheduler
    ) {
        let settings = InMemorySettingsStore()
        settings.set(["calendar"], for: .selectedCalendarIDs)
        settings.set(ShowEventsForPeriod.today_n_tomorrow, for: .showEventsForPeriod)
        let clock = PolishTestClock(now: now)
        let provider = PolishCalendarProvider(events: events)
        let coordinator = CalendarCoordinator(
            provider: provider,
            selectedCalendarIDs: ["calendar"],
            clock: clock
        )
        let workspace = PolishWorkspace()
        let messageCenter = PolishMessageCenter()
        let opener = SystemMeetingOpener(workspace: workspace, messageCenter: messageCenter)
        let notifications = UserNotificationsAdapter()
        let scheduler = NotificationScheduler(
            sink: notifications,
            clock: clock,
            settingsStore: settings,
            observesSettings: false
        )
        let app = AppController(
            calendarCoordinator: coordinator,
            settings: settings,
            opener: opener,
            notificationScheduler: scheduler,
            snoozeService: SnoozeService(sink: notifications),
            messageCenter: messageCenter,
            clock: clock
        )
        app.updateEventSnapshot(events)
        return (app, workspace, settings, scheduler)
    }

    private func makeEvent(
        id: String,
        title: String? = nil,
        start: Date,
        end: Date? = nil
    ) -> EventModel {
        let link = MeetingLink(
            service: .other,
            url: URL(string: "https://example.com/\(id)")!
        )
        return EventModel(
            id: id,
            calendar: CalendarModel(title: "Work", id: "calendar", source: "Test"),
            title: title ?? "Meeting \(id)",
            status: .confirmed,
            participationStatus: .accepted,
            meetingLink: link,
            startDate: start,
            endDate: end ?? start.addingTimeInterval(1800),
            attendees: [EventAttendee(
                name: "Current User",
                status: .accepted,
                isCurrentUser: true
            )]
        )
    }

    private func keyEvent(keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private func waitForCalls(_ workspace: PolishWorkspace, count: Int) async {
        for _ in 0..<50 {
            if workspace.calls.count >= count { return }
            await Task.yield()
        }
    }
}
