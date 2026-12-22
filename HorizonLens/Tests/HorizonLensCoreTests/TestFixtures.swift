import Foundation
@testable import HorizonLensCore

enum Fixtures {
    static let calendarModel = CalendarModel(
        title: "Work",
        id: "calendar-1",
        source: "Test Source",
        email: "calendar@example.com"
    )

    static let now = Date(timeIntervalSince1970: 1_700_000_000)

    static func calendar(timeZone: String = "America/New_York") -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: timeZone) ?? TimeZone.current
        result.locale = Locale(identifier: "en_US_POSIX")
        return result
    }

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, timeZone: String = "America/New_York") -> Date {
        var components = DateComponents()
        components.calendar = calendar(timeZone: timeZone)
        components.timeZone = TimeZone(identifier: timeZone)
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return components.date!
    }

    static func link(_ string: String, service: MeetingServiceID? = .zoom) -> MeetingLink {
        MeetingLink(service: service, url: URL(string: string)!)
    }

    static func event(
        id: String = "event-1",
        start: Date = now,
        end: Date = now.addingTimeInterval(3600),
        title: String? = "Meeting",
        status: EventStatus = .confirmed,
        link: MeetingLink? = nil,
        participationStatus: ParticipationStatus? = nil,
        eventURL: URL? = nil,
        attendees: [EventAttendee] = [EventAttendee(
            name: "Current User",
            email: "user@example.com",
            status: .accepted,
            isCurrentUser: true
        )],
        isAllDay: Bool = false,
        lastModifiedDate: Date? = nil
    ) -> EventModel {
        EventModel(
            id: id,
            lastModifiedDate: lastModifiedDate,
            calendar: calendarModel,
            title: title,
            status: status,
            participationStatus: participationStatus,
            meetingLink: link,
            url: eventURL,
            startDate: start,
            endDate: end,
            isAllDay: isAllDay,
            attendees: attendees
        )
    }

    static func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect {
        CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
    }

    static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }
}
