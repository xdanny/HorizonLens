import AppKit
@preconcurrency import Carbon
import Foundation
import XCTest
import HorizonLensCore
import HorizonLensProviders
import HorizonLensServices
@testable import HorizonLensApp

@MainActor
final class Phase4Tests: XCTestCase {
    func testURLRouterRoutesPreferencesIgnoresOtherHostsAndForwardsOAuth() {
        XCTAssertEqual(
            URLRouter.route(for: URL(string: "horizonlens://preferences")!),
            .preferences
        )
        XCTAssertEqual(
            URLRouter.route(for: URL(string: "horizonlens://other")!),
            .ignored
        )
        let callback = URL(string: "https://example.com/oauth?code=abc")!
        XCTAssertEqual(URLRouter.route(for: callback), .oauthCallback(callback))
        XCTAssertEqual(URLRouter.route(for: URL(string: "HORIZONLENS://PREFERENCES")!), .preferences)
    }

    func testEventDetailsFormattingCoversAllTenFieldsAndUnknownAttendeeEmail() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(1_800)
        let meetingURL = URL(string: "https://meet.google.com/abc-defg-hij")!
        let eventURL = URL(string: "https://example.com/event")!
        let event = EventModel(
            id: "event",
            calendar: CalendarModel(title: "Work", id: "calendar"),
            title: "Planning",
            meetingLink: MeetingLink(service: .googleMeet, url: meetingURL),
            url: eventURL,
            notes: "Agenda",
            location: "Room 1",
            startDate: start,
            endDate: end,
            attendees: [
                EventAttendee(name: "Alice", email: "alice@example.com"),
                EventAttendee(name: "Bob", email: nil)
            ]
        )
        XCTAssertEqual(EventDetailsTypeAppEnum.allCases.count, 10)
        XCTAssertEqual(EventDetailsFormatter.string(for: .title, event: event), "Planning")
        XCTAssertEqual(EventDetailsFormatter.string(for: .startDate, event: event), Self.dateString(start))
        XCTAssertEqual(EventDetailsFormatter.string(for: .endDate, event: event), Self.dateString(end))
        XCTAssertEqual(EventDetailsFormatter.string(for: .meetingLink, event: event), meetingURL.absoluteString)
        XCTAssertEqual(EventDetailsFormatter.string(for: .meetingService, event: event), "Google Meet")
        XCTAssertEqual(EventDetailsFormatter.string(for: .calendarTitle, event: event), "Work")
        XCTAssertEqual(EventDetailsFormatter.string(for: .url, event: event), eventURL.absoluteString)
        XCTAssertEqual(EventDetailsFormatter.string(for: .notes, event: event), "Agenda")
        XCTAssertEqual(EventDetailsFormatter.string(for: .location, event: event), "Room 1")
        XCTAssertEqual(
            EventDetailsFormatter.string(for: .attendees, event: event),
            "Alice <alice@example.com>, Bob <unknown>"
        )
    }

    func testLocalizationLoadsUkAndFallsBackToEnglishThenKey() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.makeLocalizationBundle(at: root)
        guard let bundle = Bundle(path: root.path) else {
            XCTFail("Could not create test bundle")
            return
        }
        let ukrainian = LocalizationService(bundle: bundle, language: .ukrainian)
        XCTAssertEqual(ukrainian.localeIdentifier, "uk")
        XCTAssertEqual(ukrainian.localizedString(forKey: "settings.general"), "Загальні")
        XCTAssertEqual(ukrainian.localizedString(forKey: "english.only"), "English fallback")
        XCTAssertEqual(ukrainian.localizedString(forKey: "missing.key"), "missing.key")
    }

    func testOnboardingCalendarGateRequiresLiveIntersection() {
        let inventory = [CalendarModel(title: "Work", id: "live")]
        XCTAssertFalse(OnboardingSelectionPolicy.canContinue(selectedIDs: [], inventory: inventory))
        XCTAssertFalse(OnboardingSelectionPolicy.canContinue(selectedIDs: ["deleted"], inventory: inventory))
        XCTAssertTrue(OnboardingSelectionPolicy.canContinue(selectedIDs: ["deleted", "live"], inventory: inventory))
        XCTAssertEqual(OnboardingProgressStage.allCases.count, 4)
        XCTAssertEqual(OnboardingStep.allCases.count, 6)
    }

    func testBrowserManagerRejectsEmptyNameAndEmptyPath() {
        let store = InMemorySettingsStore()
        let manager = BrowserManager(store: store, workspace: FakePhase4Workspace())
        XCTAssertThrowsError(try manager.add(Browser(name: " ", path: "/Applications/Safari.app")))
        XCTAssertThrowsError(try manager.add(Browser(name: "Safari", path: " ")))
        XCTAssertThrowsError(try manager.add(Browser(name: "\n", path: "/Applications/Safari.app")))
        XCTAssertThrowsError(try manager.add(Browser(name: "Safari", path: "\n")))
        try? manager.add(Browser(name: "Safari", path: "/Applications/Safari.app"))
        XCTAssertEqual(store.value(for: .browsers).count, 1)
    }

    func testSettingsTabInventoryGroupsAndWindowSizes() {
        XCTAssertEqual(
            SettingsTab.allCases.map(\.rawValue),
            ["General", "Calendars", "Meeting Opening", "Menu Bar & Island", "Notifications", "Advanced"]
        )
        XCTAssertEqual(SettingsTab.setup, [.general, .calendars])
        XCTAssertEqual(SettingsTab.experience, [.meetingOpening, .menuBar, .notifications])
        XCTAssertEqual(SettingsTab.advancedGroup, [.advanced])
        XCTAssertEqual(SettingsWindowSpec.initialSize, NSSize(width: 680, height: 480))
        XCTAssertEqual(
            SettingsWindowSpec.minimumSize(navigationSplitAvailable: true),
            NSSize(width: 620, height: 420)
        )
        XCTAssertEqual(
            SettingsWindowSpec.minimumSize(navigationSplitAvailable: false),
            NSSize(width: 620, height: 420)
        )
        XCTAssertEqual(SettingsWindowSpec.sidebarWidth, 184)
        XCTAssertEqual(SettingsWindowSpec.clampedSidebarWidth(100), 174)
        XCTAssertEqual(SettingsWindowSpec.clampedSidebarWidth(300), 210)
    }

    func testSettingsWindowIsReused() async {
        let app = Self.makeApp()
        app.loadDemoMeetings()
        let coordinator = WindowCoordinator(app: app)
        coordinator.showSettings()
        let first = coordinator.settingsWindow
        coordinator.showSettings()
        XCTAssertTrue(first != nil)
        XCTAssertTrue(first === coordinator.settingsWindow)
        coordinator.stop()
        await app.stop()
    }

    func testGlobalHotkeyLegacySchemaAndExactKeys() {
        let shortcut = GlobalHotkey(keyCode: 15, modifiers: UInt32(cmdKey))
        let decoded = GlobalHotkey.decode(shortcut.encodedString())
        XCTAssertEqual(decoded, shortcut)
        XCTAssertEqual(GlobalShortcutAction.createMeeting.userDefaultsKey, "KeyboardShortcuts_createMeetingShortcut")
        XCTAssertEqual(GlobalShortcutAction.openMenu.userDefaultsKey, "KeyboardShortcuts_openMenuShortcut")
        XCTAssertEqual(GlobalShortcutAction.joinEvent.userDefaultsKey, "KeyboardShortcuts_joinEventShortcut")
        XCTAssertEqual(GlobalShortcutAction.openClipboard.userDefaultsKey, "KeyboardShortcuts_openClipboardShortcut")
        XCTAssertEqual(
            GlobalShortcutAction.toggleMeetingTitleVisibility.userDefaultsKey,
            "KeyboardShortcuts_toggleMeetingTitleVisibilityShortcut"
        )
        XCTAssertEqual(GlobalShortcutAction.allCases.count, 5)
    }

    private static func dateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private static func makeLocalizationBundle(at root: URL) throws {
        let fileManager = FileManager.default
        for locale in ["en", "uk"] {
            try fileManager.createDirectory(
                at: root.appendingPathComponent("\(locale).lproj"),
                withIntermediateDirectories: true
            )
        }
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.horizonlens.localization-tests",
            "CFBundleName": "LocalizationTests",
            "CFBundleVersion": "1",
            "CFBundlePackageType": "BNDL"
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: root.appendingPathComponent("Info.plist"))
        try """
        "settings.general" = "General";
        "english.only" = "English fallback";
        """.write(
            to: root.appendingPathComponent("en.lproj/Localizable.strings"),
            atomically: true,
            encoding: .utf8
        )
        try "\"settings.general\" = \"Загальні\";".write(
            to: root.appendingPathComponent("uk.lproj/Localizable.strings"),
            atomically: true,
            encoding: .utf8
        )
    }

    private static func makeApp() -> AppController {
        let settings = InMemorySettingsStore()
        let provider = FakePhase4CalendarProvider()
        let coordinator = CalendarCoordinator(provider: provider)
        let workspace = FakePhase4Workspace()
        let opener = SystemMeetingOpener(workspace: workspace)
        let notifications = UserNotificationsAdapter()
        let scheduler = NotificationScheduler(sink: notifications)
        let snooze = SnoozeService(sink: notifications)
        return AppController(
            calendarCoordinator: coordinator,
            settings: settings,
            opener: opener,
            notificationScheduler: scheduler,
            snoozeService: snooze
        )
    }
}

private final class FakePhase4CalendarProvider: CalendarProvider, @unchecked Sendable {
    let id: CalendarProviderID = .macOSEventKit

    func refreshSources() async {}
    func fetchCalendars() async throws -> [CalendarModel] {
        [CalendarModel(title: "Work", id: "live", source: "Test")]
    }
    func fetchEvents(for calendars: [CalendarModel], from: Date, to: Date) async throws -> [EventModel] { [] }
    func cancelPendingOperations() async {}
}

@MainActor
private final class FakePhase4Workspace: WorkspaceOpening {
    func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult { .opened }
    func discoverHTTPSHandlers() -> [Browser] { [] }
    func isApplicationInstalled(bundleID: String) -> Bool { false }
    func shareEmail(recipients: [String], subject: String) async -> Bool { true }
}
