import AppKit
import SwiftUI
import Foundation
import XCTest
import HorizonLensCore
import HorizonLensProviders
import HorizonLensServices
@testable import HorizonLensApp

@MainActor
final class Pass2ARegressionTests: XCTestCase {
    func testDefaultDesktopCourtesyStaysVisible() async {
        let now = Date()
        let event = pass2AEvent(id: "courtesy-event", service: .googleMeet, start: now.addingTimeInterval(1800))
        let fixture = makePass2AFixture(events: [event], now: now)
        fixture.settings.set(true, for: .showFloatingPillOnNotchlessDisplays)
        await fixture.app.refresh()
        XCTAssertTrue(fixture.settings.value(for: .hideIslandInFullScreen))
        guard let screen = NSScreen.screens.first else {
            XCTFail("A real desktop screen is required")
            await fixture.app.stop()
            return
        }
        XCTAssertGreaterThan(screen.frame.width, 0)
        XCTAssertGreaterThan(screen.frame.height, 0)
        XCTAssertTrue(screen.frame.contains(screen.visibleFrame))

        let controller = IslandWindowController(app: fixture.app)
        controller.start()
        defer { controller.stop() }
        await pass2ASettle(0.5)
        XCTAssertTrue(Self.visibleRestingWindow(controller)?.isVisible == true)

        fixture.settings.set(false, for: .hideIslandInFullScreen)
        fixture.app.redraw()
        await pass2ASettle(0.05)
        XCTAssertTrue(Self.visibleRestingWindow(controller)?.isVisible == true)

        fixture.settings.set(true, for: .hideIslandInFullScreen)
        fixture.app.redraw()
        await pass2ASettle(0.05)
        XCTAssertTrue(Self.visibleRestingWindow(controller)?.isVisible == true)
        await fixture.app.stop()
    }

    func testIdleNotchHidesWingsWhenEnabledAndReappearsForMeeting() async {
        let now = Date()
        let fixture = makePass2AFixture(events: [], now: now)
        XCTAssertTrue(fixture.settings.value(for: .hideRestingNotchWhenIdle))
        let controller = IslandWindowController(app: fixture.app)
        controller.start()
        defer { controller.stop() }
        await pass2ASettle(0.1)

        let screen = controller.activeScreen ?? NSScreen.screens.first
        let isNotched = screen.map { !IslandWindowController.geometry(for: $0).isNotchless } ?? false
        if isNotched {
            XCTAssertNil(Self.visibleRestingWindow(controller), "Notched display should hide resting wings when no meetings are upcoming")
        }

        let event = pass2AEvent(id: "arriving-event", service: .zoom, start: now.addingTimeInterval(900))
        fixture.app.updateEventSnapshot([event])
        await pass2ASettle(0.1)
        if isNotched {
            XCTAssertTrue(Self.visibleRestingWindow(controller)?.isVisible == true)
        }
        await fixture.app.stop()
    }

    func testNotchlessDisplayHidesRestingPillByDefaultAndOpensAnchoredUnderMenuBarIcon() async {
        let now = Date()
        let event = pass2AEvent(id: "data-lunch", service: .googleMeet, start: now.addingTimeInterval(300))
        let fixture = makePass2AFixture(events: [event], now: now)
        fixture.settings.set(false, for: .hideIslandInFullScreen)
        await fixture.app.refresh()
        XCTAssertFalse(fixture.settings.value(for: .showFloatingPillOnNotchlessDisplays))

        let statusBar = StatusBarController(app: fixture.app)
        let controller = IslandWindowController(app: fixture.app)
        statusBar.isRestingSurfaceSuppressed = { [weak controller] in
            controller?.isRestingSurfaceSuppressedOnCurrentDisplay ?? false
        }
        controller.onRestingSurfaceSuppressionChange = { [weak statusBar] in
            statusBar?.render()
        }
        let screen = controller.activeScreen ?? NSScreen.screens.first!
        let mockStatusRect = CGRect(
            x: screen.frame.maxX - 180,
            y: screen.frame.maxY - 28,
            width: 120,
            height: 24
        )
        controller.statusButtonRectProvider = { mockStatusRect }

        statusBar.start()
        controller.start()
        defer {
            controller.stop()
            statusBar.stop()
        }

        controller.setGeometryForTesting(.notchlessDisplay(menuBarHeight: 28))
        await pass2ASettle(0.1)

        // Default notchless behavior: nothing sticks on desktop when collapsed.
        XCTAssertNil(Self.visibleRestingWindow(controller), "Notchless display must hide the floating pill by default")
        XCTAssertTrue(controller.isRestingSurfaceSuppressedOnCurrentDisplay)
        // Menu bar shows meeting text automatically since no resting pill is shown.
        XCTAssertGreaterThan(statusBar.statusItem.length, StatusBarController.iconOnlyWidth)

        // Clicking the menu bar icon expands the Liquid Glass Island anchored below the icon.
        statusBar.toggleIsland()
        await pass2ASettle(0.45)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertEqual(controller.panel.frame.size, IslandGeometryResolver.expandedSize)
        XCTAssertEqual(controller.panel.frame.maxX, screen.frame.maxX - 12, accuracy: 0.5)

        // Clicking the menu bar icon again dismisses the Island back to clean desktop.
        statusBar.toggleIsland()
        await pass2ASettle(0.15)
        XCTAssertFalse(controller.panel.isVisible)

        // Opting in to floating pill restores it and compacts the menu bar back to icon-only.
        fixture.settings.set(true, for: .showFloatingPillOnNotchlessDisplays)
        fixture.app.redraw()
        await pass2ASettle(0.15)
        XCTAssertFalse(controller.isRestingSurfaceSuppressedOnCurrentDisplay)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertEqual(controller.panel.frame.size, IslandGeometryResolver.restingPillSize)
        XCTAssertEqual(statusBar.statusItem.length, StatusBarController.iconOnlyWidth)

        await fixture.app.stop()
    }

    func testSettledIslandWindowFramesMatchTargetSizes() async {
        let now = Date()
        let event = pass2AEvent(id: "frame-event", service: .googleMeet, start: now.addingTimeInterval(3600))
        let fixture = makePass2AFixture(events: [event], now: now)
        fixture.settings.set(false, for: .useMatteBlackRestingNotch)
        fixture.settings.set(true, for: .showFloatingPillOnNotchlessDisplays)
        fixture.settings.set(false, for: .hideIslandInFullScreen)
        let controller = IslandWindowController(app: fixture.app)
        controller.start()
        defer { controller.stop() }
        await pass2ASettle(0.1)

        let screen = controller.activeScreen ?? NSScreen.screens.first
        let geometry = screen.map { IslandWindowController.geometry(for: $0) }
        let expectedCenter = geometry?.cutoutRect?.midX ?? screen?.frame.midX ?? 0
        XCTAssertEqual(controller.panel.frame.size, IslandGeometryResolver.restingPillSize)
        XCTAssertEqual(controller.panel.frame.midX, expectedCenter, accuracy: 0.5)

        fixture.app.expandIsland(source: .explicit)
        await pass2ASettle(0.45)
        XCTAssertEqual(controller.panel.frame.size, IslandGeometryResolver.expandedSize)
        XCTAssertEqual(controller.panel.frame.midX, expectedCenter, accuracy: 0.5)

        fixture.app.presentIncomingAlert(for: event)
        await pass2ASettle(0.45)
        XCTAssertEqual(controller.panel.frame.size, IslandGeometryResolver.alertSize)
        XCTAssertEqual(controller.panel.frame.midX, expectedCenter, accuracy: 0.5)
        await fixture.app.stop()
    }

    func testBezelOffscreenRenderZeroPixelsInCameraCutout() async {
        let now = Date()
        for (service, minutes) in [(MeetingServiceID.googleMeet, 28), (MeetingServiceID.zoom, 4)] {
            let event = pass2AEvent(
                id: "bezel-\(service.rawValue)",
                service: service,
                start: now.addingTimeInterval(TimeInterval(minutes * 60))
            )
            let fixture = makePass2AFixture(events: [event], now: now)
            let width: CGFloat = 420
            let height: CGFloat = 32
            let cutoutWidth: CGFloat = 185
            let shoulder: CGFloat = 10
            let bezel = NotchBezelView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            bezel.wantsLayer = true
            let hosted = NSHostingView(rootView: BezelRestingView(
                app: fixture.app,
                cutoutWidth: cutoutWidth,
                compact: false,
                shoulderInset: shoulder
            ))
            hosted.frame = bezel.bounds
            hosted.autoresizingMask = [.width, .height]
            bezel.addSubview(hosted)
            hosted.layoutSubtreeIfNeeded()
            bezel.layoutSubtreeIfNeeded()

            guard let bitmap = Self.renderAt2x(bezel) else {
                XCTFail("Could not render the bezel")
                await fixture.app.stop()
                continue
            }
            let litPixels = Self.foregroundPixels(
                in: bitmap,
                x: Int(((width - cutoutWidth) / 2) * 2),
                y: 0,
                width: Int(cutoutWidth * 2),
                height: bitmap.pixelsHigh
            )
            XCTAssertEqual(litPixels, 0, "Camera dead-zone leaked foreground pixels for \(service.rawValue)")

            let insets = (0...Int(shoulder * 2)).map { row in
                Self.leftInset(in: bitmap, row: row)
            }
            XCTAssertLessThanOrEqual(insets.first ?? 999, 1, "The top edge must start at zero inset")
            XCTAssertGreaterThanOrEqual(insets.last ?? 0, Int(shoulder * 2) - 2)
            for pair in zip(insets, insets.dropFirst()) where pair.1 + 1 < pair.0 {
                XCTFail("Concave shoulder inset decreased at 2× row \(pair.0)")
            }
            await fixture.app.stop()
        }
    }

    func testLocalizedTimeColumnWidthFitsFinnishAndSpanish() {
        for (identifier, sample) in [
            ("fi_FI", "11:59 ip."),
            ("es_ES", "11:59 p. m.")
        ] {
            let locale = Locale(identifier: identifier)
            let renderedWidth = IslandTextMetrics.measuredWidth(sample, font: IslandTextMetrics.timeFont)
            let slotWidth = IslandTextMetrics.localizedTimeColumnWidth(
                timeFormat: .twelveHour,
                locale: locale
            )
            XCTAssertGreaterThanOrEqual(slotWidth, renderedWidth, "\(identifier) time column clips \(sample)")
        }
    }

    private static func visibleRestingWindow(_ controller: IslandWindowController) -> NSWindow? {
        if controller.panel.isVisible { return controller.panel }
        return controller.bezelPanel?.isVisible == true ? controller.bezelPanel : nil
    }

    private static func renderAt2x(_ view: NSView) -> NSBitmapImageRep? {
        let scale: CGFloat = 2
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width * scale),
            pixelsHigh: Int(view.bounds.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private static func foregroundPixels(
        in bitmap: NSBitmapImageRep,
        x: Int,
        y: Int,
        width: Int,
        height: Int
    ) -> Int {
        var count = 0
        for row in y..<(y + height) {
            for column in x..<(x + width) {
                let pixel = Self.pixel(in: bitmap, x: column, y: row)
                if pixel.alpha > 32 && max(pixel.red, max(pixel.green, pixel.blue)) > 32 {
                    count += 1
                }
            }
        }
        return count
    }

    private static func leftInset(in bitmap: NSBitmapImageRep, row: Int) -> Int {
        guard row >= 0, row < bitmap.pixelsHigh else { return bitmap.pixelsWide }
        for column in 0..<bitmap.pixelsWide {
            if Self.pixel(in: bitmap, x: column, y: row).alpha > 32 { return column }
        }
        return bitmap.pixelsWide
    }

    private static func pixel(
        in bitmap: NSBitmapImageRep,
        x: Int,
        y: Int
    ) -> (red: Int, green: Int, blue: Int, alpha: Int) {
        guard let data = bitmap.bitmapData,
              x >= 0, x < bitmap.pixelsWide,
              y >= 0, y < bitmap.pixelsHigh else { return (0, 0, 0, 0) }
        let offset = y * bitmap.bytesPerRow + x * bitmap.samplesPerPixel
        return (
            Int(data[offset]),
            Int(data[offset + 1]),
            Int(data[offset + 2]),
            Int(data[offset + 3])
        )
    }
}

private final class Pass2AClock: Clock, @unchecked Sendable {
    var now: Date

    init(now: Date) {
        self.now = now
    }
}

private final class Pass2AProvider: CalendarProvider, @unchecked Sendable {
    let id = CalendarProviderID.macOSEventKit
    let calendar = CalendarModel(title: "Work", id: "calendar", source: "Test")
    let events: [EventModel]

    init(events: [EventModel]) {
        self.events = events
    }

    func refreshSources() async {}
    func fetchCalendars() async throws -> [CalendarModel] { [calendar] }
    func fetchEvents(for calendars: [CalendarModel], from: Date, to: Date) async throws -> [EventModel] { events }
    func cancelPendingOperations() async {}
}

@MainActor
private final class Pass2AWorkspace: WorkspaceOpening {
    func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult { .opened }
    func discoverHTTPSHandlers() -> [Browser] { [] }
    func isApplicationInstalled(bundleID: String) -> Bool { false }
    func shareEmail(recipients: [String], subject: String) async -> Bool { true }
}

private struct Pass2AFixture {
    let app: AppController
    let settings: InMemorySettingsStore
}

@MainActor
private func makePass2AFixture(events: [EventModel] = [], now: Date = Date()) -> Pass2AFixture {
    let settings = InMemorySettingsStore()
    settings.set(["calendar"], for: .selectedCalendarIDs)
    settings.set(ShowEventsForPeriod.today_n_tomorrow, for: .showEventsForPeriod)
    let clock = Pass2AClock(now: now)
    let coordinator = CalendarCoordinator(
        provider: Pass2AProvider(events: events),
        selectedCalendarIDs: ["calendar"],
        clock: clock
    )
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
        opener: SystemMeetingOpener(workspace: Pass2AWorkspace()),
        notificationScheduler: scheduler,
        snoozeService: SnoozeService(sink: notifications),
        clock: clock
    )
    app.updateEventSnapshot(events)
    return Pass2AFixture(app: app, settings: settings)
}

private func pass2AEvent(
    id: String,
    service: MeetingServiceID,
    start: Date
) -> EventModel {
    EventModel(
        id: id,
        calendar: CalendarModel(title: "Work", id: "calendar", source: "Test"),
        title: "Planning",
        meetingLink: MeetingLink(
            service: service,
            url: URL(string: "https://example.com/\(id)")!
        ),
        startDate: start,
        endDate: start.addingTimeInterval(1800)
    )
}

@MainActor
private func pass2ASettle(_ duration: TimeInterval) async {
    do {
        try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
    } catch {
        return
    }
    for _ in 0..<3 { await Task.yield() }
}
