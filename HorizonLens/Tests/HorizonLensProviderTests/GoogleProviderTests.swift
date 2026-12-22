import Foundation
import XCTest
@testable import HorizonLensCore
@testable import HorizonLensProviders

struct FakeGoogleResponse: Sendable {
    let status: Int
    let body: Data
    let delay: TimeInterval
    let error: Error?

    init(status: Int = 200, body: Data = Data(), delay: TimeInterval = 0, error: Error? = nil) {
        self.status = status
        self.body = body
        self.delay = delay
        self.error = error
    }
}

actor FakeGoogleTransport: GoogleTransport {
    private var responses: [FakeGoogleResponse]
    private(set) var requests: [URLRequest] = []

    init(responses: [FakeGoogleResponse]) {
        self.responses = responses
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        guard !responses.isEmpty else { throw GoogleCalendarError.transport("No fake response") }
        let response = responses.removeFirst()
        if response.delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(response.delay * 1_000_000_000))
        }
        if let error = response.error { throw error }
        guard let url = request.url,
              let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: nil, headerFields: nil) else {
            throw GoogleCalendarError.transport("Invalid fake response")
        }
        return (response.body, http)
    }
}

actor FakeGoogleOAuthSession: GoogleOAuthSession {
    private var tokenResults: [Result<String, Error>]
    private(set) var tokenCalls: [Bool] = []
    private(set) var signOutCount = 0
    let email: String?

    init(tokenResults: [Result<String, Error>] = [], email: String? = "user@example.com") {
        self.tokenResults = tokenResults
        self.email = email
    }

    func authorize(forcePrompt: Bool) throws {}
    func accessToken(forceRefresh: Bool) throws -> String {
        tokenCalls.append(forceRefresh)
        if tokenResults.isEmpty { return "token" }
        return try tokenResults.removeFirst().get()
    }
    func signOut() { signOutCount += 1 }
    func resume(_ url: URL) -> Bool { false }
    func cancelPendingOperations() {}
    func accountEmail() -> String? { email }
}

final class GoogleProviderTests: XCTestCase {
    private func json(_ object: [String: Any], status: Int = 200) -> FakeGoogleResponse {
        FakeGoogleResponse(status: status, body: try! JSONSerialization.data(withJSONObject: object))
    }

    private func calendarPage(items: [[String: Any]]? = nil, next: String? = nil, kind: String = "calendar#calendarList") -> FakeGoogleResponse {
        var object: [String: Any] = ["kind": kind]
        if let items { object["items"] = items }
        if let next { object["nextPageToken"] = next }
        return json(object)
    }

    private func eventPage(items: [[String: Any]], next: String? = nil) -> FakeGoogleResponse {
        var object: [String: Any] = ["kind": "calendar#events", "items": items]
        if let next { object["nextPageToken"] = next }
        return json(object)
    }

    private func validEvent(id: String = "event-1") -> [String: Any] {
        [
            "id": id,
            "summary": "Meeting",
            "status": "confirmed",
            "start": ["dateTime": "2024-01-01T10:00:00Z"],
            "end": ["dateTime": "2024-01-01T11:00:00Z"],
            "htmlLink": "https://calendar.google.com/event?eid=abc",
            "conferenceData": ["entryPoints": [
                ["entryPointType": "video", "uri": "https://meet.google.com/abc-defg-hij"]
            ]],
            "attendees": [["email": "user@example.com", "self": true, "responseStatus": "accepted"]]
        ]
    }

    func testURLSessionConfigurationAndPathEscaping() {
        let transport = URLSessionGoogleTransport()
        let configuration = transport.session.configuration
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 30)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 90)
        XCTAssertEqual(configuration.httpMaximumConnectionsPerHost, 6)
        XCTAssertEqual(configuration.waitsForConnectivity, false)

        let url = GoogleCalendarProvider.eventsURL(
            calendarID: "a#b@c+d/e:{group}@example.com",
            from: Date(timeIntervalSince1970: 0),
            to: Date(timeIntervalSince1970: 3600)
        )
        let path = url.absoluteString
        XCTAssertTrue(path.contains("a%23b%40c%2Bd%2Fe%3A%7Bgroup%7D%40example.com"))
        XCTAssertFalse(path.contains("a#b"))
        XCTAssertTrue(path.contains("singleEvents=true"))
        XCTAssertTrue(path.contains("orderBy=startTime"))
        XCTAssertTrue(path.contains("eventTypes=default"))
    }

    func testPaginationPreservesRawQueryAndEncodesOpaqueToken() {
        let original = URL(string: "https://www.googleapis.com/calendar/v3/users/me/calendarList?maxResults=250&showHidden=true&pageToken=old&timeMin=a%2Bb+c")!
        let next = GoogleCalendarPagination.nextURL(original: original, nextPageToken: "opaque+/%# =")
        let query = next.absoluteString.split(separator: "?", maxSplits: 1).last.map(String.init) ?? ""
        XCTAssertTrue(query.contains("maxResults=250"))
        XCTAssertTrue(query.contains("showHidden=true"))
        XCTAssertTrue(query.contains("timeMin=a%2Bb+c"))
        XCTAssertTrue(query.contains("pageToken=opaque%2B%2F%25%23%20%3D"))
        XCTAssertFalse(query.contains("pageToken=old"))
        XCTAssertEqual(query.split(separator: "&").filter { $0.hasPrefix("pageToken=") }.count, 1)
    }

    func testPaginationRejectsCycleWithoutReturningPartialPages() async throws {
        let transport = FakeGoogleTransport(responses: [
            calendarPage(items: [], next: "same"),
            calendarPage(items: [], next: "same")
        ])
        let oauth = FakeGoogleOAuthSession()
        let provider = GoogleCalendarProvider(transport: transport, oauth: oauth)
        do {
            _ = try await provider.fetchCalendars()
            XCTFail("Expected pagination cycle")
        } catch GoogleCalendarError.paginationCycle(let token) {
            XCTAssertEqual(token, "same")
        }
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
    }

    func testFirst401RefreshesOnceAndSecond401RequiresAuthWithoutDeletingGrant() async throws {
        let success = calendarPage(items: [["id": "cal", "summary": "Calendar"]])
        let transport = FakeGoogleTransport(responses: [
            json(["error": ["errors": []]], status: 401),
            success
        ])
        let oauth = FakeGoogleOAuthSession(tokenResults: [.success("old"), .success("new")])
        let provider = GoogleCalendarProvider(transport: transport, oauth: oauth)
        let calendars = try await provider.fetchCalendars()
        XCTAssertEqual(calendars.map(\.id), ["cal"])
        let calls = await oauth.tokenCalls
        XCTAssertEqual(calls, [false, true])

        let rejectedTransport = FakeGoogleTransport(responses: [
            json(["error": ["errors": []]], status: 401),
            json(["error": ["errors": []]], status: 401)
        ])
        let rejectedOAuth = FakeGoogleOAuthSession(tokenResults: [.success("old"), .success("new")])
        let rejectedProvider = GoogleCalendarProvider(transport: rejectedTransport, oauth: rejectedOAuth)
        do {
            _ = try await rejectedProvider.fetchCalendars()
            XCTFail("Expected authenticationRequired")
        } catch GoogleCalendarError.authenticationRequired {}
        let rejectedCalls = await rejectedOAuth.tokenCalls
        XCTAssertEqual(rejectedCalls, [false, true])
    }

    func testRateLimitAndQuotaFailWithoutRefresh() async throws {
        for response in [
            json(["error": ["errors": []]], status: 429),
            json(["error": ["errors": [["reason": "rateLimitExceeded"]]]], status: 403)
        ] {
            let transport = FakeGoogleTransport(responses: [response])
            let oauth = FakeGoogleOAuthSession()
            let provider = GoogleCalendarProvider(transport: transport, oauth: oauth)
            do {
                _ = try await provider.fetchCalendars()
                XCTFail("Expected quota failure")
            } catch GoogleCalendarError.quotaExceeded {}
            let calls = await oauth.tokenCalls
            XCTAssertEqual(calls, [false])
        }
    }

    func testForbiddenIsolationRequiresASuccessfulSibling() async throws {
        let forbidden = json(["error": ["errors": []]], status: 403)
        let transport = FakeGoogleTransport(responses: [
            forbidden,
            forbidden,
            eventPage(items: [validEvent()])
        ])
        let oauth = FakeGoogleOAuthSession(tokenResults: [.success("old"), .success("new")])
        let provider = GoogleCalendarProvider(transport: transport, oauth: oauth)
        let calendars = [
            CalendarModel(title: "One", id: "one"),
            CalendarModel(title: "Two", id: "two")
        ]
        let events = try await provider.fetchEvents(for: calendars, from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 100_000))
        XCTAssertEqual(events.map(\.id), ["event-1"])
        XCTAssertEqual(events[0].conferenceURL?.host, "meet.google.com")

        let allForbiddenTransport = FakeGoogleTransport(responses: [forbidden, forbidden, forbidden, forbidden])
        let allForbiddenOAuth = FakeGoogleOAuthSession(tokenResults: [.success("old"), .success("new"), .success("third"), .success("fourth")])
        let allForbiddenProvider = GoogleCalendarProvider(transport: allForbiddenTransport, oauth: allForbiddenOAuth)
        do {
            _ = try await allForbiddenProvider.fetchEvents(for: calendars, from: Date(), to: Date().addingTimeInterval(60))
            XCTFail("Expected all-forbidden failure")
        } catch GoogleCalendarError.forbiddenCalendar {}
    }

    func testEmptyInventoryAndOmittedItemsKindRules() async throws {
        let emptyTransport = FakeGoogleTransport(responses: [calendarPage(items: nil)])
        let emptyProvider = GoogleCalendarProvider(transport: emptyTransport, oauth: FakeGoogleOAuthSession())
        do {
            _ = try await emptyProvider.fetchCalendars()
            XCTFail("Expected empty inventory failure")
        } catch GoogleCalendarError.emptyCalendarInventory {}

        let wrongKindTransport = FakeGoogleTransport(responses: [calendarPage(items: nil, kind: "calendar#events")])
        let wrongKindProvider = GoogleCalendarProvider(transport: wrongKindTransport, oauth: FakeGoogleOAuthSession())
        do {
            _ = try await wrongKindProvider.fetchCalendars()
            XCTFail("Expected malformed response")
        } catch GoogleCalendarError.malformedResponse {}
    }

    func testAllDayDatesUseInjectedCalendarAndMalformedCalendarSiblingsAreSkipped() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let allDay: [String: Any] = [
            "id": "all-day",
            "summary": "Conference",
            "start": ["date": "2024-03-10"],
            "end": ["date": "2024-03-11"]
        ]
        let transport = FakeGoogleTransport(responses: [eventPage(items: [allDay])])
        let provider = GoogleCalendarProvider(transport: transport, oauth: FakeGoogleOAuthSession(), calendar: calendar)
        let events = try await provider.fetchEvents(
            for: [CalendarModel(title: "Calendar", id: "cal")],
            from: Date(timeIntervalSince1970: 0),
            to: Date(timeIntervalSince1970: 2_000_000_000)
        )
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events[0].isAllDay)
        XCTAssertEqual(calendar.component(.hour, from: events[0].startDate), 0)
        XCTAssertEqual(calendar.component(.day, from: events[0].endDate), 11)

        let inventoryTransport = FakeGoogleTransport(responses: [calendarPage(items: [
            ["id": "missing-summary"],
            ["id": "valid", "summary": "Valid"]
        ])])
        let inventoryProvider = GoogleCalendarProvider(transport: inventoryTransport, oauth: FakeGoogleOAuthSession())
        let calendars = try await inventoryProvider.fetchCalendars()
        XCTAssertEqual(calendars.map(\.id), ["valid"])
    }

    func testMalformedEventIsSkippedWhileValidSiblingSurvives() async throws {
        var malformed = validEvent(id: "bad")
        malformed.removeValue(forKey: "start")
        let transport = FakeGoogleTransport(responses: [eventPage(items: [malformed, validEvent(id: "good")])])
        let oauth = FakeGoogleOAuthSession()
        let provider = GoogleCalendarProvider(transport: transport, oauth: oauth)
        let events = try await provider.fetchEvents(
            for: [CalendarModel(title: "Calendar", id: "cal")],
            from: Date(timeIntervalSince1970: 0),
            to: Date(timeIntervalSince1970: 100_000)
        )
        XCTAssertEqual(events.map(\.id), ["good"])
        XCTAssertEqual(events[0].calendarOpenURL?.host, "calendar.google.com")
        XCTAssertEqual(events[0].attendees.first?.isCurrentUser, true)
    }
}
