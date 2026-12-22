import SwiftUI
import HorizonLensCore

/// The only SwiftUI content hosted by the persistent Island glass surface.
/// There is deliberately no `.glassEffect()` in this file: the AppKit host owns the one glass layer.
@MainActor
struct HorizonLensIslandView: View {
    @ObservedObject var app: AppController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Namespace private var selectionNamespace

    var body: some View {
        Color.clear
            .overlay(alignment: .center) {
                Group {
                    switch app.islandState {
                    case .collapsed:
                        restingContent
                    case .expanded, .settings:
                        expandedContent
                    case .alert:
                        alertContent
                    }
                }
                .transition(.opacity)
            }
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(
                reduceMotion ? .linear(duration: 0.12) : .easeInOut(duration: 0.22),
                value: app.islandState
            )
    }

    private var restingContent: some View {
        HStack(spacing: 6) {
            Button {
                app.expandIsland(source: .explicit)
            } label: {
                restingSummary
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(restingAccessibilityLabel)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(restingAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
            if let event = app.restingEvent, event.meetingLink != nil {
                IslandTextButton(
                    title: "Join",
                    height: 24,
                    prominent: true,
                    systemImage: "play.fill",
                    tooltip: app.tooltip(for: .joinEvent, base: "Join \(app.serviceName(for: event))"),
                    action: { app.joinRestingFromUI() }
                )
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .frame(width: 316, height: 36)
    }

    private var restingSummary: some View {
        HStack(spacing: 6) {
            if app.hasCalendarIssue {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Setup")
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 8)
                Text("—")
                    .foregroundStyle(.secondary)
            } else if let event = app.restingEvent {
                RestingStatusDot(status: app.restingStatus)
                Text(app.displayTitle(for: event))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(app.restingCountdown)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Image(systemName: "calendar")
                    .font(.system(size: 12))
                    .accessibilityHidden(true)
                Text("Clear")
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 8)
                Text("—")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var restingAccessibilityLabel: String {
        if app.hasCalendarIssue { return "Horizon Lens, Setup" }
        guard let event = app.restingEvent else { return "Horizon Lens, Clear" }
        return "\(app.displayTitle(for: event)), \(app.focusStatusText(for: event))"
    }

    private var expandedContent: some View {
        VStack(spacing: 0) {
            expandedBody
                .frame(height: 108)
            Color.clear.frame(height: 5.5)
            Rectangle()
                .fill(Color.primary.opacity(contrast == .increased ? 0.22 : 0.11))
                .frame(height: 0.5)
            Color.clear.frame(height: 6)
            expandedActionLine
                .frame(height: 30)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(width: 576, height: 176)
    }

    private var expandedBody: some View {
        Group {
            if app.hasCalendarIssue || app.agendaEvents.isEmpty {
                calendarStateContent
            } else {
                HStack(spacing: 0) {
                    focusColumn
                        .frame(width: 300, alignment: .leading)
                    Rectangle()
                        .fill(Color.primary.opacity(contrast == .increased ? 0.22 : 0.12))
                        .frame(width: 0.5)
                    agendaColumn
                        .frame(width: 243.5, alignment: .leading)
                }
            }
        }
        .frame(height: 108)
    }

    private var focusColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let event = app.focusedEvent {
                HStack(spacing: 6) {
                    FocusStatusDot(event: event, app: app)
                    Text(app.focusStatusText(for: event))
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                    if app.settings.value(for: .showEventCalendarColor) {
                        Circle()
                            .fill(calendarColor(for: event.calendar.color))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                }
                Text(app.displayTitle(for: event))
                    .font(.system(size: 16.5, weight: .semibold, design: .default))
                    .tracking(-0.33)
                    .lineLimit(2)
                    .help(app.displayTitle(for: event))
                focusMetadata(for: event)
                Spacer(minLength: 0)
                if app.settings.value(for: .showTimelineInMenu) {
                    progressHairline(for: event)
                } else {
                    Color.clear.frame(height: 2.5)
                        .accessibilityHidden(true)
                }
            } else {
                Text("No meeting selected")
                    .font(.headline)
                Spacer(minLength: 0)
            }
        }
        .padding(.trailing, 14)
    }

    private func focusMetadata(for event: EventModel) -> some View {
        HStack(spacing: 4) {
            Text(app.timeRange(for: event))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            if app.settings.value(for: .showMeetingServiceIcon), let service = event.meetingLink?.service {
                Image(systemName: serviceSymbolName(service))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(app.serviceName(for: event))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            if app.providerHealth.isStale {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 4, height: 4)
                    .accessibilityHidden(true)
                Text("Cached \(app.staleAge)")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        }
    }

    private func serviceSymbolName(_ service: MeetingServiceID) -> String {
        switch service {
        case .googleMeet, .zoom, .ciscoWebex, .jitsi, .whereby, .facetime, .facetimeAudio:
            return "video.fill"
        case .microsoftTeams, .slack, .discord:
            return "person.2.fill"
        case .phone:
            return "phone.fill"
        case .other:
            return "video"
        }
    }

    private func progressHairline(for event: EventModel) -> some View {
        let progress = app.progress(for: event)
        return GeometryReader { geometry in
            Capsule()
                .fill(Color.primary.opacity(contrast == .increased ? 0.24 : 0.14))
                .frame(height: 2.5)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.78))
                        .frame(width: geometry.size.width * progress, height: 2.5)
                }
        }
        .frame(height: 2.5)
        .accessibilityLabel("Meeting progress")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }

    private var agendaColumn: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(app.agendaEvents, id: \.id) { event in
                        AgendaRowView(
                            app: app,
                            event: event,
                            timeWidth: IslandTextMetrics.localizedTimeColumnWidth(
                                timeFormat: app.settings.value(for: .timeFormat)
                            ),
                            selectionNamespace: selectionNamespace,
                            reduceMotion: reduceMotion,
                            contrast: contrast
                        )
                    }
                }
                .animation(selectionAnimation, value: app.focusedEventID)
            }
            .frame(height: 108)
            .onChange(of: app.focusedEventID) { identifier in
                guard let identifier, app.agendaEvents.contains(where: { $0.id == identifier }) else { return }
                if reduceMotion {
                    proxy.scrollTo(identifier, anchor: .center)
                } else {
                    withAnimation(selectionAnimation) {
                        proxy.scrollTo(identifier, anchor: .center)
                    }
                }
            }
        }
        .padding(.leading, 14)
    }

    private var selectionAnimation: Animation? {
        guard !reduceMotion else { return nil }
        if #available(macOS 14.0, *) {
            return .smooth(duration: 0.22)
        } else {
            return .easeInOut(duration: 0.22)
        }
    }

    private var expandedActionLine: some View {
        HStack(spacing: 6) {
            if app.hasCalendarIssue || app.agendaEvents.isEmpty {
                IslandTextButton(
                    title: app.calendarActionTitle,
                    height: 30,
                    prominent: true,
                    systemImage: app.hasCalendarIssue ? "calendar" : "arrow.clockwise",
                    action: {
                        if app.hasCalendarIssue {
                            app.connectCalendarFromUI()
                        } else {
                            app.retryFromUI()
                        }
                    }
                )
            } else {
                if app.providerHealth.isStale {
                    IslandIconButton(systemName: "arrow.clockwise", label: "Retry") {
                        app.retryFromUI()
                    }
                }
                if let event = app.focusedEvent {
                    if event.meetingLink != nil {
                        IslandTextButton(
                            title: "Join \(app.serviceName(for: event))",
                            height: 30,
                            prominent: true,
                            systemImage: "play.fill",
                            tooltip: app.tooltip(for: .joinEvent, base: "Join \(app.serviceName(for: event))"),
                            action: { app.joinFocusedFromUI() }
                        )
                        IslandIconButton(systemName: "link", label: "Copy Link") {
                            app.copyFocusedLinkFromUI()
                        }
                    }
                    IslandIconButton(systemName: "clock", label: "Snooze 5 minutes") {
                        app.snoozeFocusedFromUI()
                    }
                }
            }
            Spacer(minLength: 0)
            IslandIconButton(
                systemName: "plus",
                label: app.newMeetingActionTitle,
                tooltip: app.tooltip(for: .createMeeting, base: app.newMeetingActionTitle)
            ) {
                app.newMeetingFromUI()
            }
            IslandIconButton(systemName: "gearshape", label: "Settings") {
                app.openSettings()
            }
            IslandIconButton(systemName: "xmark", label: "Close", tooltip: "Close (Esc)") {
                app.collapseIsland()
            }
        }
    }

    private var calendarStateContent: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: app.hasCalendarIssue ? "calendar.badge.exclamationmark" : "moon.zzz")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Horizon Lens")
                    .font(.system(size: 14, weight: .semibold))
                Text(app.calendarMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private var alertContent: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.alertKind == .end ? "Meeting ending" : "Incoming meeting")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let event = app.alertEvent {
                        Text(app.displayTitle(for: event))
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                            .help(app.displayTitle(for: event))
                    } else {
                        Text("Meeting")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
                Spacer(minLength: 0)
                Text(app.alertCountdown)
                    .font(.system(size: 24, weight: .semibold, design: .default))
                    .monospacedDigit()
                    .tracking(-0.6)
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                if app.alertKind != .end, let event = app.alertEvent, event.meetingLink != nil {
                    IslandTextButton(
                        title: "Join \(app.serviceName(for: event))",
                        height: 30,
                        prominent: true,
                        systemImage: "play.fill",
                        tooltip: app.tooltip(for: .joinEvent, base: "Join \(app.serviceName(for: event))"),
                        action: { app.joinAlertFromUI() }
                    )
                }
                IslandTextButton(title: "Snooze 5m", height: 30, action: {
                    app.snoozeAlertFromUI()
                })
                IslandTextButton(title: "Dismiss", height: 30, action: {
                    app.dismissAlertFromUI()
                })
                Spacer(minLength: 0)
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(width: 436, height: 108)
        .overlay(alignment: .bottom) {
            if let event = app.alertEvent {
                GeometryReader { geometry in
                    Capsule()
                        .fill(Color.primary.opacity(contrast == .increased ? 0.24 : 0.14))
                        .frame(height: 2)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(app.isAlertInFinal30Seconds(for: event) ? Color.orange : Color.accentColor)
                                .frame(width: geometry.size.width * app.alertProgress(for: event), height: 2)
                        }
                }
                .frame(height: 2)
                .padding(.horizontal, 26)
                .padding(.bottom, 4)
                .accessibilityLabel("Meeting countdown")
                .accessibilityValue(app.alertCountdown)
            }
        }
    }
}

@MainActor
private struct RestingStatusDot: View {
    let status: RestingStatus

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6.5, height: 6.5)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch status {
        case .live: return .green
        case .soon, .issue: return .orange
        case .upcoming: return Color.primary.opacity(0.35)
        case .idle: return .clear
        }
    }
}

@MainActor
private struct FocusStatusDot: View {
    let event: EventModel
    let app: AppController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private var active: Bool { event.startDate <= app.now && event.endDate > app.now }
    private var soon: Bool { !active && event.startDate.timeIntervalSince(app.now) <= 300 }
    private var shouldPulse: Bool { !reduceMotion && (active || event.startDate.timeIntervalSince(app.now) <= 120) }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6.5, height: 6.5)
            .opacity(pulse ? 0.45 : 1)
            .animation(shouldPulse ? .easeInOut(duration: 2.4).repeatForever(autoreverses: true) : .default, value: pulse)
            .accessibilityHidden(true)
            .task(id: shouldPulse) {
                pulse = shouldPulse
            }
    }

    private var color: Color {
        if active { return .green }
        if soon { return .orange }
        return Color.primary.opacity(0.35)
    }
}

@MainActor
private struct AgendaRowView: View {
    @ObservedObject var app: AppController
    let event: EventModel
    let timeWidth: CGFloat
    let selectionNamespace: Namespace.ID
    let reduceMotion: Bool
    let contrast: ColorSchemeContrast
    @State private var hovered = false

    private var selected: Bool { app.focusedEvent?.id == event.id }

    var body: some View {
        Button(action: activate) {
            HStack(spacing: 6) {
                if app.settings.value(for: .showEventCalendarColor) {
                    Circle()
                        .fill(calendarColor(for: event.calendar.color))
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
                Text(app.shortTime(for: event.startDate))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: timeWidth, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(app.displayTitle(for: event))
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)
                Spacer(minLength: 4)
                Text(app.rowCountdown(for: event))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 27)
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .background {
            let capsule = RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(
                    selected ? (contrast == .increased ? 0.18 : 0.11) : (hovered ? 0.06 : 0)
                ))
            if selected && !reduceMotion {
                capsule.matchedGeometryEffect(id: "agendaSelection", in: selectionNamespace)
            } else {
                capsule
            }
        }
        .onHover { hovered = $0 }
        .help(app.displayTitle(for: event))
        .accessibilityLabel("\(app.displayTitle(for: event)), \(app.shortTime(for: event.startDate)), \(app.rowCountdown(for: event))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Focus meeting. Double-click to join.")
        .accessibilityAction(named: "Join meeting") {
            app.activateAgendaEventFromAccessibility(event)
        }
    }

    private func activate() {
        app.activateAgendaEvent(event)
    }
}

struct IslandPressButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
    }
}

@MainActor
struct IslandIconButton: View {
    let systemName: String
    let label: String
    var tooltip: String? = nil
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressButtonStyle(reduceMotion: reduceMotion))
        .background(
            Color.primary.opacity(secondaryOpacity),
            in: .circle
        )
        .contentShape(Circle())
        .foregroundStyle(.primary)
        .help(tooltip ?? label)
        .accessibilityLabel(label)
        .onHover { hovered = $0 }
    }

    private var secondaryOpacity: Double {
        if contrast == .increased {
            return hovered ? 0.24 : 0.14
        }
        return hovered ? 0.16 : 0.08
    }
}

@MainActor
struct IslandTextButton: View {
    let title: String
    let height: CGFloat
    var prominent = false
    var systemImage: String? = nil
    var tooltip: String? = nil
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 9))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: height == 24 ? 11 : 12, weight: .semibold))
                    .lineLimit(1)
            }
            .frame(height: height)
            .padding(.horizontal, height == 24 ? 9 : 12)
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressButtonStyle(reduceMotion: reduceMotion))
        .background(
            prominent ? Color.accentColor : Color.primary.opacity(secondaryOpacity),
            in: .capsule
        )
        .contentShape(Capsule())
        .foregroundStyle(prominent ? Color.white : Color.primary)
        .help(tooltip ?? title)
        .accessibilityLabel(title)
        .onHover { hovered = $0 }
    }

    private var secondaryOpacity: Double {
        if contrast == .increased {
            return hovered ? 0.24 : 0.14
        }
        return hovered ? 0.16 : 0.08
    }
}

private func calendarColor(for color: CalendarColor) -> Color {
    Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
}

extension AppController {
    func shortTime(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = settings.value(for: .timeFormat) == .twelveHour ? "h:mm a" : "HH:mm"
        return formatter.string(from: date)
    }

    func timeRange(for event: EventModel) -> String {
        if event.isAllDay { return "All day" }
        let start = shortTime(for: event.startDate)
        guard settings.value(for: .showEventEndTime) else { return start }
        return "\(start)–\(shortTime(for: event.endDate))"
    }

    func rowCountdown(for event: EventModel) -> String {
        if event.startDate <= now && event.endDate > now { return "now" }
        guard event.endDate > now else { return "—" }
        return StatusBarPresentationPolicy.menuCountdown(
            for: event,
            now: now,
            calendar: .current
        ) ?? "—"
    }
}
