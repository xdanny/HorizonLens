import SwiftUI
import HorizonLensCore
import HorizonLensServices

@MainActor
struct AdvancedSettingsTab: View {
    @ObservedObject var app: AppController
    @State private var eventStartSource = ""
    @State private var joinSource = ""
    @State private var eventStartError = ""
    @State private var joinError = ""

    var body: some View {
        Group {
            Section(header: Text("AppleScripts")) {
                Text("Scripts run only from the user Application Scripts directory. Saving is atomic and settings are committed after a successful write.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Run event-start script", isOn: settingsBinding(app, .runEventStartScript))
                Picker("Event-start timing", selection: settingsBinding(app, .eventStartScriptTime)) {
                    ForEach(TimeBeforeEvent.allCases, id: \.self) { timing in
                        Text(timing.displayName).tag(timing)
                    }
                }
                TextEditor(text: $eventStartSource)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 130)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.16), lineWidth: 1))
                    .padding(2)
                Button("Save eventStartScript.scpt") { saveEventStart() }
                if !eventStartError.isEmpty { Text(eventStartError).foregroundStyle(.red) }
                Toggle("Run join-event script", isOn: settingsBinding(app, .runJoinEventScript))
                TextEditor(text: $joinSource)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 130)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.16), lineWidth: 1))
                    .padding(2)
                Button("Save joinEventScript.scpt") { saveJoin() }
                if !joinError.isEmpty { Text(joinError).foregroundStyle(.red) }
                Button("Test on Next Event") { Task { await app.testNextEventScript() } }
            }
            Section(header: Text("Event-title Filter Regexes")) {
                RegexManagerEditor(app: app, kind: .titleFilters)
            }
            Section(header: Text("Custom Meeting Regexes & Link Tester")) {
                RegexManagerEditor(app: app, kind: .customMeetings)
            }
        }
        .task {
            eventStartSource = app.settings.value(for: .eventStartScript)
            joinSource = app.settings.value(for: .joinEventScript)
        }
    }

    private func saveEventStart() {
        Task {
            do {
                _ = try await ScriptFileSaver().saveEventStartScript(source: eventStartSource, store: app.settings)
                eventStartError = ""
            } catch {
                eventStartError = error.localizedDescription
            }
        }
    }

    private func saveJoin() {
        Task {
            do {
                _ = try await ScriptFileSaver().saveJoinScript(source: joinSource, store: app.settings)
                joinError = ""
            } catch {
                joinError = error.localizedDescription
            }
        }
    }
}

@MainActor
private struct RegexManagerEditor: View {
    enum Kind {
        case titleFilters
        case customMeetings
    }

    let app: AppController
    let kind: Kind
    @State private var patterns: [String] = []
    @State private var newPattern = ""
    @State private var editingIndex: Int?
    @State private var errorMessage = ""
    @State private var testText = ""

    private var manager: RegexPatternManager {
        RegexPatternManager(
            store: app.settings,
            key: kind == .titleFilters ? .filterEventRegexes : .customRegexes
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(patterns.enumerated()), id: \.offset) { index, pattern in
                HStack {
                    Text(pattern).font(.system(.body, design: .monospaced))
                    Spacer()
                    Button("Edit") {
                        editingIndex = index
                        newPattern = pattern
                        errorMessage = ""
                    }
                    Button("Delete") {
                        manager.delete(at: index)
                        load()
                    }
                }
            }
            TextField("Regular expression", text: $newPattern)
            HStack {
                Button(editingIndex == nil ? "Add Pattern" : "Save Pattern") { save() }
                if editingIndex != nil { Button("Cancel") { cancel() } }
            }
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.red) }
            if kind == .customMeetings {
                Divider()
                Text("Live URL / notes link detection").font(.headline)
                TextField("Paste a URL or notes", text: $testText)
                ForEach(detectedCandidates, id: \.url) { candidate in
                    Text(candidate.url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task { load() }
    }

    private var detectedCandidates: [MeetingLinkCandidate] {
        MeetingLinkDetector.allCandidates(notes: testText, customRegexes: patterns)
    }

    private func load() {
        patterns = manager.patterns
        if kind == .customMeetings { app.opener.customRegexes = patterns }
    }

    private func save() {
        do {
            if let index = editingIndex {
                try manager.replace(at: index, with: newPattern)
            } else {
                try manager.add(newPattern)
            }
            cancel()
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func cancel() {
        editingIndex = nil
        newPattern = ""
        errorMessage = ""
    }
}
