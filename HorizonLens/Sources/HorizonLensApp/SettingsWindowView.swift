import AppKit
import SwiftUI
import HorizonLensCore

public enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case calendars = "Calendars"
    case meetingOpening = "Meeting Opening"
    case menuBar = "Menu Bar & Island"
    case notifications = "Notifications"
    case advanced = "Advanced"

    public var id: String { rawValue }

    public var group: String {
        switch self {
        case .general, .calendars: return "Setup"
        case .meetingOpening, .menuBar, .notifications: return "Experience"
        case .advanced: return "Advanced"
        }
    }

    public static var setup: [SettingsTab] { [.general, .calendars] }
    public static var experience: [SettingsTab] { [.meetingOpening, .menuBar, .notifications] }
    public static var advancedGroup: [SettingsTab] { [.advanced] }

    public var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .calendars: return "calendar"
        case .meetingOpening: return "arrow.up.right.square"
        case .menuBar: return "menubar.rectangle"
        case .notifications: return "bell"
        case .advanced: return "slider.horizontal.3"
        }
    }
}

public struct SettingsWindowSpec: Equatable, Sendable {
    public static let initialSize = NSSize(width: 680, height: 480)
    public static let navigationSplitMinimumSize = NSSize(width: 620, height: 420)
    public static let legacyMinimumSize = NSSize(width: 620, height: 420)
    public static let sidebarWidth: CGFloat = 184

    public static func minimumSize(navigationSplitAvailable: Bool) -> NSSize {
        navigationSplitAvailable ? navigationSplitMinimumSize : legacyMinimumSize
    }

    public static func clampedSidebarWidth(_ proposedWidth: CGFloat) -> CGFloat {
        min(210, max(174, proposedWidth))
    }
}

@MainActor
struct SettingsWindowView: View {
    @ObservedObject var app: AppController
    @ObservedObject var hotkeys: GlobalHotkeyManager
    let localization: LocalizationService
    @State private var selection: SettingsTab = .general

    var body: some View {
        if #available(macOS 26.0, *) {
            // Tahoe supplies the floating glass sidebar and toolbar chrome natively.
            navigationContent
        } else {
            navigationContent.background(Color(NSColor.windowBackgroundColor))
        }
    }

    @ViewBuilder
    private var navigationContent: some View {
        if #available(macOS 13.0, *) {
            NavigationSplitView {
                sidebar
            } detail: {
                detailContent
            }
            .navigationSplitViewStyle(.automatic)
            .navigationSplitViewColumnWidth(min: 174, ideal: SettingsWindowSpec.sidebarWidth, max: 210)
            .frame(minWidth: 620, minHeight: 420)
        } else {
            legacyContent
        }
    }

    @available(macOS 13.0, *)
    private var sidebar: some View {
        List(selection: $selection) {
            sidebarSection("settings.setup", fallback: "Setup", SettingsTab.setup)
            sidebarSection("settings.experience", fallback: "Experience", SettingsTab.experience)
            sidebarSection("settings.advanced", fallback: "Advanced", SettingsTab.advancedGroup)
        }
        .navigationTitle("HorizonLens")
    }

    @ViewBuilder
    private func sidebarSection(_ key: String, fallback: String, _ tabs: [SettingsTab]) -> some View {
        Section(header: Text(localization.localizedString(forKey: key, fallback: fallback))) {
            ForEach(tabs, id: \.self) { tab in
                Label(
                    localization.localizedString(forKey: tab.localizationKey),
                    systemImage: tab.symbolName
                )
                .tag(tab)
            }
        }
    }

    private var legacyContent: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Button(action: { selection = tab }) {
                        HStack {
                            Label(
                                localization.localizedString(forKey: tab.localizationKey),
                                systemImage: tab.symbolName
                            )
                            Spacer()
                            if selection == tab { Image(systemName: "checkmark") }
                        }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding()
            .frame(width: SettingsWindowSpec.sidebarWidth, alignment: .topLeading)
            .background(Color(NSColor.windowBackgroundColor))
            detailContent
        }
        .frame(minWidth: 620, minHeight: 420)
    }

    @ViewBuilder
    private var detailContent: some View {
        if #available(macOS 13.0, *) {
            modernDetailContent
        } else {
            legacyDetailContent
        }
    }

    @available(macOS 13.0, *)
    private var modernDetailContent: some View {
        Form {
            detailFields
        }
        .formStyle(.grouped)
        .navigationTitle(localization.localizedString(forKey: selection.localizationKey))
        .scrollContentBackground(.hidden)
    }

    private var legacyDetailContent: some View {
        ScrollView {
            Form {
                detailFields
            }
            .padding()
        }
    }

    @ViewBuilder
    private var detailFields: some View {
        switch selection {
        case .general:
            GeneralSettingsTab(app: app, hotkeys: hotkeys, localization: localization)
        case .calendars:
            CalendarsSettingsTab(app: app)
        case .meetingOpening:
            MeetingOpeningSettingsTab(app: app)
        case .menuBar:
            MenuBarSettingsTab(app: app)
        case .notifications:
            NotificationsSettingsTab(app: app)
        case .advanced:
            AdvancedSettingsTab(app: app)
        }
    }
}

private extension SettingsTab {
    var localizationKey: String {
        switch self {
        case .general: return "settings.general"
        case .calendars: return "settings.calendars"
        case .meetingOpening: return "settings.meetingOpening"
        case .menuBar: return "settings.menuBar"
        case .notifications: return "settings.notifications"
        case .advanced: return "settings.advanced"
        }
    }
}
