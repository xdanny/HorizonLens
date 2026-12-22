import XCTest
@testable import HorizonLensCore

final class DomainModelTests: XCTestCase {
    func testCalendarProviderIDsAndParticipationDerivation() {
        XCTAssertEqual(CalendarProviderID.macOSEventKit.rawValue, "MacOS Calendar App")
        XCTAssertEqual(CalendarProviderID.googleCalendar.rawValue, "Google Calendar API")
        let attendees = [
            EventAttendee(status: .pending, isCurrentUser: false),
            EventAttendee(status: .tentative, isCurrentUser: true),
            EventAttendee(status: .accepted, isCurrentUser: true)
        ]
        let event = Fixtures.event(attendees: attendees)
        XCTAssertEqual(event.participationStatus, .tentative)
        XCTAssertTrue(event.hasResolvedCurrentUserAttendee)
    }

    func testUnknownPersistedMeetingServiceDecodesAsNil() throws {
        let data = Data(#"{"service":"Future Service","url":"https://example.com/meeting"}"#.utf8)
        let link = try JSONDecoder().decode(MeetingLink.self, from: data)
        XCTAssertNil(link.service)
        XCTAssertEqual(link.url.host, "example.com")
        let roundTrip = try JSONEncoder().encode(link)
        XCTAssertNoThrow(try JSONDecoder().decode(MeetingLink.self, from: roundTrip))
    }

    func testProviderHealthSuccessAndFailureTransitions() {
        let success = Fixtures.now
        let failure = success.addingTimeInterval(10)
        var health = ProviderHealth()
        health.succeeded(at: success)
        XCTAssertEqual(health.lastSuccessfulRefresh, success)
        XCTAssertFalse(health.isStale)
        health.failed(at: failure, description: "offline", category: .network)
        XCTAssertEqual(health.lastSuccessfulRefresh, success)
        XCTAssertEqual(health.lastAttemptedRefresh, failure)
        XCTAssertTrue(health.isStale)
        XCTAssertFalse(health.authRequired)
        health.failed(at: failure.addingTimeInterval(1), description: "reconnect", category: .authentication)
        XCTAssertTrue(health.authRequired)
        health.succeeded(at: failure.addingTimeInterval(2))
        XCTAssertNil(health.lastErrorDescription)
        XCTAssertFalse(health.authRequired)
        XCTAssertFalse(health.isStale)
    }

    func testBrowserBookmarkAndProcessedRecordDefaults() {
        let browser = Browser(name: "Browser", path: "/Applications/Browser.app")
        XCTAssertEqual(browser.arguments, "")
        XCTAssertTrue(browser.deletable)
        XCTAssertFalse(Browser.systemDefault.deletable)
        XCTAssertEqual(SettingsKey<[Browser]>.browsers.rawValue, "browsers")
        XCTAssertEqual(SettingsKey<[Browser]>.browsers.defaultValue, [])
        let bookmark = Bookmark(name: "Join", service: "Zoom", url: URL(string: "https://zoom.us/j/123456")!)
        XCTAssertEqual(bookmark.service, "Zoom")
        let record = ProcessedEventRecord(id: "event", eventEndDate: Fixtures.now)
        XCTAssertNil(record.lastModifiedDate)
        XCTAssertEqual(record.eventEndDate, Fixtures.now)
    }
}
