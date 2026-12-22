import SwiftUI
import HorizonLensCore

@MainActor
struct MenuBarSettingsTab: View {
    @ObservedObject var app: AppController

    var body: some View {
        Group {
            Section(header: Text("Live Island preview")) {
                MiniRestingPillPreview(app: app)
            }
            Section(header: Text("Horizon Lens Island")) {
                Toggle("Show Horizon Lens Island", isOn: settingsBinding(app, .islandEnabled))
                Picker("Anchor screen", selection: settingsBinding(app, .islandAnchorScreenMode)) {
                    ForEach(IslandAnchorScreenMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Toggle("Fuse resting notch with bezel", isOn: settingsBinding(app, .useMatteBlackRestingNotch))
                Toggle("Hide notch wings when clear", isOn: settingsBinding(app, .hideRestingNotchWhenIdle))
                Toggle("Show floating pill on external displays", isOn: settingsBinding(app, .showFloatingPillOnNotchlessDisplays))
                Toggle("Expand Island on hover", isOn: settingsBinding(app, .islandHoverToExpand))
                Picker("Hover delay", selection: settingsBinding(app, .islandHoverDelayMs)) {
                    ForEach([100, 180, 300, 500], id: \.self) { delay in
                        Text("\(delay) ms").tag(delay)
                    }
                }
                Toggle("Hide Island in full screen", isOn: settingsBinding(app, .hideIslandInFullScreen))
            }
            Section(header: Text("Status Bar")) {
                Toggle("Show meeting text in menu bar while Island is active", isOn: settingsBinding(app, .showStatusBarTextWithIsland))
                Picker("Icon", selection: settingsBinding(app, .eventTitleIconFormat)) {
                    ForEach(EventTitleIconFormat.allCases, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                Picker("Title", selection: settingsBinding(app, .eventTitleFormat)) {
                    ForEach(EventTitleFormat.allCases, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                Stepper("Title length: \(app.settings.value(for: .statusbarEventTitleLength))", value: settingsBinding(app, .statusbarEventTitleLength), in: 5...55, step: 5)
                Picker("Time", selection: settingsBinding(app, .eventTimeFormat)) {
                    ForEach(EventTimeFormat.allCases, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                Toggle("Hide far-away events", isOn: settingsBinding(app, .showEventMaxTimeUntilEventEnabled))
                Stepper("Far-event threshold: \(app.settings.value(for: .showEventMaxTimeUntilEventThreshold)) min", value: settingsBinding(app, .showEventMaxTimeUntilEventThreshold), in: 5...720, step: 5)
                Picker("Ongoing events", selection: settingsBinding(app, .ongoingEventVisibility)) {
                    ForEach(OngoingEventVisibility.allCases, id: \.self) { visibility in
                        Text(visibility.displayName).tag(visibility)
                    }
                }
            }
            Section(header: Text("Island & Menu Content")) {
                Toggle("Show live progress bar", isOn: settingsBinding(app, .showTimelineInMenu))
                Toggle("Shorten titles", isOn: settingsBinding(app, .shortenEventTitle))
                    .disabled(true)
                Stepper("Menu title length: \(app.settings.value(for: .menuEventTitleLength))", value: settingsBinding(app, .menuEventTitleLength), in: 20...100, step: 5)
                    .disabled(true)
                Toggle("Show event end time", isOn: settingsBinding(app, .showEventEndTime))
                Toggle("Meeting service icon", isOn: settingsBinding(app, .showMeetingServiceIcon))
                Toggle("Show calendar color dots", isOn: settingsBinding(app, .showEventCalendarColor))
                Toggle("Show event details", isOn: settingsBinding(app, .showEventDetails))
                    .disabled(true)
                Text("Not used in compact Island view")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section(header: Text("Event Appearance")) {
                Picker("Period", selection: settingsBinding(app, .showEventsForPeriod)) {
                    ForEach(ShowEventsForPeriod.allCases, id: \.self) { period in
                        Text(period.displayName).tag(period)
                    }
                }
                Picker("All-day events", selection: settingsBinding(app, .allDayEvents)) {
                    ForEach(AlldayEventsAppereance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                Picker("Non-all-day events", selection: settingsBinding(app, .nonAllDayEvents)) {
                    ForEach(NonAlldayEventsAppereance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                Picker("Personal events", selection: settingsBinding(app, .personalEventsAppereance)) {
                    ForEach(PastEventsAppereance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                Picker("Pending events", selection: settingsBinding(app, .showPendingEvents)) {
                    ForEach(PendingEventsAppereance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                Picker("Tentative events", selection: settingsBinding(app, .showTentativeEvents)) {
                    ForEach(TentativeEventsAppereance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                Picker("Declined events", selection: settingsBinding(app, .declinedEventsAppereance)) {
                    ForEach(DeclinedEventsAppereance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                Picker("Past events", selection: settingsBinding(app, .pastEventsAppereance)) {
                    ForEach(PastEventsAppereance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
            }
        }
    }
}

@MainActor
private struct MiniRestingPillPreview: View {
    @ObservedObject var app: AppController

    var body: some View {
        HStack(spacing: 6) {
            if app.restingStatus == .idle {
                Image(systemName: "calendar")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6.5, height: 6.5)
            }
            if let event = app.restingEvent {
                Text(app.displayTitle(for: event))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(app.restingServiceName)
                Spacer(minLength: 8)
                Text(app.restingCountdown)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(app.hasCalendarIssue ? "Setup" : "Clear")
                    .font(.system(size: 11, weight: .medium))
                Spacer(minLength: 8)
                Text("—").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 316, height: 36)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color.primary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private var statusColor: Color {
        switch app.restingStatus {
        case .live: return .green
        case .soon, .issue: return .orange
        case .upcoming: return Color.primary.opacity(0.35)
        case .idle: return .clear
        }
    }
}
