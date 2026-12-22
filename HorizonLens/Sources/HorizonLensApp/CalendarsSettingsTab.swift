import SwiftUI
import HorizonLensCore
import HorizonLensProviders

@MainActor
struct CalendarsSettingsTab: View {
    @ObservedObject var app: AppController
    @State private var provider: EventStoreProvider = .macOSEventKit
    @State private var committedProvider: EventStoreProvider = .macOSEventKit
    @State private var actionMessage = ""
    @State private var isChangingProvider = false

    var body: some View {
        Group {
            Section(header: Text("Calendar Source")) {
                Picker("Provider", selection: Binding(
                    get: { provider },
                    set: { value in
                        provider = value
                        changeProvider(to: value)
                    }
                )) {
                    ForEach(EventStoreProvider.allCases, id: \.self) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .disabled(isChangingProvider)
                if !app.isCalendarProviderAvailable(.googleCalendar) {
                    Text("Google Calendar is unavailable because its client ID is not configured.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(app.providerHealth.authRequired ? "Authorization required" : "Connected source: \(connectedProviderName)")
                Text("Last successful refresh: \(lastSuccess)")
                VStack(spacing: 8) {
                    HStack {
                        Button("Refresh") { Task { await app.refresh() } }
                        Button("Reconnect") { Task { await app.connectCalendar() } }
                    }
                    HStack {
                        Button("Open Calendar Settings") { openCalendarSettings() }
                        if app.isCalendarProviderAvailable(.googleCalendar) {
                            Button("Change Google Account") { Task { await app.changeGoogleAccount() } }
                        }
                    }
                }
                if !actionMessage.isEmpty { Text(actionMessage).foregroundStyle(.red) }
            }
            ForEach(sources, id: \.self) { source in
                Section(header: Text(sourceName(source))) {
                    ForEach(calendars(for: source), id: \.id) { calendar in
                        Toggle(isOn: selectionBinding(for: calendar)) {
                            HStack {
                                Circle()
                                    .fill(Color(
                                        red: calendar.color.red,
                                        green: calendar.color.green,
                                        blue: calendar.color.blue,
                                        opacity: calendar.color.alpha
                                    ))
                                    .frame(width: 10, height: 10)
                                Text(calendar.title)
                            }
                        }
                    }
                }
            }
            if !missingIDs.isEmpty {
                Section(header: Text("Missing calendars")) {
                    ForEach(missingIDs, id: \.self) { id in
                        HStack {
                            Text("Missing calendar")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Remove") {
                                Task { await app.setCalendarSelected(id, selected: false) }
                            }
                        }
                    }
                }
            }
        }
        .task {
            let current = app.settings.value(for: .eventStoreProvider)
            provider = current
            committedProvider = current
        }
    }

    private func changeProvider(to value: EventStoreProvider) {
        let previous = committedProvider
        actionMessage = ""
        isChangingProvider = true
        Task {
            let result = await app.changeCalendarProvider(value)
            isChangingProvider = false
            switch result {
            case .success:
                committedProvider = value
                provider = value
            case .failure(let message):
                provider = previous
                actionMessage = message
            case .cancelled:
                provider = previous
                actionMessage = "Calendar source change was cancelled."
            }
        }
    }

    private var connectedProviderName: String {
        app.calendarCoordinator.activeProvider?.displayName ?? committedProvider.displayName
    }

    private var sources: [String] {
        Dictionary(grouping: app.calendars, by: \.source).keys.sorted()
    }

    private func sourceName(_ source: String) -> String {
        source.lowercased() == "unknown" ? "Calendar" : source
    }

    private func calendars(for source: String) -> [CalendarModel] {
        app.calendars.filter { $0.source == source }.sorted { $0.title < $1.title }
    }

    private var missingIDs: [String] {
        let live = Set(app.calendars.map(\.id))
        return app.selectedCalendarIDs.filter { !live.contains($0) }
    }

    private func selectionBinding(for calendar: CalendarModel) -> Binding<Bool> {
        Binding(
            get: { app.selectedCalendarIDs.contains(calendar.id) },
            set: { selected in
                Task { await app.setCalendarSelected(calendar.id, selected: selected) }
            }
        )
    }

    private var lastSuccess: String {
        guard let date = app.providerHealth.lastSuccessfulRefresh else { return "Never" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
