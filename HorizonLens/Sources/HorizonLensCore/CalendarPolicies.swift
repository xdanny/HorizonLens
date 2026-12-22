import Foundation

public enum CalendarDateRange: String, Hashable, Sendable, CaseIterable {
    case today = "today"
    case todayAndTomorrow = "today_n_tomorrow"

    public static let today_n_tomorrow = CalendarDateRange.todayAndTomorrow

    /// Half-open local-calendar-day bounds. No fixed 24/48-hour duration is used.
    public func bounds(now: Date, calendar: Calendar) -> (start: Date, end: Date) {
        let start = calendar.startOfDay(for: now)
        guard let firstNextDay = calendar.date(byAdding: .day, value: 1, to: start) else {
            return (start, start)
        }
        guard self == .todayAndTomorrow,
              let secondNextDay = calendar.date(byAdding: .day, value: 1, to: firstNextDay)
        else {
            return (start, firstNextDay)
        }
        return (start, secondNextDay)
    }
}

public typealias EventSelectionInput = EventModel
public typealias EventFilterInput = EventModel

public enum EventDeduplication {
    /// Deduplicate by ID while retaining the original position of the retained value.
    /// A resolved current-user attendee wins; ties retain the first copy.
    public static func deduplicate(_ events: [EventModel]) -> [EventModel] {
        var result: [EventModel] = []
        var indices: [String: Int] = [:]

        for event in events {
            guard let index = indices[event.id] else {
                indices[event.id] = result.count
                result.append(event)
                continue
            }
            if !result[index].hasResolvedCurrentUserAttendee && event.hasResolvedCurrentUserAttendee {
                result[index] = event
            }
        }
        return result
    }

    /// Stable start-date ordering: equal starts retain source order.
    public static func sortVisible(_ events: [EventModel]) -> [EventModel] {
        events.enumerated().sorted { lhs, rhs in
            if lhs.element.startDate == rhs.element.startDate {
                return lhs.offset < rhs.offset
            }
            return lhs.element.startDate < rhs.element.startDate
        }.map(\.element)
    }

    public static func deduplicateAndSort(_ events: [EventModel]) -> [EventModel] {
        sortVisible(deduplicate(events))
    }
}

public struct EventFilterSettings: Sendable {
    public var titleFilterRegexes: [String]
    public var allDayAppearance: AlldayEventsAppereance
    public var nonAllDayAppearance: NonAlldayEventsAppereance
    public var declinedAppearance: DeclinedEventsAppereance
    public var pastAppearance: PastEventsAppereance
    public var personalAppearance: PastEventsAppereance
    public var pendingAppearance: PendingEventsAppereance
    public var tentativeAppearance: TentativeEventsAppereance

    public var filterEventRegexes: [String] {
        get { titleFilterRegexes }
        set { titleFilterRegexes = newValue }
    }
    public var allDayEvents: AlldayEventsAppereance {
        get { allDayAppearance }
        set { allDayAppearance = newValue }
    }
    public var nonAllDayEvents: NonAlldayEventsAppereance {
        get { nonAllDayAppearance }
        set { nonAllDayAppearance = newValue }
    }
    public var declinedEventsAppereance: DeclinedEventsAppereance {
        get { declinedAppearance }
        set { declinedAppearance = newValue }
    }
    public var pastEventsAppereance: PastEventsAppereance {
        get { pastAppearance }
        set { pastAppearance = newValue }
    }
    public var personalEventsAppereance: PastEventsAppereance {
        get { personalAppearance }
        set { personalAppearance = newValue }
    }
    public var showPendingEvents: PendingEventsAppereance {
        get { pendingAppearance }
        set { pendingAppearance = newValue }
    }
    public var showTentativeEvents: TentativeEventsAppereance {
        get { tentativeAppearance }
        set { tentativeAppearance = newValue }
    }

    public init(
        titleFilterRegexes: [String] = [],
        allDayAppearance: AlldayEventsAppereance = .show,
        nonAllDayAppearance: NonAlldayEventsAppereance = .show,
        declinedAppearance: DeclinedEventsAppereance = .strikethrough,
        pastAppearance: PastEventsAppereance = .show_inactive,
        personalAppearance: PastEventsAppereance = .show_active,
        pendingAppearance: PendingEventsAppereance = .show,
        tentativeAppearance: TentativeEventsAppereance = .show
    ) {
        self.titleFilterRegexes = titleFilterRegexes
        self.allDayAppearance = allDayAppearance
        self.nonAllDayAppearance = nonAllDayAppearance
        self.declinedAppearance = declinedAppearance
        self.pastAppearance = pastAppearance
        self.personalAppearance = personalAppearance
        self.pendingAppearance = pendingAppearance
        self.tentativeAppearance = tentativeAppearance
    }
}

public enum EventFiltering {
    /// FR-034 menu filtering. Past and canceled events are intentionally not removed here.
    public static func filter(_ events: [EventFilterInput], settings: EventFilterSettings) -> [EventFilterInput] {
        let validRegexes = settings.titleFilterRegexes.compactMap { pattern -> NSRegularExpression? in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return regex
        }

        return events.filter { event in
            if let title = event.title,
               validRegexes.contains(where: { regex in
                   let range = NSRange(title.startIndex..., in: title)
                   return regex.firstMatch(in: title, range: range) != nil
               }) {
                return false
            }

            if event.isAllDay {
                switch settings.allDayAppearance {
                case .hide:
                    return false
                case .show_with_meeting_link_only where event.meetingLink == nil:
                    return false
                case .show, .show_with_meeting_link_only:
                    break
                }
            } else if settings.nonAllDayAppearance == .hide_without_meeting_link && event.meetingLink == nil {
                return false
            }

            if event.status != .canceled {
                if event.participationStatus == .declined && settings.declinedAppearance == .hide {
                    return false
                }
                if event.participationStatus == .pending && settings.pendingAppearance == .hide {
                    return false
                }
                if event.participationStatus == .tentative && settings.tentativeAppearance == .hide {
                    return false
                }
            }
            return true
        }
    }

    public static func visibleRows(
        _ events: [EventFilterInput],
        settings: EventFilterSettings,
        now: Date
    ) -> [EventFilterInput] {
        filter(events, settings: settings).filter { event in
            if event.isPersonal && settings.personalAppearance == .hide {
                return false
            }
            if event.endDate <= now && settings.pastAppearance == .hide {
                return false
            }
            return true
        }
    }
}

public struct EventSelectionSettings: Sendable {
    public var period: CalendarDateRange
    public var nonAllDayAppearance: NonAlldayEventsAppereance
    public var personalAppearance: PastEventsAppereance
    public var pendingAppearance: PendingEventsAppereance
    public var tentativeAppearance: TentativeEventsAppereance
    public var dismissedEvents: [EventDismissal]
    public var ongoingEventVisibility: OngoingEventVisibility
    /// An additional link requirement for callers such as script testing.
    public var requireMeetingLink: Bool

    public var showEventsForPeriod: CalendarDateRange {
        get { period }
        set { period = newValue }
    }
    public var nonAllDayEvents: NonAlldayEventsAppereance {
        get { nonAllDayAppearance }
        set { nonAllDayAppearance = newValue }
    }
    public var personalEventsAppereance: PastEventsAppereance {
        get { personalAppearance }
        set { personalAppearance = newValue }
    }
    public var showPendingEvents: PendingEventsAppereance {
        get { pendingAppearance }
        set { pendingAppearance = newValue }
    }
    public var showTentativeEvents: TentativeEventsAppereance {
        get { tentativeAppearance }
        set { tentativeAppearance = newValue }
    }

    public init(
        period: CalendarDateRange = .today,
        nonAllDayAppearance: NonAlldayEventsAppereance = .show,
        personalAppearance: PastEventsAppereance = .show_active,
        pendingAppearance: PendingEventsAppereance = .show,
        tentativeAppearance: TentativeEventsAppereance = .show,
        dismissedEvents: [EventDismissal] = [],
        ongoingEventVisibility: OngoingEventVisibility = .showTenMinBeforeNext,
        requireMeetingLink: Bool = false
    ) {
        self.period = period
        self.nonAllDayAppearance = nonAllDayAppearance
        self.personalAppearance = personalAppearance
        self.pendingAppearance = pendingAppearance
        self.tentativeAppearance = tentativeAppearance
        self.dismissedEvents = dismissedEvents
        self.ongoingEventVisibility = ongoingEventVisibility
        self.requireMeetingLink = requireMeetingLink
    }
}

public enum EventSelection {
    public static func nextEvent(
        from events: [EventSelectionInput],
        settings: EventSelectionSettings,
        now: Date,
        calendar: Calendar,
        gracePeriod: TimeInterval = 60
    ) -> EventSelectionInput? {
        let period = settings.period.bounds(now: now, calendar: calendar)
        let graceEnd = now.addingTimeInterval(gracePeriod)
        let candidates = EventDeduplication.deduplicateAndSort(events).filter { event in
            guard event.endDate > graceEnd else { return false }
            guard event.startDate < period.end else { return false }
            guard !event.isAllDay, event.status != .canceled else { return false }
            guard event.participationStatus != .declined else { return false }

            if settings.dismissedEvents.contains(where: {
                $0.id == event.id && $0.lastModifiedDate == event.lastModifiedDate
            }) {
                return false
            }

            if event.isPersonal && settings.personalAppearance != .show_active {
                return false
            }

            let appearanceRequiresLink = settings.nonAllDayAppearance == .show_inactive_without_meeting_link
                || settings.nonAllDayAppearance == .hide_without_meeting_link
            if (settings.requireMeetingLink || appearanceRequiresLink) && event.meetingLink == nil {
                return false
            }

            if event.participationStatus == .pending
                && (settings.pendingAppearance == .hide || settings.pendingAppearance == .show_inactive) {
                return false
            }
            if event.participationStatus == .tentative
                && (settings.tentativeAppearance == .hide || settings.tentativeAppearance == .show_inactive) {
                return false
            }
            return true
        }

        guard !candidates.isEmpty else { return nil }

        switch settings.ongoingEventVisibility {
        case .hideImmediateAfter:
            return candidates.first { $0.startDate >= now }
        case .showTenMinAfter:
            return candidates.first { now < $0.startDate.addingTimeInterval(600) }
        case .showTenMinBeforeNext:
            let running = candidates.filter { $0.startDate <= now }
            let upcoming = candidates.filter { $0.startDate > now }
            if let next = upcoming.first, next.startDate < now.addingTimeInterval(600) {
                return next
            }
            if let current = running.first {
                return current
            }
            return upcoming.first
        }
    }
}
