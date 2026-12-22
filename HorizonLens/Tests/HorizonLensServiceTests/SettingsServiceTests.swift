import Foundation
import HorizonLensCore
@testable import HorizonLensServices
import XCTest

@MainActor
final class SettingsServiceTests: XCTestCase {
    func testCleanDefaultsAndStructuredRoundTrip() async {
        let memory = InMemorySettingsStore()
        XCTAssertEqual(memory.value(for: .joinEventNotification), true)
        XCTAssertEqual(memory.value(for: .eventTitleFormat), .show)
        XCTAssertEqual(memory.value(for: .defaultBrowser), .systemDefault)
        XCTAssertEqual(memory.value(for: .selectedCalendarIDsByProvider), [:])

        let suite = UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Could not create test defaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)
        let browser = Browser(name: "Browser", path: "/Applications/Browser.app", arguments: "--new")
        store.set(browser, for: .defaultBrowser)
        store.set(EventTitleFormat.generic, for: .eventTitleFormat)
        store.set(URL(string: "https://example.com/path"), for: .joinEventScriptLocation)
        store.set([
            ProcessedEventRecord(id: "event", lastModifiedDate: nil, eventEndDate: Date())
        ], for: .dismissedEvents)
        let reloaded = UserDefaultsSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.value(for: .defaultBrowser), browser)
        XCTAssertEqual(reloaded.value(for: .eventTitleFormat), .generic)
        XCTAssertEqual(reloaded.value(for: .joinEventScriptLocation), URL(string: "https://example.com/path"))
        XCTAssertEqual(reloaded.value(for: .dismissedEvents).count, 1)
        XCTAssertEqual(defaults.object(forKey: "eventTitleFormat") as? String, "generic")
    }

    func testMigrationsAreIdempotentAndMigrateAllLegacyValues() async {
        let store = InMemorySettingsStore()
        store.set(EventStoreProvider.googleCalendar, for: .eventStoreProvider)
        store.set(["legacy-calendar"], for: .selectedCalendarIDs)
        store.set(true, for: .hideMeetingTitle)
        let browser = Browser(name: "Custom", path: "/Applications/Custom.app")
        store.set(browser, for: .meetBrowser)
        store.set(browser, for: .zoomBrowser)
        store.set(browser, for: .teamsBrowser)
        store.set(browser, for: .jitsiBrowser)
        store.set(browser, for: .slackBrowser)

        let migrator = SettingsMigrator(store: store)
        await migrator.run(bundleVersion: "9.8.7")
        XCTAssertEqual(store.value(for: .selectedCalendarIDsByProviderMigrated), true)
        XCTAssertEqual(
            store.value(for: .selectedCalendarIDsByProvider)[EventStoreProvider.googleCalendar.rawValue],
            ["legacy-calendar"]
        )
        XCTAssertEqual(store.value(for: .eventTitleFormat), .generic)
        XCTAssertEqual(store.value(for: .hideMeetingTitle), false)
        XCTAssertEqual(store.value(for: .appVersion), "9.8.7")
        XCTAssertEqual(store.value(for: .providerBrowsers).count, 5)

        store.set(["changed-legacy-value"], for: .selectedCalendarIDs)
        await migrator.run(bundleVersion: "9.8.8")
        XCTAssertEqual(store.value(for: .selectedCalendarIDs), ["legacy-calendar"])
        XCTAssertEqual(store.value(for: .appVersion), "9.8.8")
    }

    func testDismissalAndProcessedRecordPruning() async {
        let store = InMemorySettingsStore()
        let originalModification = ServiceFixtures.now.addingTimeInterval(-100)
        let oldEnd = ServiceFixtures.now.addingTimeInterval(100)
        store.set([
            ProcessedEventRecord(id: "keep", lastModifiedDate: originalModification, eventEndDate: oldEnd),
            ProcessedEventRecord(id: "ended", lastModifiedDate: nil, eventEndDate: ServiceFixtures.now.addingTimeInterval(-1)),
            ProcessedEventRecord(id: "missing", lastModifiedDate: nil, eventEndDate: ServiceFixtures.now.addingTimeInterval(100))
        ], for: .dismissedEvents)
        let dismissals = DismissalStore(store: store)
        let updated = ServiceFixtures.event(
            id: "keep",
            start: ServiceFixtures.now.addingTimeInterval(-100),
            end: ServiceFixtures.now.addingTimeInterval(500),
            lastModifiedDate: ServiceFixtures.now.addingTimeInterval(-50)
        )
        dismissals.reconcile(events: [updated], now: ServiceFixtures.now)
        XCTAssertEqual(dismissals.records.count, 1)
        XCTAssertEqual(dismissals.records[0].eventEndDate, updated.endDate)
        XCTAssertEqual(dismissals.records[0].lastModifiedDate, originalModification)

        let processed = ProcessedActionStore(store: store, kind: .autoJoin)
        processed.records = [
            ProcessedEventRecord(id: "keep", lastModifiedDate: updated.lastModifiedDate, eventEndDate: oldEnd),
            ProcessedEventRecord(id: "changed", lastModifiedDate: originalModification, eventEndDate: oldEnd)
        ]
        processed.reconcile(events: [
            updated,
            ServiceFixtures.event(id: "changed", lastModifiedDate: ServiceFixtures.now)
        ], now: ServiceFixtures.now)
        XCTAssertEqual(processed.records.map(\.id), ["keep"])
    }
}
