import XCTest
@testable import HorizonLensCore

final class CatalogTests: XCTestCase {
    func testCompleteNormativeCatalogAndLookup() {
        XCTAssertEqual(MeetingProviderCatalog.providers.count, 12)
        XCTAssertEqual(MeetingServiceID.allCases.count, 12)
        XCTAssertEqual(Set(MeetingProviderCatalog.providers.map { $0.id.rawValue }).count, 12)
        XCTAssertEqual(Set(MeetingProviderCatalog.providers.map { $0.id }), Set(MeetingServiceID.allCases))
        XCTAssertEqual(MeetingProviderCatalog.provider(for: .googleMeet)?.displayName, "Google Meet")
        XCTAssertEqual(MeetingProviderCatalog.provider(rawValue: "Zoom")?.iconName, "zoom_icon")
        XCTAssertNil(MeetingProviderCatalog.provider(rawValue: "not-a-provider"))
    }

    func testEveryBuiltInRegexCompilesAndDimensionsAndModesArePresent() {
        var regexCount = 0
        for provider in MeetingProviderCatalog.providers {
            XCTAssertFalse(provider.displayName.isEmpty, provider.id.rawValue)
            XCTAssertFalse(provider.iconName.isEmpty, provider.id.rawValue)
            XCTAssertGreaterThan(provider.iconWidth, 0, provider.id.rawValue)
            XCTAssertGreaterThan(provider.iconHeight, 0, provider.id.rawValue)
            if let pattern = provider.regexPattern {
                regexCount += 1
                XCTAssertNoThrow(try NSRegularExpression(pattern: pattern), provider.id.rawValue)
            }
        }
        XCTAssertEqual(regexCount, 9)
        XCTAssertEqual(MeetingProviderCatalog.provider(for: .phone)?.regexPattern, nil)
        XCTAssertEqual(MeetingProviderCatalog.provider(for: .googleMeet)?.openingModes, [.meetInOne, .googleMeetPWA])
        XCTAssertEqual(MeetingProviderCatalog.provider(for: .zoom)?.openingModes, [.zoomApp, .zoomWebApp])
        XCTAssertEqual(MeetingProviderCatalog.provider(for: .microsoftTeams)?.openingModes, [.teamsApp])
        XCTAssertEqual(MeetingProviderCatalog.provider(for: .ciscoWebex)?.openingModes, [])
    }

    func testSettingsMetadataUsesExactRawKeysAndDefaults() {
        XCTAssertEqual(SettingsKey<String>.appVersion.rawValue, "appVersion")
        XCTAssertEqual(SettingsKey<String>.appVersion.defaultValue, "2.0.5")
        XCTAssertEqual(SettingsKey<Int>.statusbarEventTitleLength.defaultValue, 55)
        XCTAssertEqual(SettingsKey<Int>.menuEventTitleLength.defaultValue, 50)
        XCTAssertEqual(SettingsKey<Bool>.joinEventNotification.defaultValue, true)
        XCTAssertEqual(SettingsKey<Bool>.endOfEventNotification.defaultValue, true)
        XCTAssertEqual(SettingsKey<Bool>.fullscreenNotification.defaultValue, false)
        XCTAssertEqual(SettingsKey<OngoingEventVisibility>.ongoingEventVisibility.defaultValue, .showTenMinBeforeNext)
        XCTAssertEqual(SettingsKey<TimeBeforeEvent>.joinEventNotificationTime.defaultValue.seconds, 5)
        XCTAssertEqual(SettingsKey<TimeBeforeEventEnd>.endOfEventNotificationTime.defaultValue.seconds, 5)
        XCTAssertEqual(SettingsKey<AppLanguage>.preferredLanguageKey.rawValue, "preferredLanguage")
        XCTAssertEqual(AppLanguage.ukrainian.rawValue, "uk")
        XCTAssertEqual(KeyboardShortcutSettingsKey.joinEvent, "KeyboardShortcuts_joinEventShortcut")
    }
}
