import Foundation
import HorizonLensCore

import EventKit
import AppKit

public enum EventKitPermissionState: String, Sendable, CaseIterable {
    case fullAccess
    case writeOnly
    case denied
    case restricted
    case notDetermined

    public var canReadEvents: Bool { self == .fullAccess }
}

public enum EventKitBackendError: Error, Sendable {
    case missingSelectedCalendars(Set<String>)
    case permissionRequired(EventKitPermissionState)
    case queryFailed(String)
}

/// A missing EventKit selection carries fresh inventory so Preferences can show/removable IDs
/// without discarding the last-known-good events.
public struct EventKitMissingSelectionError: Error, Sendable {
    public let missingCalendarIDs: Set<String>
    public let freshCalendars: [CalendarModel]

    public init(missingCalendarIDs: Set<String>, freshCalendars: [CalendarModel]) {
        self.missingCalendarIDs = missingCalendarIDs
        self.freshCalendars = freshCalendars
    }
}

/// EventKit values are snapshots, not EKEvent/EKCalendar objects escaping the adapter.
public struct EventKitCalendarSnapshot: Sendable {
    public let title: String
    public let id: String
    public let sourceTitle: String?
    public let sourceDescription: String?
    public let color: CalendarColor
    public let email: String?

    public init(
        title: String,
        id: String,
        sourceTitle: String? = nil,
        sourceDescription: String? = nil,
        color: CalendarColor = CalendarColor(red: 0, green: 0, blue: 0),
        email: String? = nil
    ) {
        self.title = title
        self.id = id
        self.sourceTitle = sourceTitle
        self.sourceDescription = sourceDescription
        self.color = color
        self.email = email
    }
}

public struct EventKitEventSnapshot: Sendable {
    public let calendarID: String
    public let calendarItemIdentifier: String
    public let title: String?
    public let notes: String?
    public let location: String?
    public let url: URL?
    public let organizer: EventOrganizer?
    public let attendees: [EventAttendee]
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let recurrent: Bool
    public let status: EventStatus
    public let lastModifiedDate: Date?

    public init(
        calendarID: String,
        calendarItemIdentifier: String,
        title: String? = nil,
        notes: String? = nil,
        location: String? = nil,
        url: URL? = nil,
        organizer: EventOrganizer? = nil,
        attendees: [EventAttendee] = [],
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false,
        recurrent: Bool = false,
        status: EventStatus = .none,
        lastModifiedDate: Date? = nil
    ) {
        self.calendarID = calendarID
        self.calendarItemIdentifier = calendarItemIdentifier
        self.title = title
        self.notes = notes
        self.location = location
        self.url = url
        self.organizer = organizer
        self.attendees = attendees
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.recurrent = recurrent
        self.status = status
        self.lastModifiedDate = lastModifiedDate
    }
}

/// Fakeable boundary for the blocking EventKit store. Implementations must revalidate calendar
/// identifiers in this method immediately before issuing the event predicate/query.
public protocol EventKitBackend: Sendable {
    func permissionState() async -> EventKitPermissionState
    func requestPermission() async -> EventKitPermissionState
    func fetchCalendars() async throws -> [EventKitCalendarSnapshot]
    func fetchEvents(calendarIDs: Set<String>, from: Date, to: Date) async throws -> [EventKitEventSnapshot]
    func refreshSources() async
}

public extension EventKitBackend {
    func cancelPendingOperations() async {}
    func refreshSources() async {}
}

public final class EventKitCalendarProvider: CalendarProvider, Sendable {
    public let id: CalendarProviderID = .macOSEventKit
    private let backend: any EventKitBackend
    private let calendar: Calendar

    public init(backend: any EventKitBackend, calendar: Calendar = .current) {
        self.backend = backend
        self.calendar = calendar
    }

    public var permissionState: EventKitPermissionState {
        get async { await backend.permissionState() }
    }

    public func requestPermission() async -> EventKitPermissionState {
        await backend.requestPermission()
    }

    public func refreshSources() async {
        await backend.refreshSources()
    }

    public func fetchCalendars() async throws -> [CalendarModel] {
        let permission = await backend.permissionState()
        guard permission.canReadEvents else {
            throw EventKitBackendError.permissionRequired(permission)
        }
        let snapshots = try await backend.fetchCalendars()
        return snapshots.map { snapshot in
            CalendarModel(
                title: snapshot.title,
                id: snapshot.id,
                source: snapshot.sourceTitle ?? "unknown",
                email: snapshot.email ?? Self.gmailAccountEmail(from: snapshot.sourceDescription),
                color: snapshot.color
            )
        }
    }

    public func fetchEvents(
        for calendars: [CalendarModel],
        from: Date,
        to: Date
    ) async throws -> [EventModel] {
        guard !calendars.isEmpty else { return [] }
        let permission = await backend.permissionState()
        guard permission.canReadEvents else {
            throw EventKitBackendError.permissionRequired(permission)
        }
        let selectedIDs = Set(calendars.map(\.id))
        let snapshots: [EventKitEventSnapshot]
        do {
            snapshots = try await backend.fetchEvents(calendarIDs: selectedIDs, from: from, to: to)
        } catch EventKitBackendError.missingSelectedCalendars(let missing) {
            // Re-read inventory only for the recovery path; never publish a partial event result.
            let fresh = try await fetchCalendars()
            throw EventKitMissingSelectionError(missingCalendarIDs: missing, freshCalendars: fresh)
        }
        let calendarsByID = Dictionary(uniqueKeysWithValues: calendars.map { ($0.id, $0) })
        var mapped: [EventModel] = []
        for snapshot in snapshots {
            guard let calendarModel = calendarsByID[snapshot.calendarID] else { continue }
            mapped.append(Self.eventModel(
                snapshot: snapshot,
                calendarModel: calendarModel,
                calendar: self.calendar
            ))
        }
        return EventDeduplication.deduplicate(mapped)
    }

    public func cancelPendingOperations() async {
        await backend.cancelPendingOperations()
    }

    public static func gmailAccountEmail(from description: String?) -> String? {
        guard let description else { return nil }
        guard let regex = try? NSRegularExpression(
            pattern: #"mailto:([A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,})"#,
            options: [.caseInsensitive]
        ) else { return nil }
        let range = NSRange(description.startIndex..., in: description)
        guard let match = regex.firstMatch(in: description, range: range),
              let capture = Range(match.range(at: 1), in: description) else { return nil }
        return String(description[capture])
    }

    private static func eventModel(
        snapshot: EventKitEventSnapshot,
        calendarModel: CalendarModel,
        calendar: Calendar
    ) -> EventModel {
        let isAllDay = snapshot.isAllDay || areLocalMidnights(snapshot.startDate, snapshot.endDate, calendar: calendar)
        let candidates = MeetingLinkDetector.allCandidates(
            location: snapshot.location,
            eventURL: snapshot.url,
            notes: snapshot.notes,
            calendarEmail: calendarModel.email,
            currentUserEmail: calendarModel.email
        )
        let primary = candidates.first
        return EventModel(
            id: "\(snapshot.calendarItemIdentifier):\(Int(snapshot.startDate.timeIntervalSince1970))",
            scriptIdentifier: snapshot.calendarItemIdentifier,
            lastModifiedDate: snapshot.lastModifiedDate,
            calendar: calendarModel,
            title: snapshot.title,
            status: snapshot.status,
            meetingLink: primary.map { MeetingLink(service: $0.service, url: $0.url) },
            alternateMeetingLinks: candidates.dropFirst().map { MeetingLink(service: $0.service, url: $0.url) },
            meetingLinkCandidates: candidates,
            organizer: snapshot.organizer,
            url: snapshot.url,
            calendarOpenURL: URL(string: "ical://ekevent/\(snapshot.calendarItemIdentifier)"),
            notes: snapshot.notes,
            location: snapshot.location,
            startDate: snapshot.startDate,
            endDate: snapshot.endDate,
            isAllDay: isAllDay,
            recurrent: snapshot.recurrent,
            attendees: snapshot.attendees
        )
    }

    private static func areLocalMidnights(_ start: Date, _ end: Date, calendar: Calendar) -> Bool {
        isLocalMidnight(start, calendar: calendar) && isLocalMidnight(end, calendar: calendar)
    }

    private static func isLocalMidnight(_ date: Date, calendar: Calendar) -> Bool {
        calendar.startOfDay(for: date) == date
    }
}

/// The real backend owns one EKEventStore in an actor. No process-wide mutable EventKit singleton
/// is used, and all blocking inventory/query work stays off the main actor.
public actor SystemEventKitBackend: EventKitBackend {
    private var eventStore: EKEventStore
    private var freshlyGrantedAccess = false

    public init(eventStore: EKEventStore? = nil) {
        self.eventStore = eventStore ?? EKEventStore()
    }

    public func permissionState() -> EventKitPermissionState {
        Self.mapAuthorizationStatus(EKEventStore.authorizationStatus(for: .event))
    }

    public func requestPermission() async -> EventKitPermissionState {
        let wasGrantedBefore = Self.mapAuthorizationStatus(EKEventStore.authorizationStatus(for: .event)).canReadEvents
        let status: EventKitPermissionState = await withCheckedContinuation { continuation in
            if #available(macOS 14.0, *) {
                eventStore.requestFullAccessToEvents { _, _ in
                    continuation.resume(returning: Self.mapAuthorizationStatus(EKEventStore.authorizationStatus(for: .event)))
                }
            } else {
                eventStore.requestAccess(to: .event) { _, _ in
                    continuation.resume(returning: Self.mapAuthorizationStatus(EKEventStore.authorizationStatus(for: .event)))
                }
            }
        }
        if status.canReadEvents {
            // Freshly granted EventKit access requires a fresh EKEventStore instance on
            // macOS 14+ so calaccessd populates calendars on the very first fetch.
            if !wasGrantedBefore {
                eventStore = EKEventStore()
                freshlyGrantedAccess = true
            } else {
                eventStore.reset()
            }
            eventStore.refreshSourcesIfNecessary()
        }
        return status
    }

    public func refreshSources() {
        eventStore.refreshSourcesIfNecessary()
    }

    public func fetchCalendars() async throws -> [EventKitCalendarSnapshot] {
        var ekCalendars = eventStore.calendars(for: .event)
        if ekCalendars.isEmpty && freshlyGrantedAccess {
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                eventStore.refreshSourcesIfNecessary()
                ekCalendars = eventStore.calendars(for: .event)
                if !ekCalendars.isEmpty { break }
            }
        }
        freshlyGrantedAccess = false
        return ekCalendars.map { calendar in
            let source = calendar.source
            return EventKitCalendarSnapshot(
                title: calendar.title,
                id: calendar.calendarIdentifier,
                sourceTitle: source?.title,
                sourceDescription: source.map { String(describing: $0) },
                color: Self.colorComponents(calendar.color)
            )
        }
    }

    public func fetchEvents(calendarIDs: Set<String>, from: Date, to: Date) throws -> [EventKitEventSnapshot] {
        let selected = calendarIDs.compactMap { eventStore.calendar(withIdentifier: $0) }
        let resolvedIDs = Set(selected.map(\.calendarIdentifier))
        let missing = calendarIDs.subtracting(resolvedIDs)
        guard missing.isEmpty else {
            throw EventKitBackendError.missingSelectedCalendars(missing)
        }
        guard !selected.isEmpty else { return [] }

        // This predicate is deliberately created after the fresh identifier resolution above.
        let predicate = eventStore.predicateForEvents(withStart: from, end: to, calendars: selected)
        let events = eventStore.events(matching: predicate)
        return events.compactMap { event -> EventKitEventSnapshot? in
            // On macOS EKEvent itself represents an occurrence; startDate/endDate are
            // the instance bounds and calendarItemIdentifier remains the raw series ID.
            let itemIdentifier = event.calendarItemIdentifier
            guard !itemIdentifier.isEmpty,
                  let calendarID = event.calendar?.calendarIdentifier,
                  let start = event.startDate,
                  let end = event.endDate else { return nil }
            return EventKitEventSnapshot(
                calendarID: calendarID,
                calendarItemIdentifier: itemIdentifier,
                title: event.title,
                notes: event.notes,
                location: event.location,
                url: event.url,
                organizer: Self.participant(event.organizer),
                attendees: event.attendees?.compactMap { Self.attendee($0) } ?? [],
                startDate: start,
                endDate: end,
                isAllDay: event.isAllDay,
                recurrent: event.recurrenceRules?.isEmpty == false || event.occurrenceDate != nil,
                status: Self.eventStatus(event.status),
                lastModifiedDate: event.lastModifiedDate
            )
        }
    }

    private static func mapAuthorizationStatus(_ status: EKAuthorizationStatus) -> EventKitPermissionState {
        if #available(macOS 14.0, *) {
            switch status {
            case .fullAccess: return .fullAccess
            case .writeOnly: return .writeOnly
            case .restricted: return .restricted
            case .denied: return .denied
            case .notDetermined: return .notDetermined
            default: return .notDetermined
            }
        } else {
            // Authorized has raw value 3 on macOS 12–13. Avoid referencing the deprecated
            // .authorized case in the newer availability branch.
            if status.rawValue == 3 { return .fullAccess }
            if status.rawValue == 1 { return .restricted }
            if status.rawValue == 2 { return .denied }
            return .notDetermined
        }
    }

    private static func colorComponents(_ color: NSColor) -> CalendarColor {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        let components = rgb.cgColor.components ?? []
        if components.count >= 3 {
            return CalendarColor(red: components[0], green: components[1], blue: components[2], alpha: components.count > 3 ? components[3] : 1)
        }
        let white = components.first ?? 0
        return CalendarColor(red: white, green: white, blue: white, alpha: components.count > 1 ? components[1] : 1)
    }

    private static func participant(_ participant: EKParticipant?) -> EventOrganizer? {
        guard let participant else { return nil }
        return EventOrganizer(name: participant.name, email: participantEmail(participant))
    }

    private static func attendee(_ participant: EKParticipant) -> EventAttendee? {
        EventAttendee(
            name: participant.name,
            email: participantEmail(participant),
            status: participantStatus(participant.participantStatus),
            optional: participant.participantRole == .optional,
            isCurrentUser: participant.isCurrentUser
        )
    }

    private static func participantEmail(_ participant: EKParticipant) -> String? {
        let value = participant.url.absoluteString
        guard !value.isEmpty else { return nil }
        if value.lowercased().hasPrefix("mailto:") {
            return String(value.dropFirst(7))
        }
        return value
    }

    private static func participantStatus(_ status: EKParticipantStatus) -> ParticipationStatus {
        switch status {
        case .accepted: return .accepted
        case .declined: return .declined
        case .tentative: return .tentative
        case .delegated: return .delegated
        case .completed: return .completed
        case .inProcess: return .inProcess
        case .pending: return .pending
        default: return .unknown
        }
    }

    private static func eventStatus(_ status: EKEventStatus) -> EventStatus {
        switch status {
        case .confirmed: return .confirmed
        case .tentative: return .tentative
        case .canceled: return .canceled
        default: return .none
        }
    }
}
