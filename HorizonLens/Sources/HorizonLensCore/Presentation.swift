import Foundation

public typealias StatusBarEventInput = EventModel

public enum StatusBarPresentationMode: String, Hashable, Sendable {
    case idle
    case noUpcoming
    case nextEvent
    case afterThreshold
}

public enum StatusBarIconFormat: String, Hashable, Sendable, CaseIterable {
    case none
    case eventtype
    case appicon
    case calendar
}

public enum StatusBarIcon: Equatable, Sendable {
    case appIcon
    case calendar
    case calendarCheckmark
    case service(String)
    case none
    case blank
}

public enum StatusBarTitleLayout: Equatable, Sendable {
    case none
    case inline
    case stacked
}

public enum StatusBarTimeLayout: Equatable, Sendable {
    case inline
    case stacked
    case hidden
}

public enum StatusBarParticipationStyle: Equatable, Sendable {
    case normal
    case underlined
    case inactive
}

public struct StatusBarLayoutMetrics: Equatable, Sendable {
    public let inlineFontSize: CGFloat
    public let stackedIconSize: CGFloat
    public let stackedTitleFontSize: CGFloat
    public let stackedTimeFontSize: CGFloat

    public init(
        inlineFontSize: CGFloat = 13,
        stackedIconSize: CGFloat = 16,
        stackedTitleFontSize: CGFloat = 10,
        stackedTimeFontSize: CGFloat = 9
    ) {
        self.inlineFontSize = inlineFontSize
        self.stackedIconSize = stackedIconSize
        self.stackedTitleFontSize = stackedTitleFontSize
        self.stackedTimeFontSize = stackedTimeFontSize
    }
}

public struct StatusBarPresentation: Equatable, Sendable {
    public let mode: StatusBarPresentationMode
    public let title: String
    public let time: String
    public let tooltip: String
    public let icon: StatusBarIcon
    public let titleLayout: StatusBarTitleLayout
    public let timeLayout: StatusBarTimeLayout
    public let participationStyle: StatusBarParticipationStyle

    public var metrics: StatusBarLayoutMetrics {
        StatusBarLayoutMetrics()
    }

    public init(
        mode: StatusBarPresentationMode,
        title: String = "",
        time: String = "",
        tooltip: String = "",
        icon: StatusBarIcon,
        titleLayout: StatusBarTitleLayout = .none,
        timeLayout: StatusBarTimeLayout = .hidden,
        participationStyle: StatusBarParticipationStyle = .normal
    ) {
        self.mode = mode
        self.title = title
        self.time = time
        self.tooltip = tooltip
        self.icon = icon
        self.titleLayout = titleLayout
        self.timeLayout = timeLayout
        self.participationStyle = participationStyle
    }
}

public struct StatusBarPresenterSettings: Sendable {
    public var hasSelectedCalendars: Bool
    public var titleFormat: EventTitleFormat
    public var timeFormat: EventTimeFormat
    public var iconFormat: StatusBarIconFormat
    public var titleLength: Int
    public var farEventEnabled: Bool
    public var farEventThresholdMinutes: Int
    public var pendingAppearance: PendingEventsAppereance
    public var tentativeAppearance: TentativeEventsAppereance
    public var genericTitle: String
    public var noTitle: String
    public var nowLeftFormat: String
    public var inFormat: String
    public var locale: Locale
    public var unavailableIconNames: Set<String>

    public var eventTitleFormat: EventTitleFormat {
        get { titleFormat }
        set { titleFormat = newValue }
    }
    public var eventTimeFormat: EventTimeFormat {
        get { timeFormat }
        set { timeFormat = newValue }
    }
    public var statusbarEventTitleLength: Int {
        get { titleLength }
        set { titleLength = newValue }
    }
    public var showEventMaxTimeUntilEventEnabled: Bool {
        get { farEventEnabled }
        set { farEventEnabled = newValue }
    }
    public var showEventMaxTimeUntilEventThreshold: Int {
        get { farEventThresholdMinutes }
        set { farEventThresholdMinutes = newValue }
    }
    public var eventTitleIconFormat: EventTitleIconFormat {
        get {
            switch iconFormat {
            case .none: return .none
            case .calendar: return .iconCalendar
            case .appicon: return .appIcon
            case .eventtype: return .msTeamsIcon
            }
        }
        set {
            switch newValue {
            case .none: iconFormat = .none
            case .iconCalendar: iconFormat = .calendar
            case .appIcon: iconFormat = .appicon
            case .msTeamsIcon, .noOnlineSession: iconFormat = .eventtype
            }
        }
    }

    public init(
        hasSelectedCalendars: Bool = true,
        titleFormat: EventTitleFormat = .show,
        timeFormat: EventTimeFormat = .show,
        iconFormat: StatusBarIconFormat = .none,
        titleLength: Int = 55,
        farEventEnabled: Bool = false,
        farEventThresholdMinutes: Int = 60,
        pendingAppearance: PendingEventsAppereance = .show,
        tentativeAppearance: TentativeEventsAppereance = .show,
        genericTitle: String = "Meeting",
        noTitle: String = "No title",
        nowLeftFormat: String = "now (%@ left)",
        inFormat: String = "in %@",
        locale: Locale = Locale.current,
        unavailableIconNames: Set<String> = []
    ) {
        self.hasSelectedCalendars = hasSelectedCalendars
        self.titleFormat = titleFormat
        self.timeFormat = timeFormat
        self.iconFormat = iconFormat
        self.titleLength = titleLength
        self.farEventEnabled = farEventEnabled
        self.farEventThresholdMinutes = farEventThresholdMinutes
        self.pendingAppearance = pendingAppearance
        self.tentativeAppearance = tentativeAppearance
        self.genericTitle = genericTitle
        self.noTitle = noTitle
        self.nowLeftFormat = nowLeftFormat
        self.inFormat = inFormat
        self.locale = locale
        self.unavailableIconNames = unavailableIconNames
    }
}

public enum StatusBarTitlePolicy {
    /// Exact FR-039 prefix budget, including the nonpositive-limit behavior.
    public static func shorten(_ title: String, limit: Int) -> String {
        guard limit > 0 else { return "..." }
        guard title.count > limit else { return title }
        let prefix = String(title.prefix(max(0, limit - 1)))
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    public static func title(
        _ title: String?,
        format: EventTitleFormat,
        limit: Int,
        generic: String = "Meeting",
        noTitle: String = "No title"
    ) -> String {
        switch format {
        case .generic:
            return generic
        case .dot:
            return "•"
        case .none:
            return ""
        case .show:
            guard let title else { return noTitle }
            if title.isEmpty { return "" }
            let shortened = shorten(title, limit: limit)
            let replaced = shortened
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            return replaced.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

public enum StatusBarPresentationPolicy {
    public static func presentation(
        nextEvent: EventModel?,
        settings: StatusBarPresenterSettings,
        now: Date,
        calendar: Calendar
    ) -> StatusBarPresentation {
        if !settings.hasSelectedCalendars {
            return nonEvent(.idle, icon: .appIcon)
        }
        guard let event = nextEvent else {
            let icon: StatusBarIcon = settings.iconFormat == .appicon ? .appIcon : .calendarCheckmark
            return nonEvent(.noUpcoming, icon: icon)
        }

        let threshold = Double(settings.farEventThresholdMinutes * 60)
        if settings.farEventEnabled && event.startDate.timeIntervalSince(now) >= threshold {
            let icon: StatusBarIcon = settings.iconFormat == .appicon ? .appIcon : .calendar
            return nonEvent(.afterThreshold, icon: icon)
        }

        let title = StatusBarTitlePolicy.title(
            event.title,
            format: settings.titleFormat,
            limit: settings.titleLength,
            generic: settings.genericTitle,
            noTitle: settings.noTitle
        )
        let stacked = settings.timeFormat == .show_under_title && settings.titleFormat != .none
        let timeLayout: StatusBarTimeLayout
        switch settings.timeFormat {
        case .hide:
            timeLayout = .hidden
        case .show:
            timeLayout = .inline
        case .show_under_title:
            timeLayout = stacked ? .stacked : .hidden
        }
        let time = timeLayout == .hidden ? "" : countdown(
            for: event,
            now: now,
            calendar: calendar,
            locale: settings.locale,
            nowLeftFormat: settings.nowLeftFormat,
            inFormat: settings.inFormat
        )
        let titleLayout: StatusBarTitleLayout = stacked ? .stacked : .inline
        let icon = eventIcon(for: event, settings: settings, visibleTitle: !title.isEmpty)
        let participation = participationStyle(for: event, settings: settings, stacked: stacked)
        return StatusBarPresentation(
            mode: .nextEvent,
            title: title,
            time: time,
            tooltip: event.title ?? settings.noTitle,
            icon: icon,
            titleLayout: titleLayout,
            timeLayout: timeLayout,
            participationStyle: participation
        )
    }

    public static func countdown(
        for event: EventModel,
        now: Date,
        calendar: Calendar,
        locale: Locale,
        nowLeftFormat: String = "now (%@ left)",
        inFormat: String = "in %@"
    ) -> String {
        let active = event.startDate <= now && event.endDate > now
        let target = active ? event.endDate : event.startDate
        let from = now.addingTimeInterval(-60)
        let formatted = formatDuration(from: from, to: target, calendar: calendar)
        return active
            ? String(format: nowLeftFormat, locale: locale, formatted)
            : String(format: inFormat, locale: locale, formatted)
    }

    /// Menu countdown uses `now` itself and is omitted for current/all-day events.
    public static func menuCountdown(
        for event: EventModel,
        now: Date,
        calendar: Calendar,
        locale: Locale = Locale.current,
        inFormat: String = "in %@"
    ) -> String? {
        let active = event.startDate <= now && event.endDate > now
        guard !event.isAllDay, !active else { return nil }
        let formatted = formatDuration(from: now, to: event.startDate, calendar: calendar)
        return String(format: inFormat, locale: locale, formatted)
    }

    private static func formatDuration(
        from: Date,
        to: Date,
        calendar: Calendar
    ) -> String {
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.includesApproximationPhrase = false
        return formatter.string(from: from, to: to) ?? "0 min"
    }

    private static func nonEvent(
        _ mode: StatusBarPresentationMode,
        icon: StatusBarIcon
    ) -> StatusBarPresentation {
        StatusBarPresentation(mode: mode, icon: icon)
    }

    private static func eventIcon(
        for event: EventModel,
        settings: StatusBarPresenterSettings,
        visibleTitle: Bool
    ) -> StatusBarIcon {
        switch settings.iconFormat {
        case .none:
            return .none
        case .appicon:
            return .appIcon
        case .calendar:
            return .calendar
        case .eventtype:
            guard let service = event.meetingLink?.service,
                  let descriptor = MeetingProviderCatalog.provider(for: service) else {
                return .appIcon
            }
            let name = descriptor.iconName
            if settings.unavailableIconNames.contains(name)
                || (name == "no_online_session" && !visibleTitle) {
                return .appIcon
            }
            return .service(name)
        }
    }

    private static func participationStyle(
        for event: EventModel,
        settings: StatusBarPresenterSettings,
        stacked: Bool
    ) -> StatusBarParticipationStyle {
        if event.participationStatus == .pending {
            if settings.pendingAppearance == .show_underlined { return .underlined }
            if settings.pendingAppearance == .show_inactive && stacked { return .inactive }
        }
        if event.participationStatus == .tentative {
            if settings.tentativeAppearance == .show_underlined { return .underlined }
            if settings.tentativeAppearance == .show_inactive && stacked { return .inactive }
        }
        return .normal
    }
}
