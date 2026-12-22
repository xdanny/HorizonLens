import Foundation

public enum NotificationKind: String, Codable, Hashable, Sendable, CaseIterable {
    case start = "start"
    case end = "end"
    case fullScreen = "fullscreen"
    case autoJoin = "autoJoin"
    case eventStartScript = "runScript"

    public static let fullscreen = NotificationKind.fullScreen
    public static let runScript = NotificationKind.eventStartScript
    public static let script = NotificationKind.eventStartScript
}

public struct PlannedNotification: Equatable, Sendable {
    public let eventID: String
    public let anchorDate: Date
    public let kind: NotificationKind
    public let offset: Int
    public let fireDate: Date
    public let identity: String
    public let requestIdentifier: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let soundName: String
    public let category: String
    public let thread: String
    public let timeSensitive: Bool
    public let userInfo: [String: String]
    public let triggerInterval: TimeInterval

    public init(
        eventID: String,
        anchorDate: Date,
        kind: NotificationKind,
        offset: Int,
        fireDate: Date,
        title: String,
        body: String,
        category: String,
        subtitle: String = "",
        soundName: String = "default",
        thread: String = "horizonlens",
        timeSensitive: Bool = true,
        userInfo: [String: String],
        triggerInterval: TimeInterval
    ) {
        self.eventID = eventID
        self.anchorDate = anchorDate
        self.kind = kind
        self.offset = offset
        self.fireDate = fireDate
        self.identity = "\(eventID)|\(Int(anchorDate.timeIntervalSince1970))|\(kind.rawValue)|\(offset)"
        self.requestIdentifier = "hl-plan-" + identity
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.soundName = soundName
        self.category = category
        self.thread = thread
        self.timeSensitive = timeSensitive
        self.userInfo = userInfo
        self.triggerInterval = triggerInterval
    }
}

public struct NotificationPlanningSettings: Sendable {
    public var startReminderEnabled: Bool
    public var startReminderOffset: TimeBeforeEvent
    public var endReminderEnabled: Bool
    public var endReminderOffset: TimeBeforeEventEnd
    public var fullScreenEnabled: Bool
    public var fullScreenOffset: TimeBeforeEvent
    public var fullScreenForEventsWithoutMeetingLink: Bool
    public var automaticJoinEnabled: Bool
    public var automaticJoinOffset: TimeBeforeEvent
    public var eventStartScriptEnabled: Bool
    public var eventStartScriptOffset: TimeBeforeEvent
    public var eventStartScriptLocation: URL?
    public var dismissedEventIDs: Set<String>
    public var dismissedEvents: [EventDismissal]
    public var titleFormat: EventTitleFormat
    public var genericTitle: String
    public var locale: Locale
    public var alertPresentationStyle: AlertPresentationStyle
    /// Empty means that the caller has not supplied a calendar restriction. When
    /// nonempty, only events from those calendars are planned.
    public var selectedCalendarIDs: Set<String>
    public var respectSelectedCalendars: Bool

    public init(
        startReminderEnabled: Bool = true,
        startReminderOffset: TimeBeforeEvent = .atStart,
        endReminderEnabled: Bool = true,
        endReminderOffset: TimeBeforeEventEnd = .atEnd,
        fullScreenEnabled: Bool = false,
        fullScreenOffset: TimeBeforeEvent = .atStart,
        fullScreenForEventsWithoutMeetingLink: Bool = false,
        automaticJoinEnabled: Bool = false,
        automaticJoinOffset: TimeBeforeEvent = .atStart,
        eventStartScriptEnabled: Bool = false,
        eventStartScriptOffset: TimeBeforeEvent = .atStart,
        eventStartScriptLocation: URL? = nil,
        dismissedEventIDs: Set<String> = [],
        dismissedEvents: [EventDismissal] = [],
        titleFormat: EventTitleFormat = .show,
        genericTitle: String = "Meeting",
        locale: Locale = Locale.current,
        alertPresentationStyle: AlertPresentationStyle = .island,
        selectedCalendarIDs: Set<String> = [],
        respectSelectedCalendars: Bool = false
    ) {
        self.startReminderEnabled = startReminderEnabled
        self.startReminderOffset = startReminderOffset
        self.endReminderEnabled = endReminderEnabled
        self.endReminderOffset = endReminderOffset
        self.fullScreenEnabled = fullScreenEnabled
        self.fullScreenOffset = fullScreenOffset
        self.fullScreenForEventsWithoutMeetingLink = fullScreenForEventsWithoutMeetingLink
        self.automaticJoinEnabled = automaticJoinEnabled
        self.automaticJoinOffset = automaticJoinOffset
        self.eventStartScriptEnabled = eventStartScriptEnabled
        self.eventStartScriptOffset = eventStartScriptOffset
        self.eventStartScriptLocation = eventStartScriptLocation
        self.dismissedEventIDs = dismissedEventIDs
        self.dismissedEvents = dismissedEvents
        self.titleFormat = titleFormat
        self.genericTitle = genericTitle
        self.locale = locale
        self.alertPresentationStyle = alertPresentationStyle
        self.selectedCalendarIDs = selectedCalendarIDs
        self.respectSelectedCalendars = respectSelectedCalendars
    }
}

public typealias NotificationPlanningEvent = EventModel

public enum NotificationPlanner {
    public static func plan(
        events: [NotificationPlanningEvent],
        settings: NotificationPlanningSettings,
        now: Date
    ) -> [PlannedNotification] {
        let dismissedIDs = settings.dismissedEventIDs.union(settings.dismissedEvents.map(\.id))
        var plans: [PlannedNotification] = []

        for event in events {
            guard !event.isAllDay,
                  !settings.respectSelectedCalendars || settings.selectedCalendarIDs.contains(event.calendar.id),
                  event.status != .canceled,
                  event.participationStatus != .declined,
                  !dismissedIDs.contains(event.id) else { continue }

            if settings.startReminderEnabled {
                appendPlan(
                    to: &plans,
                    event: event,
                    kind: .start,
                    anchor: event.startDate,
                    offset: settings.startReminderOffset.seconds,
                    settings: settings,
                    now: now
                )
            }
            if settings.endReminderEnabled {
                appendPlan(
                    to: &plans,
                    event: event,
                    kind: .end,
                    anchor: event.endDate,
                    offset: settings.endReminderOffset.seconds,
                    settings: settings,
                    now: now
                )
            }
            if settings.fullScreenEnabled,
               event.meetingLink != nil || settings.fullScreenForEventsWithoutMeetingLink {
                appendPlan(
                    to: &plans,
                    event: event,
                    kind: .fullScreen,
                    anchor: event.startDate,
                    offset: settings.fullScreenOffset.seconds,
                    settings: settings,
                    now: now
                )
            }
            if settings.automaticJoinEnabled {
                // A no-link event still gets a delayed action so it can be recorded processed.
                appendPlan(
                    to: &plans,
                    event: event,
                    kind: .autoJoin,
                    anchor: event.startDate,
                    offset: settings.automaticJoinOffset.seconds,
                    settings: settings,
                    now: now
                )
            }
            if settings.eventStartScriptEnabled && settings.eventStartScriptLocation != nil {
                appendPlan(
                    to: &plans,
                    event: event,
                    kind: .eventStartScript,
                    anchor: event.startDate,
                    offset: settings.eventStartScriptOffset.seconds,
                    settings: settings,
                    now: now
                )
            }
        }

        return plans.enumerated().sorted { lhs, rhs in
            if lhs.element.fireDate == rhs.element.fireDate {
                return lhs.offset < rhs.offset
            }
            return lhs.element.fireDate < rhs.element.fireDate
        }.map(\.element)
    }

    private static func appendPlan(
        to plans: inout [PlannedNotification],
        event: EventModel,
        kind: NotificationKind,
        anchor: Date,
        offset: Int,
        settings: NotificationPlanningSettings,
        now: Date
    ) {
        let fireDate = anchor.addingTimeInterval(-Double(offset))
        guard fireDate > now else { return }
        let title = settings.titleFormat == .none
            || settings.titleFormat == .generic
            || settings.titleFormat == .dot
            ? settings.genericTitle
            : event.title ?? settings.genericTitle
        let category = kind == .start ? "EVENT" : ""
        let plan = PlannedNotification(
            eventID: event.id,
            anchorDate: anchor,
            kind: kind,
            offset: offset,
            fireDate: fireDate,
            title: title,
            body: body(for: kind, offset: offset, locale: settings.locale),
            category: category,
            userInfo: ["eventID": event.id],
            triggerInterval: max(fireDate.timeIntervalSince(now), 0.5)
        )
        plans.append(plan)
    }

    private static func body(
        for kind: NotificationKind,
        offset: Int,
        locale: Locale
    ) -> String {
        let amount: String
        switch offset {
        case 5: amount = "5 seconds"
        case 60: amount = "1 minute"
        case 180: amount = "3 minutes"
        case 300: amount = "5 minutes"
        default: amount = "\(offset) seconds"
        }
        switch kind {
        case .start:
            return String(format: "Meeting starts in %@", locale: locale, amount)
        case .end:
            return String(format: "Meeting ends in %@", locale: locale, amount)
        case .fullScreen, .autoJoin, .eventStartScript:
            return String(format: "Meeting starts in %@", locale: locale, amount)
        }
    }
}

public enum EventActionKind: Hashable, Sendable {
    case fullScreen
    case autoJoin
    case startScript
}

public enum EventActionRejection: Equatable, Sendable {
    case screenLocked
    case alreadyProcessed
    case outsideWindow
    case inactiveAllDay
    case missingLink
}

public enum EventActionDecision: Equatable, Sendable {
    case run
    case reject(EventActionRejection)
}

public enum EventActionPolicy {
    public static func decision(
        for kind: EventActionKind,
        event: EventModel,
        now: Date,
        actionTime: TimeInterval,
        isScreenLocked: Bool = false,
        processedRecords: [ProcessedEventRecord] = [],
        fullScreenForEventsWithoutMeetingLink: Bool = false
    ) -> EventActionDecision {
        if isScreenLocked { return .reject(.screenLocked) }
        if processedRecords.contains(where: {
            $0.id == event.id && $0.lastModifiedDate == event.lastModifiedDate && now < $0.eventEndDate
        }) {
            return .reject(.alreadyProcessed)
        }
        if kind == .fullScreen && event.meetingLink == nil && !fullScreenForEventsWithoutMeetingLink {
            return .reject(.missingLink)
        }

        if event.isAllDay {
            guard event.startDate <= now && now < event.endDate else {
                return .reject(.inactiveAllDay)
            }
            return .run
        }

        switch kind {
        case .autoJoin:
            let lower = event.startDate.addingTimeInterval(-actionTime)
            let upper = event.startDate.addingTimeInterval(15)
            guard now > lower && now <= upper else { return .reject(.outsideWindow) }
        case .fullScreen, .startScript:
            let delta = event.startDate.timeIntervalSince(now)
            guard delta > 0 && delta <= actionTime else { return .reject(.outsideWindow) }
        }
        return .run
    }

    public static func processedRecord(for event: EventModel) -> ProcessedEventRecord {
        ProcessedEventRecord(
            id: event.id,
            lastModifiedDate: event.lastModifiedDate,
            eventEndDate: event.endDate
        )
    }

    public static func pruneProcessedRecords(
        _ records: [ProcessedEventRecord],
        now: Date
    ) -> [ProcessedEventRecord] {
        records.filter { now < $0.eventEndDate }
    }

    /// Reconcile processed records with the latest event snapshot. A changed modification
    /// date drops the old record so the action can fire again; end dates are refreshed.
    public static func reconcileProcessedRecords(
        _ records: [ProcessedEventRecord],
        events: [EventModel],
        now: Date
    ) -> [ProcessedEventRecord] {
        records.compactMap { record in
            guard let event = events.first(where: { $0.id == record.id }),
                  now < event.endDate,
                  record.lastModifiedDate == event.lastModifiedDate else { return nil }
            return ProcessedEventRecord(
                id: record.id,
                lastModifiedDate: record.lastModifiedDate,
                eventEndDate: event.endDate
            )
        }
    }

    /// Dismissals use ID-only suppression for notifications and due actions.
    public static func isDismissedByID(_ eventID: String, dismissals: [EventDismissal]) -> Bool {
        dismissals.contains { $0.id == eventID }
    }

    /// Refresh dismissal end dates without changing the original modification date.
    public static func reconcileDismissals(
        _ dismissals: [ProcessedEventRecord],
        events: [EventModel],
        now: Date
    ) -> [ProcessedEventRecord] {
        dismissals.compactMap { dismissal in
            guard let event = events.first(where: { $0.id == dismissal.id }),
                  now < event.endDate else { return nil }
            return ProcessedEventRecord(
                id: dismissal.id,
                lastModifiedDate: dismissal.lastModifiedDate,
                eventEndDate: event.endDate
            )
        }
    }
}

public enum NotificationReconciliation {
    public static func requiresReplacement(pending: PlannedNotification, desired: PlannedNotification) -> Bool {
        pending.title != desired.title
            || pending.subtitle != desired.subtitle
            || pending.body != desired.body
            || pending.soundName != desired.soundName
            || pending.category != desired.category
            || pending.thread != desired.thread
            || pending.timeSensitive != desired.timeSensitive
            || pending.userInfo != desired.userInfo
    }

    /// Only owned plan identifiers are stale candidates; snooze and foreign IDs survive.
    public static func staleOwnedIdentifiers(
        pendingIdentifiers: Set<String>,
        desiredIdentifiers: Set<String>
    ) -> [String] {
        pendingIdentifiers.filter {
            $0.hasPrefix("hl-plan-") && !desiredIdentifiers.contains($0)
        }.sorted()
    }
}
