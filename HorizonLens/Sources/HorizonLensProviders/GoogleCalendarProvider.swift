import Foundation
import HorizonLensCore

/// Google Calendar HTTP policy, including the single forced-refresh/retry rule.
public actor GoogleCalendarHTTPClient {
    private let transport: any GoogleTransport
    private let oauth: any GoogleOAuthSession

    public init(transport: any GoogleTransport, oauth: any GoogleOAuthSession) {
        self.transport = transport
        self.oauth = oauth
    }

    public func data(for url: URL, calendarID: String? = nil) async throws -> Data {
        var token = try await accessToken(forceRefresh: false)
        var didForceRefresh = false

        while true {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await transport.data(for: request)
            } catch let error as GoogleCalendarError {
                throw error
            } catch {
                throw GoogleCalendarError.transport("Google Calendar network request failed")
            }
            guard let http = response as? HTTPURLResponse else {
                throw GoogleCalendarError.transport("Invalid Google Calendar response")
            }
            switch GoogleCalendarPolicy.classify(statusCode: http.statusCode, data: data) {
            case .success:
                return data
            case .rateLimited:
                throw GoogleCalendarError.quotaExceeded
            case .other(let status):
                throw GoogleCalendarError.httpStatus(status)
            case .invalidResponse:
                throw GoogleCalendarError.malformedResponse("Invalid Google Calendar HTTP response")
            case .unauthorized:
                if didForceRefresh { throw GoogleCalendarError.authenticationRequired }
                didForceRefresh = true
                token = try await accessToken(forceRefresh: true)
            case .forbidden(quota: true):
                throw GoogleCalendarError.quotaExceeded
            case .forbidden(quota: false):
                if didForceRefresh {
                    throw GoogleCalendarError.forbiddenCalendar(calendarID ?? "")
                }
                didForceRefresh = true
                token = try await accessToken(forceRefresh: true)
            }
        }
    }

    public func page(for url: URL, kind: GooglePayloadKind, calendarID: String? = nil) async throws -> GooglePage {
        let data = try await data(for: url, calendarID: calendarID)
        return try GoogleCalendarPagination.parsePage(data, kind: kind)
    }

    private func accessToken(forceRefresh: Bool) async throws -> String {
        do {
            return try await oauth.accessToken(forceRefresh: forceRefresh)
        } catch let error as GoogleCalendarError {
            throw error
        } catch GoogleOAuthError.tokenRejected, GoogleOAuthError.notAuthorized {
            throw GoogleCalendarError.authenticationRequired
        } catch {
            // A transient token-endpoint/network failure is not an auth-required state and
            // must never cause an expired token to be used.
            throw GoogleCalendarError.transport("Google authorization is temporarily unavailable")
        }
    }
}

public actor GoogleCalendarProvider: InteractiveCalendarProvider {
    public let id: CalendarProviderID = .googleCalendar
    private let oauth: any GoogleOAuthSession
    private let httpClient: GoogleCalendarHTTPClient
    private let calendar: Calendar

    public init(
        transport: any GoogleTransport,
        oauth: any GoogleOAuthSession,
        calendar: Calendar = .current
    ) {
        self.oauth = oauth
        self.httpClient = GoogleCalendarHTTPClient(transport: transport, oauth: oauth)
        self.calendar = calendar
    }

    public init(
        oauth: any GoogleOAuthSession,
        transport: any GoogleTransport,
        calendar: Calendar = .current
    ) {
        self.init(transport: transport, oauth: oauth, calendar: calendar)
    }

    public func refreshSources() async {}

    public func signIn(forcePrompt: Bool) async throws {
        try await oauth.authorize(forcePrompt: forcePrompt)
    }

    public func signOut() async {
        await oauth.signOut()
    }

    public func resumeAuthorization(_ url: URL) async -> Bool {
        await oauth.resume(url)
    }

    public func cancelPendingOperations() async {
        await oauth.cancelPendingOperations()
    }

    public func fetchCalendars() async throws -> [CalendarModel] {
        let accountEmail = await oauth.accountEmail()
        let initial = URL(string: "https://www.googleapis.com/calendar/v3/users/me/calendarList?maxResults=250&showHidden=true")!
        let objects = try await fetchAllPages(initialURL: initial, kind: .calendarList)
        if objects.isEmpty { throw GoogleCalendarError.emptyCalendarInventory }
        let result = objects.compactMap { Self.calendarModel($0, accountEmail: accountEmail) }
        guard !result.isEmpty else {
            throw GoogleCalendarError.malformedResponse("Google calendarList contained no valid calendars")
        }
        return result
    }

    public func fetchEvents(
        for calendars: [CalendarModel],
        from: Date,
        to: Date
    ) async throws -> [EventModel] {
        guard !calendars.isEmpty else { return [] }
        let accountEmail = await oauth.accountEmail()
        var result: [EventModel] = []
        var successfulCalendars = 0
        var forbidden: [GoogleCalendarError] = []

        for calendar in calendars {
            let url = Self.eventsURL(calendarID: calendar.id, from: from, to: to)
            do {
                let objects = try await fetchAllPages(
                    initialURL: url,
                    kind: .events,
                    calendarID: calendar.id
                )
                // A malformed sibling is skipped; valid events from the same page survive.
                result.append(contentsOf: objects.compactMap { object in
                    try? Self.eventModel(object, calendarModel: calendar, accountEmail: accountEmail, calendar: self.calendar)
                })
                successfulCalendars += 1
            } catch let error as GoogleCalendarError {
                if case .forbiddenCalendar = error {
                    forbidden.append(error)
                    continue
                }
                throw error
            }
        }

        if successfulCalendars == 0, let firstForbidden = forbidden.first {
            throw firstForbidden
        }
        return EventDeduplication.deduplicate(result)
    }

    public static func escapeCalendarID(_ id: String) -> String {
        GoogleCalendarPagination.percentEncode(id)
    }

    public static func eventsURL(calendarID: String, from: Date, to: Date) -> URL {
        let path = "https://www.googleapis.com/calendar/v3/calendars/\(escapeCalendarID(calendarID))/events"
        var components = URLComponents(string: path)!
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let parameters = [
            ("singleEvents", "true"),
            ("orderBy", "startTime"),
            ("eventTypes", "default"),
            ("timeMin", formatter.string(from: from)),
            ("timeMax", formatter.string(from: to))
        ]
        components.percentEncodedQuery = parameters.map {
            "\(GoogleCalendarPagination.percentEncode($0.0))=\(GoogleCalendarPagination.percentEncode($0.1))"
        }.joined(separator: "&")
        return components.url ?? URL(string: path)!
    }

    private func fetchAllPages(
        initialURL: URL,
        kind: GooglePayloadKind,
        calendarID: String? = nil
    ) async throws -> [[String: Any]] {
        var url = initialURL
        var visitedTokens: Set<String> = []
        var result: [[String: Any]] = []
        while true {
            let page = try await httpClient.page(for: url, kind: kind, calendarID: calendarID)
            result.append(contentsOf: page.items)
            guard let token = page.nextPageToken, !token.isEmpty else { return result }
            guard visitedTokens.insert(token).inserted else {
                throw GoogleCalendarError.paginationCycle(token)
            }
            url = GoogleCalendarPagination.nextURL(original: url, nextPageToken: token)
        }
    }

    private static func calendarModel(_ object: [String: Any], accountEmail: String?) -> CalendarModel? {
        guard let id = object["id"] as? String, !id.isEmpty,
              let title = object["summary"] as? String else { return nil }
        return CalendarModel(
            title: title,
            id: id,
            source: accountEmail ?? "Google Calendar",
            email: accountEmail,
            color: color(object["backgroundColor"] as? String)
        )
    }

    private static func color(_ value: String?) -> CalendarColor {
        guard let value, value.hasPrefix("#") else { return CalendarColor(red: 0, green: 0, blue: 0) }
        let hex = String(value.dropFirst())
        guard hex.count == 6 || hex.count == 8, let number = UInt32(hex, radix: 16) else {
            return CalendarColor(red: 0, green: 0, blue: 0)
        }
        let red = Double((number >> (hex.count == 8 ? 24 : 16)) & 0xff) / 255
        let green = Double((number >> (hex.count == 8 ? 16 : 8)) & 0xff) / 255
        let blue = Double((number >> (hex.count == 8 ? 8 : 0)) & 0xff) / 255
        let alpha = hex.count == 8 ? Double(number & 0xff) / 255 : 1
        return CalendarColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    private static func eventModel(
        _ object: [String: Any],
        calendarModel: CalendarModel,
        accountEmail: String?,
        calendar: Calendar
    ) throws -> EventModel? {
        guard let id = try optionalString(object, key: "id"), !id.isEmpty else { return nil }
        let updated = try optionalString(object, key: "updated")
        let lastModified = try updated.map { try parseDateTime($0) }
        let title = try optionalString(object, key: "summary")
        let notes = try optionalString(object, key: "description")
        let location = try optionalString(object, key: "location")
        let statusString = try optionalString(object, key: "status")
        let status: EventStatus
        switch statusString {
        case "confirmed": status = .confirmed
        case "tentative": status = .tentative
        case "cancelled": status = .canceled
        default: status = .none
        }

        guard let startObject = try optionalObject(object, key: "start"),
              let endObject = try optionalObject(object, key: "end") else { return nil }
        let start = try parseEventTime(startObject, calendar: calendar)
        let end = try parseEventTime(endObject, calendar: calendar)
        guard start.isAllDay == end.isAllDay else { return nil }

        let organizer: EventOrganizer?
        if let organizerObject = try optionalObject(object, key: "organizer") {
            let organizerName = try optionalString(organizerObject, key: "displayName")
            let fallbackName = try optionalString(organizerObject, key: "name")
            organizer = EventOrganizer(
                name: organizerName ?? fallbackName,
                email: try optionalString(organizerObject, key: "email")
            )
        } else {
            organizer = nil
        }

        var attendees: [EventAttendee] = []
        if let rawAttendees = object["attendees"] {
            guard let values = rawAttendees as? [Any] else { return nil }
            for value in values {
                guard let attendee = value as? [String: Any] else { return nil }
                let email = try optionalString(attendee, key: "email")
                let name = try optionalString(attendee, key: "displayName")
                let isCurrentUser = try optionalBool(attendee, key: "self") ?? false
                let isOptional = try optionalBool(attendee, key: "optional") ?? false
                let response = try optionalString(attendee, key: "responseStatus")
                attendees.append(EventAttendee(
                    name: name,
                    email: email,
                    status: participationStatus(response),
                    optional: isOptional,
                    isCurrentUser: isCurrentUser
                ))
            }
        }

        let htmlLink = try optionalString(object, key: "htmlLink")
        let eventURL = try htmlLink.map { value -> URL in
            guard let url = URL(string: value), url.scheme != nil else {
                throw GoogleCalendarError.malformedResponse("Invalid Google event URL")
            }
            return url
        }
        let conferenceURL = try conferenceEntryPoint(object)
        let recurringEventId = try optionalString(object, key: "recurringEventId")
        var recurrent = recurringEventId != nil
        if let recurrence = object["recurrence"] {
            guard let values = recurrence as? [Any] else { return nil }
            recurrent = recurrent || !values.isEmpty
        }

        let candidates = MeetingLinkDetector.allCandidates(
            conferenceURL: conferenceURL,
            location: location,
            eventURL: eventURL,
            notes: notes,
            calendarEmail: calendarModel.email,
            currentUserEmail: accountEmail
        )
        let primary = candidates.first
        return EventModel(
            id: id,
            lastModifiedDate: lastModified,
            calendar: calendarModel,
            title: title,
            status: status,
            meetingLink: primary.map { MeetingLink(service: $0.service, url: $0.url) },
            alternateMeetingLinks: candidates.dropFirst().map { MeetingLink(service: $0.service, url: $0.url) },
            meetingLinkCandidates: candidates,
            organizer: organizer,
            url: eventURL,
            conferenceURL: conferenceURL,
            calendarOpenURL: eventURL,
            notes: notes,
            location: location,
            startDate: start.date,
            endDate: end.date,
            isAllDay: start.isAllDay,
            recurrent: recurrent,
            attendees: attendees
        )
    }

    private static func parseEventTime(_ object: [String: Any], calendar: Calendar) throws -> (date: Date, isAllDay: Bool) {
        let dateTime = try optionalString(object, key: "dateTime")
        let date = try optionalString(object, key: "date")
        if let dateTime {
            guard date == nil else { throw GoogleCalendarError.malformedResponse("Ambiguous Google event time") }
            return (try parseDateTime(dateTime), false)
        }
        guard let date else { throw GoogleCalendarError.malformedResponse("Missing Google event time") }
        return (try parseCalendarDate(date, calendar: calendar), true)
    }

    private static func parseDateTime(_ value: String) throws -> Date {
        guard value.contains("T") else { throw GoogleCalendarError.malformedResponse("Invalid Google dateTime") }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let ordinary = ISO8601DateFormatter()
        ordinary.formatOptions = [.withInternetDateTime]
        guard let date = ordinary.date(from: value) else {
            throw GoogleCalendarError.malformedResponse("Invalid Google dateTime")
        }
        return date
    }

    private static func parseCalendarDate(_ value: String, calendar: Calendar) throws -> Date {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else {
            throw GoogleCalendarError.malformedResponse("Invalid Google calendar date")
        }
        return date
    }

    private static func conferenceEntryPoint(_ object: [String: Any]) throws -> URL? {
        guard let raw = object["conferenceData"] else { return nil }
        guard let conference = raw as? [String: Any] else {
            throw GoogleCalendarError.malformedResponse("Invalid Google conferenceData")
        }
        guard let rawPoints = conference["entryPoints"] else { return nil }
        guard let points = rawPoints as? [Any] else {
            throw GoogleCalendarError.malformedResponse("Invalid Google conference entryPoints")
        }
        for value in points {
            guard let point = value as? [String: Any],
                  let type = try optionalString(point, key: "entryPointType") else {
                throw GoogleCalendarError.malformedResponse("Invalid Google conference entry point")
            }
            if type == "video" {
                guard let uri = try optionalString(point, key: "uri"),
                      let url = URL(string: uri), url.scheme != nil else {
                    throw GoogleCalendarError.malformedResponse("Invalid Google video entry point")
                }
                return url
            }
        }
        return nil
    }

    private static func participationStatus(_ value: String?) -> ParticipationStatus {
        switch value {
        case "accepted": return .accepted
        case "declined": return .declined
        case "tentative": return .tentative
        case "needsAction": return .pending
        default: return .unknown
        }
    }

    private static func optionalString(_ object: [String: Any], key: String) throws -> String? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let string = value as? String else {
            throw GoogleCalendarError.malformedResponse("Google \(key) must be a string")
        }
        return string
    }

    private static func optionalBool(_ object: [String: Any], key: String) throws -> Bool? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let bool = value as? Bool else {
            throw GoogleCalendarError.malformedResponse("Google \(key) must be a Boolean")
        }
        return bool
    }

    private static func optionalObject(_ object: [String: Any], key: String) throws -> [String: Any]? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let object = value as? [String: Any] else {
            throw GoogleCalendarError.malformedResponse("Google \(key) must be an object")
        }
        return object
    }
}
