import Foundation

/// A source of the current date. Policies receive a clock rather than reading it implicitly.
public protocol Clock: Sendable {
    var now: Date { get }
}

public struct LiveClock: Clock {
    public init() {}
    public var now: Date { Date() }
}

public struct CalendarColor: Codable, Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

public enum CalendarProviderID: String, Codable, Hashable, Sendable, CaseIterable {
    case macOSEventKit = "MacOS Calendar App"
    case googleCalendar = "Google Calendar API"
}

extension CalendarProviderID {
    public var displayName: String {
        switch self {
        case .macOSEventKit: return "macOS Calendar"
        case .googleCalendar: return "Google Calendar"
        }
    }
}

public struct CalendarModel: Codable, Hashable, Sendable {
    public let title: String
    public let id: String
    public let source: String
    public let email: String?
    public let color: CalendarColor

    public init(
        title: String,
        id: String,
        source: String = "unknown",
        email: String? = nil,
        color: CalendarColor = CalendarColor(red: 0, green: 0, blue: 0)
    ) {
        self.title = title
        self.id = id
        self.source = source
        self.email = email
        self.color = color
    }
}

public enum EventStatus: Int, Codable, Hashable, Sendable, CaseIterable {
    case none = 0
    case confirmed = 1
    case tentative = 2
    case canceled = 3
}

/// RSVP/participation values used by attendees and by the current-user attendee.
public enum ParticipationStatus: Int, Codable, Hashable, Sendable, CaseIterable {
    case unknown = 0
    case pending = 1
    case accepted = 2
    case declined = 3
    case tentative = 4
    case delegated = 5
    case completed = 6
    case inProcess = 7
}

public typealias AttendeeStatus = ParticipationStatus

public struct EventOrganizer: Codable, Hashable, Sendable {
    public let name: String
    public let email: String?

    public init(name: String? = nil, email: String? = nil, localizedNoName: String = "No name") {
        self.name = name ?? email ?? localizedNoName
        self.email = email
    }
}

public struct EventAttendee: Codable, Hashable, Sendable {
    public let name: String
    public let email: String?
    public let status: ParticipationStatus
    public let optional: Bool
    public let isCurrentUser: Bool

    public init(
        name: String? = nil,
        email: String? = nil,
        status: ParticipationStatus = .unknown,
        optional: Bool = false,
        isCurrentUser: Bool = false,
        localizedNoName: String = "No name"
    ) {
        self.name = name ?? email ?? localizedNoName
        self.email = email
        self.status = status
        self.optional = optional
        self.isCurrentUser = isCurrentUser
    }
}

public typealias Organizer = EventOrganizer
public typealias Attendee = EventAttendee

public enum MeetingLinkSource: Int, Codable, Hashable, Sendable, CaseIterable {
    case providerConferenceData = 60
    case eventURL = 50
    case location = 40
    case notes = 30
    case strippedHTMLNotes = 20
    case customRegex = 10
}

public struct MeetingLink: Codable, Hashable, Sendable {
    public let service: MeetingServiceID?
    public let url: URL

    public init(service: MeetingServiceID? = nil, url: URL) {
        self.service = service
        self.url = url
    }

    private enum CodingKeys: String, CodingKey {
        case service, url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(URL.self, forKey: .url)
        if let rawValue = try? container.decode(String.self, forKey: .service) {
            service = MeetingServiceID(rawValue: rawValue)
        } else {
            service = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(service?.rawValue, forKey: .service)
        try container.encode(url, forKey: .url)
    }
}

/// A detected link. Match location is deliberately excluded from equality and hashing.
public struct MeetingLinkCandidate: Codable, Hashable, Sendable {
    public let url: URL
    public let service: MeetingServiceID?
    public let source: MeetingLinkSource
    public let matchLocation: Int

    public init(
        url: URL,
        service: MeetingServiceID? = nil,
        source: MeetingLinkSource,
        matchLocation: Int = 0
    ) {
        self.url = url
        self.service = service
        self.source = source
        self.matchLocation = matchLocation
    }

    private enum CodingKeys: String, CodingKey {
        case url, service, source, matchLocation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(URL.self, forKey: .url)
        source = try container.decode(MeetingLinkSource.self, forKey: .source)
        matchLocation = (try? container.decode(Int.self, forKey: .matchLocation)) ?? 0
        if let rawValue = try? container.decode(String.self, forKey: .service) {
            service = MeetingServiceID(rawValue: rawValue)
        } else {
            service = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        try container.encode(service?.rawValue, forKey: .service)
        try container.encode(source, forKey: .source)
        try container.encode(matchLocation, forKey: .matchLocation)
    }

    public static func == (lhs: MeetingLinkCandidate, rhs: MeetingLinkCandidate) -> Bool {
        lhs.url == rhs.url && lhs.service == rhs.service && lhs.source == rhs.source
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(url)
        hasher.combine(service)
        hasher.combine(source)
    }
}

public struct EventDismissal: Codable, Hashable, Sendable {
    public let id: String
    public let lastModifiedDate: Date?

    public init(id: String, lastModifiedDate: Date? = nil) {
        self.id = id
        self.lastModifiedDate = lastModifiedDate
    }
}

public typealias EventSelectionDismissal = EventDismissal

public struct ProcessedEventRecord: Codable, Hashable, Sendable {
    public let id: String
    public let lastModifiedDate: Date?
    public let eventEndDate: Date

    public init(id: String, lastModifiedDate: Date? = nil, eventEndDate: Date) {
        self.id = id
        self.lastModifiedDate = lastModifiedDate
        self.eventEndDate = eventEndDate
    }
}

public typealias ProcessedEvent = ProcessedEventRecord

public struct EventModel: Codable, Hashable, Sendable {
    public let id: String
    public let scriptIdentifier: String
    public let lastModifiedDate: Date?
    public let calendar: CalendarModel
    public let title: String?
    public let status: EventStatus
    public let participationStatus: ParticipationStatus
    public let meetingLink: MeetingLink?
    public let alternateMeetingLinks: [MeetingLink]
    public let meetingLinkCandidates: [MeetingLinkCandidate]
    public let organizer: EventOrganizer?
    public let url: URL?
    public let conferenceURL: URL?
    public let calendarOpenURL: URL?
    public let notes: String?
    public let location: String?
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let recurrent: Bool
    public let attendees: [EventAttendee]

    public init(
        id: String,
        scriptIdentifier: String? = nil,
        lastModifiedDate: Date? = nil,
        calendar: CalendarModel,
        title: String? = nil,
        status: EventStatus = .none,
        participationStatus: ParticipationStatus? = nil,
        meetingLink: MeetingLink? = nil,
        alternateMeetingLinks: [MeetingLink] = [],
        meetingLinkCandidates: [MeetingLinkCandidate] = [],
        organizer: EventOrganizer? = nil,
        url: URL? = nil,
        conferenceURL: URL? = nil,
        calendarOpenURL: URL? = nil,
        notes: String? = nil,
        location: String? = nil,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false,
        recurrent: Bool = false,
        attendees: [EventAttendee] = []
    ) {
        self.id = id
        self.scriptIdentifier = scriptIdentifier ?? id
        self.lastModifiedDate = lastModifiedDate
        self.calendar = calendar
        self.title = title
        self.status = status
        self.participationStatus = participationStatus
            ?? attendees.first(where: { $0.isCurrentUser })?.status
            ?? .unknown
        self.meetingLink = meetingLink
        self.alternateMeetingLinks = alternateMeetingLinks
        self.meetingLinkCandidates = meetingLinkCandidates
        self.organizer = organizer
        self.url = url
        self.conferenceURL = conferenceURL
        self.calendarOpenURL = calendarOpenURL
        self.notes = notes
        self.location = location
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.recurrent = recurrent
        self.attendees = attendees
    }

    /// Personal events are the attendee-less events in the menu model.
    public var isPersonal: Bool { attendees.isEmpty }

    /// An unresolved current-user attendee does not win duplicate selection.
    public var hasResolvedCurrentUserAttendee: Bool {
        attendees.contains { $0.isCurrentUser && $0.status != .unknown }
    }

    public var primaryMeetingLink: MeetingLink? { meetingLink }
}

public struct ProviderHealth: Codable, Hashable, Sendable {
    public var lastSuccessfulRefresh: Date?
    public var lastAttemptedRefresh: Date?
    public var lastErrorDescription: String?
    public var isStale: Bool
    public var authRequired: Bool
    public var calendarPermissionRequired: Bool

    public init(
        lastSuccessfulRefresh: Date? = nil,
        lastAttemptedRefresh: Date? = nil,
        lastErrorDescription: String? = nil,
        isStale: Bool = false,
        authRequired: Bool = false,
        calendarPermissionRequired: Bool = false
    ) {
        self.lastSuccessfulRefresh = lastSuccessfulRefresh
        self.lastAttemptedRefresh = lastAttemptedRefresh
        self.lastErrorDescription = lastErrorDescription
        self.isStale = isStale
        self.authRequired = authRequired
        self.calendarPermissionRequired = calendarPermissionRequired
    }

    public enum ErrorCategory: Sendable {
        case network
        case authentication
        case calendarPermission
        case other
    }

    public mutating func succeeded(at date: Date) {
        lastSuccessfulRefresh = date
        lastAttemptedRefresh = date
        lastErrorDescription = nil
        isStale = false
        authRequired = false
        calendarPermissionRequired = false
    }

    public mutating func failed(
        at date: Date,
        description: String,
        category: ErrorCategory = .other
    ) {
        lastAttemptedRefresh = date
        lastErrorDescription = description
        isStale = true
        authRequired = category == .authentication
        calendarPermissionRequired = category == .calendarPermission
    }
}

public struct Browser: Codable, Hashable, Sendable {
    public let name: String
    public let path: String
    public let arguments: String
    public let deletable: Bool

    public init(
        name: String,
        path: String,
        arguments: String = "",
        deletable: Bool = true
    ) {
        self.name = name
        self.path = path
        self.arguments = arguments
        self.deletable = deletable
    }

    public static let systemDefault = Browser(
        name: "Default Browser",
        path: "",
        arguments: "",
        deletable: false
    )
}

public struct Bookmark: Codable, Hashable, Sendable {
    public let name: String
    public let service: String
    public let url: URL

    public init(name: String, service: String, url: URL) {
        self.name = name
        self.service = service
        self.url = url
    }
}

public enum MeetingOpeningMode: String, Codable, Hashable, Sendable, CaseIterable {
    case meetInOne = "meetInOne"
    case googleMeetPWA = "googleMeetPWA"
    case zoomApp = "zoomApp"
    case zoomWebApp = "zoomWebApp"
    case teamsApp = "teamsApp"
    case jitsiApp = "jitsiApp"
    case slackApp = "slackApp"
}

extension MeetingOpeningMode {
    public var displayName: String {
        switch self {
        case .meetInOne: return "Meet in one step"
        case .googleMeetPWA: return "Google Meet web app"
        case .zoomApp: return "Zoom app"
        case .zoomWebApp: return "Zoom web app"
        case .teamsApp: return "Microsoft Teams app"
        case .jitsiApp: return "Jitsi app"
        case .slackApp: return "Slack app"
        }
    }
}
