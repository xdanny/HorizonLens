import AppKit
@preconcurrency import Carbon
import Foundation
import UserNotifications
import XCTest
import HorizonLensCore
import HorizonLensProviders
import HorizonLensServices
@testable import HorizonLensApp

@MainActor
final class Pass1BRegressionTests: XCTestCase {
    func testStatusBarMenuReachableWhenIslandDisabledAndRightClickOpensMenu() async {
        let fixture = makeFixture()
        fixture.settings.set(false, for: .islandEnabled)
        let status = StatusBarController(app: fixture.app)
        status.start()
        var menuPresentations = 0
        status.contextMenuPresentationHandler = { _, _ in menuPresentations += 1 }

        status.handleStatusItemAction(event: mouseEvent(.leftMouseUp))
        XCTAssertEqual(menuPresentations, 1, "Primary click must open the menu when Island is disabled")

        fixture.settings.set(true, for: .islandEnabled)
        status.handleStatusItemAction(event: mouseEvent(.rightMouseUp))
        XCTAssertEqual(menuPresentations, 2, "Right click must always open the menu")
        XCTAssertEqual(fixture.workspace.calls.count, 0, "Right click must never join a call")

        fixture.settings.set(false, for: .islandEnabled)
        status.showOpenMenu()
        XCTAssertEqual(menuPresentations, 3, "Open Menu must use the menu when Island is disabled")

        fixture.settings.set(["calendar"], for: .selectedCalendarIDs)
        fixture.settings.set(ShowEventsForPeriod.today_n_tomorrow, for: .showEventsForPeriod)
        fixture.settings.set(EventTimeFormat.show_under_title, for: .eventTimeFormat)
        fixture.app.updateEventSnapshot([makeEvent(id: "status-event")])
        status.render()
        XCTAssertNotNil(status.stackedHost)
        XCTAssertEqual(status.stackedHost?.frame.height, 22)
        XCTAssertTrue(status.statusItem.button?.target === status)
        XCTAssertNotNil(status.statusItem.button?.action)
        let customActions = status.statusItem.button?.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]
        XCTAssertTrue(customActions?.contains { $0.name == "Show Menu" } == true)
        XCTAssertGreaterThanOrEqual(status.statusItem.length, 60)
        XCTAssertLessThanOrEqual(status.statusItem.length, 180)

        let host = StatusBarStackedHostView(frame: NSRect(x: 0, y: 0, width: 160, height: 22))
        XCTAssertNil(host.hitTest(.zero))
        XCTAssertLessThanOrEqual(StatusBarStackedView.height, 22)

        fixture.settings.set(true, for: .islandEnabled)
        status.render()
        XCTAssertEqual(status.statusItem.length, StatusBarController.iconOnlyWidth, "Status bar should stay icon-only by default while Island is enabled")
        XCTAssertEqual(status.statusItem.button?.attributedTitle.string, "")
        XCTAssertNil(status.stackedHost)

        fixture.settings.set(false, for: .islandEnabled)
        fixture.app.updateEventSnapshot([])
        status.render()
        XCTAssertEqual(status.statusItem.length, StatusBarController.iconOnlyWidth)
        XCTAssertEqual(status.statusItem.button?.attributedTitle.string, "")
        XCTAssertNotNil(status.statusItem.button?.image)
        status.stop()
        await fixture.app.stop()
    }

    func testHotkeyRecorderKeyDownKeyUpAndArrowMappingAndRollback() {
        let recorder = ShortcutRecorderButton(frame: .zero)
        recorder.title = "Not set"
        var changeCount = 0
        var saved: GlobalHotkey?
        recorder.onChange = { shortcut in
            changeCount += 1
            saved = shortcut
            return nil
        }
        recorder.mouseDown(with: mouseEvent(.leftMouseDown))
        recorder.keyDown(with: keyEvent(.keyDown, keyCode: 0, flags: .command)) // Command+A
        recorder.keyUp(with: keyEvent(.keyUp, keyCode: 54, flags: [])) // release Command first
        recorder.keyUp(with: keyEvent(.keyUp, keyCode: 0, flags: []))
        XCTAssertEqual(changeCount, 1)
        XCTAssertEqual(saved, GlobalHotkey(keyCode: 0, modifiers: UInt32(cmdKey)))
        XCTAssertEqual(saved?.displayString, "⌘A")

        XCTAssertEqual(GlobalHotkey(keyCode: 123, modifiers: UInt32(cmdKey)).displayString, "⌘←")
        XCTAssertEqual(GlobalHotkey(keyCode: 124, modifiers: UInt32(cmdKey)).displayString, "⌘→")
        XCTAssertEqual(GlobalHotkey(keyCode: 125, modifiers: UInt32(cmdKey)).displayString, "⌘↓")
        XCTAssertEqual(GlobalHotkey(keyCode: 126, modifiers: UInt32(cmdKey)).displayString, "⌘↑")

        let suite = "Pass1BHotkeys-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Could not create isolated UserDefaults")
            return
        }
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let previous = GlobalHotkey(keyCode: 15, modifiers: UInt32(cmdKey))
        defaults.set(previous.encodedString(), forKey: GlobalShortcutAction.openMenu.userDefaultsKey)
        let carbon = Pass1BFakeCarbonAdapter()
        let manager = GlobalHotkeyManager(defaults: defaults, carbon: carbon)
        manager.start()
        XCTAssertEqual(carbon.registerCount, 1)
        carbon.failNextRegistration = true
        let replacement = GlobalHotkey(keyCode: 15, modifiers: UInt32(cmdKey | optionKey))
        XCTAssertNotNil(manager.setShortcut(replacement, for: .openMenu))
        XCTAssertEqual(manager.shortcut(for: .openMenu), previous)
        XCTAssertEqual(GlobalHotkey.decode(defaults.object(forKey: GlobalShortcutAction.openMenu.userDefaultsKey)), previous)
        XCTAssertEqual(carbon.activeRegistrations.count, 1, "The previous Carbon registration must remain active")
        XCTAssertEqual(carbon.unregisterCount, 0, "A failed new registration must not unregister the old one")
        manager.stop()
    }

    func testOnboardingBackGoogleUnavailableAndProviderRollback() async {
        let fixture = makeFixture()
        let flow = OnboardingFlowModel(app: fixture.app, hotkeys: GlobalHotkeyManager(handler: fixture.app))
        flow.advance()
        XCTAssertEqual(flow.step, .calendarSource)
        flow.back()
        XCTAssertEqual(flow.step, .welcome)

        XCTAssertNotNil(flow.providerUnavailableReason(.googleCalendar))
        flow.selectProvider(.googleCalendar)
        XCTAssertNotEqual(flow.selectedProvider, .googleCalendar)
        XCTAssertTrue(flow.authorizationError?.contains("client ID") == true)

        let google = Pass1BFailingGoogleProvider()
        let mac = Pass1BCalendarProvider(id: .macOSEventKit)
        let providers: [CalendarProviderID: any CalendarProvider] = [
            .macOSEventKit: mac,
            .googleCalendar: google
        ]
        let failingFixture = makeFixture(providers: providers)
        let failingFlow = OnboardingFlowModel(app: failingFixture.app, hotkeys: GlobalHotkeyManager(handler: failingFixture.app))
        failingFlow.advance()
        failingFlow.selectProvider(.googleCalendar)
        failingFlow.advance()
        await failingFlow.authorize()
        XCTAssertEqual(failingFlow.selectedProvider, .macOSEventKit)
        XCTAssertEqual(failingFixture.settings.value(for: .eventStoreProvider), .macOSEventKit)

        let coordinator = WindowCoordinator(app: failingFixture.app)
        coordinator.showOnboarding()
        guard let window = coordinator.onboardingWindow else {
            XCTFail("Onboarding window was not created")
            await failingFixture.app.stop()
            return
        }
        XCTAssertFalse(coordinator.windowShouldClose(window))
        coordinator.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        XCTAssertTrue(coordinator.onboardingWindow === window, "Closing onboarding must leave it resumable")
        coordinator.stop()
        await failingFixture.app.stop()
        await fixture.app.stop()
    }

    func testChoosePathAllowsApplicationBundlesAndURLValidationRejectsGarbage() {
        let panel = NSOpenPanel()
        configureApplicationPickerPanel(panel)
        XCTAssertTrue(panel.canChooseFiles)
        XCTAssertFalse(panel.canChooseDirectories)
        XCTAssertFalse(panel.treatsFilePackagesAsDirectories)
        XCTAssertEqual(panel.allowedContentTypes, [.applicationBundle])

        for invalid in ["", "garbage", "https://", "ftp://example.com/meeting", "https://exa mple.com"] {
            XCTAssertNil(CustomMeetingURLValidator.validate(invalid), invalid)
        }
        XCTAssertEqual(CustomMeetingURLValidator.validate("https://example.com/meeting")?.host, "example.com")
        XCTAssertEqual(CustomMeetingURLValidator.validate("http://localhost:8080/join")?.scheme, "http")

        XCTAssertEqual(EventStoreProvider.macOSEventKit.displayName, "macOS Calendar")
        XCTAssertEqual(EventStoreProvider.googleCalendar.displayName, "Google Calendar")
        XCTAssertEqual(ShowEventsForPeriod.today_n_tomorrow.displayName, "Today and tomorrow")
        XCTAssertEqual(IslandAnchorScreenMode.active.displayName, "Active Display")
        XCTAssertEqual(UNAuthorizationStatus.denied.displayName, "Denied")
        XCTAssertNotEqual(UNAuthorizationStatus.denied.displayName, "2")
        XCTAssertEqual(AlertPresentationStyle.fullscreen.displayName, "Full-Screen Overlay")
        XCTAssertEqual(EventTitleFormat.generic.displayName, "Use generic title")
        XCTAssertEqual(EventTimeFormat.show_under_title.displayName, "Show time under title")
        XCTAssertEqual(MeetingOpeningMode.zoomApp.displayName, "Zoom app")
    }

    func testOnboardingSuggestsMeetingServiceFromConnectedCalendarAndUpdatesNewMeetingTitle() async {
        let now = Date()
        let googleCal = CalendarModel(title: "Work", id: "google-cal", source: "Google")
        let exchangeCal = CalendarModel(title: "Team", id: "exchange-cal", source: "Exchange")
        let meetEvent = EventModel(
            id: "meet-1",
            calendar: googleCal,
            title: "Data Lunch",
            meetingLink: MeetingLink(service: .googleMeet, url: URL(string: "https://meet.google.com/abc-defg-hij")!),
            startDate: now.addingTimeInterval(600),
            endDate: now.addingTimeInterval(2400)
        )

        // 1. Static suggestion matches live events first, then calendar source.
        let fromEvents = OnboardingFlowModel.suggestedCreateMeetingService(
            events: [meetEvent],
            selectedCalendars: [exchangeCal],
            provider: .macOSEventKit
        )
        XCTAssertEqual(fromEvents?.service, .googleMeet)
        XCTAssertEqual(fromEvents?.reason, "Matched from your upcoming Google Meet events")

        let fromGoogleSource = OnboardingFlowModel.suggestedCreateMeetingService(
            events: [],
            selectedCalendars: [googleCal],
            provider: .macOSEventKit
        )
        XCTAssertEqual(fromGoogleSource?.service, .googleMeet)

        let fromExchangeSource = OnboardingFlowModel.suggestedCreateMeetingService(
            events: [],
            selectedCalendars: [exchangeCal],
            provider: .macOSEventKit
        )
        XCTAssertEqual(fromExchangeSource?.service, .microsoftTeams)

        // 2. Full onboarding flow persists the suggested service and validates Custom URL.
        let fixture = makeFixture()
        let flow = OnboardingFlowModel(app: fixture.app, hotkeys: GlobalHotkeyManager(handler: fixture.app))
        await flow.quickConnectMacOSCalendar()
        XCTAssertEqual(flow.step, .calendarSelection)
        fixture.app.updateEventSnapshot([meetEvent])
        flow.advance()
        XCTAssertEqual(flow.step, .essentials)
        XCTAssertEqual(flow.createMeetingService, .googleMeet)
        XCTAssertEqual(fixture.settings.value(for: .createMeetingService), .googleMeet)
        XCTAssertEqual(fixture.app.newMeetingActionTitle, "New Google Meet")
        XCTAssertNotNil(flow.suggestedServiceReason)

        // Manual override clears suggestion reason and persists immediately.
        flow.selectCreateMeetingService(.customURL)
        XCTAssertNil(flow.suggestedServiceReason)
        XCTAssertEqual(fixture.app.newMeetingActionTitle, "New Meeting")
        XCTAssertFalse(flow.canContinue, "Custom URL without a valid address must block continuing")

        flow.updateCreateMeetingCustomURL("https://meet.example.com/room")
        XCTAssertTrue(flow.canContinue)
        XCTAssertEqual(fixture.settings.value(for: .createMeetingServiceUrl), "https://meet.example.com/room")

        // Status bar context menu reflects the active New Meeting service live.
        let statusBar = StatusBarController(app: fixture.app)
        statusBar.start()
        defer { statusBar.stop() }
        flow.selectCreateMeetingService(.googleMeet)
        fixture.app.redraw()
        XCTAssertTrue(statusBar.contextMenu?.items.contains { $0.title == "New Google Meet" } == true)

        await fixture.app.stop()
    }

    func testNewMeetingDefaultsToAskAndPromptsPickerInsteadOfOpeningZoom() async {
        XCTAssertEqual(SettingsKey.createMeetingService.defaultValue, .ask)

        let fixture = makeFixture()
        XCTAssertEqual(fixture.app.newMeetingActionTitle, "New Meeting…")

        let statusBar = StatusBarController(app: fixture.app)
        var presentedMenu: NSMenu?
        statusBar.newMeetingMenuPresentationHandler = { menu in
            presentedMenu = menu
        }
        statusBar.start()
        defer { statusBar.stop() }

        // Clicking New Meeting with no default set prompts the service picker and never opens Zoom.
        await fixture.app.newMeeting()
        XCTAssertTrue(fixture.workspace.calls.isEmpty, "Must not silently open Zoom when no default is set")
        XCTAssertNotNil(presentedMenu)
        XCTAssertTrue(presentedMenu?.items.contains { $0.title == "Google Meet" } == true)
        XCTAssertTrue(presentedMenu?.items.contains { $0.title == "Zoom" } == true)
        XCTAssertTrue(presentedMenu?.items.contains { $0.title == "Always Use…" } == true)

        // Picking a service directly opens it without overwriting the Ask default.
        await fixture.app.newMeeting(service: .googleMeet)
        XCTAssertEqual(fixture.workspace.calls.last?.url.absoluteString, "https://meet.google.com/new")
        XCTAssertEqual(fixture.settings.value(for: .createMeetingService), .ask)

        // Choosing "Always Use…" sets the default and opens it.
        fixture.app.newMeetingFromUI(service: .microsoftTeams, setAsDefault: true)
        for _ in 0..<10 where fixture.workspace.calls.count < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(fixture.settings.value(for: .createMeetingService), .microsoftTeams)
        XCTAssertEqual(fixture.app.newMeetingActionTitle, "New Microsoft Teams")

        await fixture.app.stop()
    }

    func testIslandPanelUsesNonActivatingFirstMouseAndOnboardingCompletesInOneClick() async {
        let fixture = makeFixture()
        let controller = IslandWindowController(app: fixture.app)
        XCTAssertTrue(controller.panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(controller.panel.becomesKeyOnlyIfNeeded)
        XCTAssertTrue(controller.glassContentView.acceptsFirstMouse(for: nil))
        XCTAssertTrue(controller.glassContentView.subviews.first?.acceptsFirstMouse(for: nil) == true)

        var reactivatedAfterAuth = false
        let flow = OnboardingFlowModel(app: fixture.app, hotkeys: GlobalHotkeyManager(handler: fixture.app))
        flow.onAuthorizationFinished = { reactivatedAfterAuth = true }
        await flow.quickConnectMacOSCalendar()
        XCTAssertTrue(reactivatedAfterAuth, "Onboarding window must re-activate after macOS Calendar permission completes")
        XCTAssertEqual(flow.step, .calendarSelection)

        // Toggling and immediately advancing must complete synchronously in one click.
        flow.advance()
        XCTAssertEqual(flow.step, .essentials)
        flow.advance()
        XCTAssertEqual(flow.step, .success)
        XCTAssertTrue(fixture.app.onboardingCompleted)

        // Verify onboarding window size fits content without clipping the bottom CTA.
        let freshFixture = makeFixture()
        let coordinator = WindowCoordinator(app: freshFixture.app)
        coordinator.showOnboarding()
        if let window = coordinator.onboardingWindow, let contentView = window.contentView {
            window.layoutIfNeeded()
            XCTAssertGreaterThanOrEqual(contentView.bounds.height, 560)
            XCTAssertLessThanOrEqual(contentView.fittingSize.height, contentView.bounds.height)
        } else {
            XCTFail("Expected onboarding window")
        }
        coordinator.stop()
        await freshFixture.app.stop()

        controller.stop()
        await fixture.app.stop()
    }
}

private struct Pass1BFixture {
    let app: AppController
    let workspace: Pass1BWorkspace
    let settings: InMemorySettingsStore
}

@MainActor
private func makeFixture(
    providers: [CalendarProviderID: any CalendarProvider]? = nil
) -> Pass1BFixture {
    let settings = InMemorySettingsStore()
    let coordinator: CalendarCoordinator
    if let providers {
        coordinator = CalendarCoordinator(
            providers: providers,
            initialProvider: .macOSEventKit,
            selectedCalendarIDsByProvider: [.macOSEventKit: ["calendar"]]
        )
    } else {
        coordinator = CalendarCoordinator(
            provider: Pass1BCalendarProvider(id: .macOSEventKit),
            selectedCalendarIDs: ["calendar"]
        )
    }
    let workspace = Pass1BWorkspace()
    let opener = SystemMeetingOpener(workspace: workspace)
    let notifications = UserNotificationsAdapter()
    let scheduler = NotificationScheduler(sink: notifications)
    let app = AppController(
        calendarCoordinator: coordinator,
        settings: settings,
        opener: opener,
        notificationScheduler: scheduler,
        snoozeService: SnoozeService(sink: notifications)
    )
    return Pass1BFixture(app: app, workspace: workspace, settings: settings)
}

private func makeEvent(id: String) -> EventModel {
    let start = Date().addingTimeInterval(3600)
    return EventModel(
        id: id,
        calendar: CalendarModel(title: "Work", id: "calendar", source: "Test"),
        title: "Planning",
        meetingLink: MeetingLink(service: .other, url: URL(string: "https://example.com/\(id)")!),
        startDate: start,
        endDate: start.addingTimeInterval(1800)
    )
}

private func mouseEvent(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.mouseEvent(
        with: type,
        location: .zero,
        modifierFlags: flags,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        eventNumber: 0,
        clickCount: 1,
        pressure: 1
    )!
}

private func keyEvent(_ type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(
        with: type,
        location: .zero,
        modifierFlags: flags,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "",
        charactersIgnoringModifiers: "",
        isARepeat: false,
        keyCode: keyCode
    )!
}

private final class Pass1BWorkspace: WorkspaceOpening {
    var calls: [(url: URL, destination: OpeningDestination)] = []

    func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult {
        calls.append((url, destination))
        return .opened
    }

    func discoverHTTPSHandlers() -> [Browser] { [] }
    func isApplicationInstalled(bundleID: String) -> Bool { false }
    func shareEmail(recipients: [String], subject: String) async -> Bool { true }
}

private class Pass1BCalendarProvider: CalendarProvider, @unchecked Sendable {
    let id: CalendarProviderID

    init(id: CalendarProviderID) {
        self.id = id
    }

    func refreshSources() async {}
    func fetchCalendars() async throws -> [CalendarModel] {
        [CalendarModel(title: "Work", id: "calendar", source: "Test")]
    }
    func fetchEvents(for calendars: [CalendarModel], from: Date, to: Date) async throws -> [EventModel] { [] }
    func cancelPendingOperations() async {}
}

private enum Pass1BAuthorizationError: Error {
    case denied
}

private final class Pass1BFailingGoogleProvider: InteractiveCalendarProvider, @unchecked Sendable {
    let id: CalendarProviderID = .googleCalendar

    func refreshSources() async {}
    func fetchCalendars() async throws -> [CalendarModel] { [] }
    func fetchEvents(for calendars: [CalendarModel], from: Date, to: Date) async throws -> [EventModel] { [] }
    func cancelPendingOperations() async {}
    func signIn(forcePrompt: Bool) async throws { throw Pass1BAuthorizationError.denied }
    func signOut() async {}
    func resumeAuthorization(_ url: URL) async -> Bool { false }
}

private final class Pass1BFakeRegistration: GlobalHotkeyRegistration {
    let id: UInt32
    init(id: UInt32) {
        self.id = id
    }
}

@MainActor
private final class Pass1BFakeCarbonAdapter: GlobalHotkeyCarbonAdapting {
    var failNextRegistration = false
    var registerCount = 0
    var unregisterCount = 0
    var activeRegistrations: [UInt32: any GlobalHotkeyRegistration] = [:]

    func installEventHandler(context: UnsafeMutableRawPointer?) throws {}
    func removeEventHandler() throws {}

    func registerHotKey(_ shortcut: GlobalHotkey, id: UInt32) throws -> any GlobalHotkeyRegistration {
        registerCount += 1
        if failNextRegistration {
            failNextRegistration = false
            throw GlobalHotkeyCarbonError(operation: "register", status: -50)
        }
        let registration = Pass1BFakeRegistration(id: id)
        activeRegistrations[id] = registration
        return registration
    }

    func unregisterHotKey(_ registration: any GlobalHotkeyRegistration) throws {
        guard let registration = registration as? Pass1BFakeRegistration else {
            throw GlobalHotkeyCarbonError(operation: "unregister", status: -1)
        }
        unregisterCount += 1
        activeRegistrations.removeValue(forKey: registration.id)
    }
}
