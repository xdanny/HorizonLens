import AppKit
import SwiftUI
import HorizonLensCore

@MainActor
final class StatusBarController: NSObject {
    static let stackedHeight: CGFloat = 22
    static let iconOnlyWidth: CGFloat = 28
    static let minimumWidth: CGFloat = 60
    static let maximumWidth: CGFloat = 150

    let statusItem: NSStatusItem
    var stackedHost: StatusBarStackedHostView?
    private var stackedWidthConstraint: NSLayoutConstraint?
    var contextMenu: NSMenu?
    /// Tests and embedders can observe menu presentation without popping a real menu.
    var contextMenuPresentationHandler: ((NSMenu, NSStatusItem) -> Void)?
    /// Tests can intercept the New Meeting quick-chooser menu without popping UI.
    var newMeetingMenuPresentationHandler: ((NSMenu) -> Void)?
    /// True when the active display has no visible resting notch or floating pill,
    /// so the menu bar item should display the upcoming meeting summary directly.
    var isRestingSurfaceSuppressed: (() -> Bool)?

    var statusButtonScreenRect: CGRect {
        guard let button = statusItem.button,
              let window = button.window,
              window.isVisible else { return .zero }
        let inWindow = button.convert(button.bounds, to: nil)
        return window.convertToScreen(inWindow)
    }

    private let app: AppController
    private var newMeetingMenuItem: NSMenuItem?
    private var demoMenuItem: NSMenuItem?
    private var started = false

    init(app: AppController) {
        self.app = app
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        guard let button = statusItem.button else { return }
        button.title = ""
        button.toolTip = "HorizonLens — Option-click to join next"
        button.target = self
        button.action = #selector(statusItemAction(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp, .otherMouseUp])
        button.isBordered = false
    }

    func start() {
        guard !started else { return }
        started = true
        app.addChangeObserver(self) { [weak self] in
            self?.render()
        }
        app.openMenuHandler = { [weak self] in
            self?.showOpenMenu()
        }
        app.chooseNewMeetingServiceHandler = { [weak self] in
            self?.showNewMeetingServicePicker()
        }
        buildContextMenu()
        render()
    }

    func stop() {
        started = false
        app.removeChangeObserver(self)
        app.openMenuHandler = nil
        app.chooseNewMeetingServiceHandler = nil
        stackedHost?.removeFromSuperview()
        stackedHost = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    func render() {
        guard started, let button = statusItem.button else { return }
        let presentation = app.statusPresentation
        let stacked = presentation.titleLayout == .stacked

        // The status-item button remains the only hit target in both layouts. In
        // particular, never clear target/action while installing a stacked subview.
        button.target = self
        button.action = #selector(statusItemAction(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp, .otherMouseUp])
        button.title = ""
        button.attributedTitle = NSAttributedString(string: "")
        button.image = nil
        button.alternateTitle = ""
        button.alternateImage = nil
        button.toolTip = ""
        button.setAccessibilityLabel(nil)
        button.setAccessibilityValue(nil)

        let icon = statusImage(for: presentation.icon, visibleTitle: !presentation.title.isEmpty)
        let restingSurfaceHidden = isRestingSurfaceSuppressed?() ?? false
        let suppressTextForIsland = app.settings.value(for: .islandEnabled)
            && !restingSurfaceHidden
            && !app.settings.value(for: .showStatusBarTextWithIsland)
        let iconOnly = suppressTextForIsland || (presentation.title.isEmpty && presentation.time.isEmpty)
        let width: CGFloat = iconOnly
            ? Self.iconOnlyWidth
            : Self.intrinsicWidth(
                title: presentation.title,
                time: presentation.time,
                stacked: stacked,
                hasIcon: icon != nil
            )
        statusItem.length = width
        let contentWidth = max(1, width - 8)
        if !stacked || iconOnly {
            stackedHost?.removeFromSuperview()
            stackedHost = nil
            stackedWidthConstraint = nil
        }

        let fullAccessibilityText = [presentation.title, presentation.time]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        let accessibilityText = fullAccessibilityText.isEmpty ? "HorizonLens, no upcoming meetings" : fullAccessibilityText
        button.setAccessibilityLabel(accessibilityText)
        button.setAccessibilityValue(accessibilityText)
        button.setValue([
            NSAccessibilityCustomAction(
                name: "Show Menu",
                target: self,
                selector: #selector(showMenuAccessibilityAction(_:))
            )
        ], forKey: "accessibilityCustomActions")

        if iconOnly {
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.image = icon ?? fallbackImage()
            button.imagePosition = .imageOnly
        } else if stacked {
            let hostedView = StatusBarStackedView(presentation: presentation, width: contentWidth)
            if let host = stackedHost {
                stackedWidthConstraint?.constant = contentWidth
                host.setRootView(hostedView)
            } else {
                let host = StatusBarStackedHostView(
                    frame: NSRect(x: 0, y: 0, width: contentWidth, height: Self.stackedHeight)
                )
                host.translatesAutoresizingMaskIntoConstraints = false
                host.setAccessibilityHidden(true)
                host.setRootView(hostedView)
                button.addSubview(host)
                stackedHost = host
                let widthConstraint = host.widthAnchor.constraint(equalToConstant: contentWidth)
                stackedWidthConstraint = widthConstraint
                NSLayoutConstraint.activate([
                    host.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 4),
                    host.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                    widthConstraint,
                    host.heightAnchor.constraint(equalToConstant: Self.stackedHeight)
                ])
            }
        } else {
            var pieces: [String] = []
            if !presentation.title.isEmpty { pieces.append(presentation.title) }
            if !presentation.time.isEmpty { pieces.append(presentation.time) }
            button.attributedTitle = Self.attributedTitle(pieces.joined(separator: " · "))
            button.image = icon
            button.imagePosition = icon == nil ? .noImage : .imageLeading
        }
        button.toolTip = Self.tooltip(for: presentation)
        newMeetingMenuItem?.title = app.newMeetingActionTitle
        demoMenuItem?.title = app.demoMode ? "Demo Mode: On" : "Demo Mode: Off"
    }

    @objc func statusItemAction(_ sender: Any) {
        handleStatusItemAction(event: NSApp.currentEvent)
    }

    /// Entry point kept separate from AppKit's current-event lookup so the complete
    /// gesture map can be regression-tested without synthesizing a running menu bar.
    func handleStatusItemAction(event: NSEvent?) {
        guard let event else {
            showOpenMenu()
            return
        }
        let flags = event.modifierFlags
        if event.type == .rightMouseUp || event.type == .rightMouseDown || flags.contains(.control) {
            showContextMenu()
            return
        }
        if event.type == .otherMouseUp {
            showContextMenu()
            return
        }
        if flags.contains(.option) {
            joinNext()
            return
        }
        if event.type == .leftMouseUp || event.type == .leftMouseDown {
            if app.settings.value(for: .islandEnabled) { toggleIsland() }
            else { showContextMenu() }
            return
        }
        showOpenMenu()
    }

    @objc private func showMenuAccessibilityAction(_ sender: NSAccessibilityCustomAction) {
        showOpenMenu()
    }

    /// Open Menu hotkey and the accessibility custom action share the status-item
    /// policy: Island when enabled, context menu when disabled.
    func showOpenMenu() {
        if app.settings.value(for: .islandEnabled) { toggleIsland() }
        else { showContextMenu() }
    }

    func toggleIsland() {
        if !app.settings.value(for: .islandEnabled) {
            app.settings.set(true, for: .islandEnabled)
            app.expandIsland(source: .explicit)
            app.redraw()
        } else {
            app.toggleIsland()
        }
    }

    func joinNext() {
        app.joinNextFromUI()
    }

    func showContextMenu() {
        if contextMenu == nil { buildContextMenu() }
        guard let contextMenu else { return }
        if let contextMenuPresentationHandler {
            contextMenuPresentationHandler(contextMenu, statusItem)
            return
        }
        guard let button = statusItem.button else { return }
        let buttonFrame = button.convert(button.bounds, to: nil)
        let screenFrame = button.window?.convertToScreen(buttonFrame) ?? buttonFrame
        var location = NSEvent.mouseLocation
        location.x = screenFrame.midX
        location.y = screenFrame.minY - 4
        contextMenu.popUp(positioning: nil, at: location, in: nil)
    }

    func showNewMeetingServicePicker() {
        let menu = buildNewMeetingServiceMenu()
        if let newMeetingMenuPresentationHandler {
            newMeetingMenuPresentationHandler(menu)
            return
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func buildNewMeetingServiceMenu() -> NSMenu {
        let menu = NSMenu(title: "New Meeting")
        for service in CreateMeetingServices.quickPickServices {
            let item = NSMenuItem(
                title: service.displayName,
                action: #selector(createMeetingForRepresentedService(_:)),
                keyEquivalent: ""
            )
            item.representedObject = service.rawValue
            item.target = self
            menu.addItem(item)
        }
        let customURL = app.settings.value(for: .createMeetingServiceUrl)
        if MeetingOpeningPolicy.creationURL(service: .customURL, customURL: customURL) != nil {
            let customItem = NSMenuItem(
                title: CreateMeetingServices.customURL.displayName,
                action: #selector(createMeetingForRepresentedService(_:)),
                keyEquivalent: ""
            )
            customItem.representedObject = CreateMeetingServices.customURL.rawValue
            customItem.target = self
            menu.addItem(customItem)
        }
        menu.addItem(NSMenuItem.separator())
        let defaultMenu = NSMenu(title: "Set Default")
        for service in CreateMeetingServices.quickPickServices {
            let item = NSMenuItem(
                title: service.displayName,
                action: #selector(setDefaultAndCreateMeeting(_:)),
                keyEquivalent: ""
            )
            item.representedObject = service.rawValue
            item.target = self
            defaultMenu.addItem(item)
        }
        let defaultParent = NSMenuItem(title: "Always Use…", action: nil, keyEquivalent: "")
        defaultParent.submenu = defaultMenu
        menu.addItem(defaultParent)
        let settingsItem = NSMenuItem(title: "Meeting Settings…", action: #selector(settingsFromMenu), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)
        return menu
    }

    private func buildContextMenu() {
        let menu = NSMenu(title: "HorizonLens")
        menu.addItem(NSMenuItem(title: "Join Next", action: #selector(joinFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Toggle Island", action: #selector(toggleFromMenu), keyEquivalent: ""))
        let newMeetingItem = NSMenuItem(title: app.newMeetingActionTitle, action: #selector(newMeetingFromMenu), keyEquivalent: "")
        newMeetingMenuItem = newMeetingItem
        menu.addItem(newMeetingItem)
        menu.addItem(NSMenuItem(title: "Open Clipboard Link", action: #selector(clipboardFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Refresh Calendars", action: #selector(refreshFromMenu), keyEquivalent: "r"))
        let demoItem = NSMenuItem(title: app.demoMode ? "Demo Mode: On" : "Demo Mode: Off", action: #selector(demoFromMenu), keyEquivalent: "")
        demoMenuItem = demoItem
        menu.addItem(demoItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(settingsFromMenu), keyEquivalent: ","))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit HorizonLens", action: #selector(quitFromMenu), keyEquivalent: "q"))
        for item in menu.items {
            item.target = self
        }
        contextMenu = menu
        // Do not let AppKit install a second, implicit menu target on the button.
        statusItem.menu = nil
    }

    @objc private func toggleFromMenu(_ sender: Any) { toggleIsland() }
    @objc private func joinFromMenu(_ sender: Any) { joinNext() }
    @objc private func newMeetingFromMenu(_ sender: Any) {
        app.newMeetingFromUI()
    }
    @objc private func createMeetingForRepresentedService(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let service = CreateMeetingServices(rawValue: raw) else { return }
        app.newMeetingFromUI(service: service, setAsDefault: false)
    }
    @objc private func setDefaultAndCreateMeeting(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let service = CreateMeetingServices(rawValue: raw) else { return }
        app.newMeetingFromUI(service: service, setAsDefault: true)
    }
    @objc private func clipboardFromMenu(_ sender: Any) {
        app.openClipboardFromUI()
    }
    @objc private func refreshFromMenu(_ sender: Any) {
        app.retryFromUI()
    }
    @objc private func demoFromMenu(_ sender: Any) {
        app.setDemoModeFromUI(!app.demoMode)
    }
    @objc private func settingsFromMenu(_ sender: Any) { app.openSettings() }
    @objc private func quitFromMenu(_ sender: Any) { NSApplication.shared.terminate(nil) }

    private static func tooltip(for presentation: StatusBarPresentation) -> String {
        let base = presentation.tooltip.isEmpty ? "HorizonLens" : presentation.tooltip
        return "\(base) — Option-click to join next"
    }

    static func intrinsicWidth(
        title: String,
        time: String,
        stacked: Bool,
        hasIcon: Bool
    ) -> CGFloat {
        let titleFont = NSFont.systemFont(ofSize: stacked ? 10 : 13, weight: .medium)
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: stacked ? 9 : 13, weight: .regular)
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: titleFont]).width)
        let timeWidth = ceil((time as NSString).size(withAttributes: [.font: timeFont]).width)
        let separatorWidth = (!title.isEmpty && !time.isEmpty && !stacked)
            ? ceil((" · " as NSString).size(withAttributes: [.font: titleFont]).width)
            : 0
        let textWidth: CGFloat
        if stacked {
            textWidth = max(titleWidth, timeWidth)
        } else {
            textWidth = titleWidth + separatorWidth + timeWidth
        }
        let iconWidth: CGFloat = hasIcon ? (stacked ? 22 : 20) : 0
        let measured = ceil(textWidth + iconWidth + 8)
        return min(maximumWidth, max(minimumWidth, measured))
    }

    private static func attributedTitle(_ text: String) -> NSAttributedString {
        let paragraph = NSParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
        paragraph.lineBreakMode = .byTruncatingTail
        return NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular),
                .paragraphStyle: paragraph
            ]
        )
    }

    private func statusImage(for icon: StatusBarIcon, visibleTitle: Bool) -> NSImage? {
        switch icon {
        case .none:
            return visibleTitle ? nil : fallbackImage()
        case .blank, .appIcon:
            return fallbackImage()
        case .calendar:
            return symbolImage("calendar")
        case .calendarCheckmark:
            return symbolImage("calendar.badge.checkmark")
        case .service:
            return symbolImage("video")
        }
    }

    private func symbolImage(_ name: String) -> NSImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: "HorizonLens") else {
            return nil
        }
        image.isTemplate = true
        return image
    }

    private func fallbackImage() -> NSImage {
        if let image = symbolImage("circle.grid.3x3") { return image }
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.labelColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

@MainActor
struct StatusBarStackedView: View {
    static let height: CGFloat = 22

    let presentation: StatusBarPresentation
    let width: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            if presentation.icon != .none || presentation.title.isEmpty {
                Image(systemName: symbolName)
                    .font(.system(size: 14, weight: .medium))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(presentation.title.isEmpty ? "HorizonLens" : presentation.title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                if !presentation.time.isEmpty {
                    Text(presentation.time)
                        .font(.system(size: 9, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: width, height: Self.height, alignment: .leading)
        .accessibilityLabel([presentation.title, presentation.time].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private var symbolName: String {
        switch presentation.icon {
        case .calendar: return "calendar"
        case .calendarCheckmark: return "calendar.badge.checkmark"
        case .service: return "video"
        case .appIcon, .none, .blank: return "circle.grid.3x3"
        }
    }
}

final class StatusBarStackedHostView: NSView {
    var rootView = StatusBarStackedView(
        presentation: StatusBarPresentation(mode: .idle, icon: .appIcon),
        width: 160
    )
    private var hostingView: NSHostingView<StatusBarStackedView>?

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        updateHost()
    }

    func setRootView(_ view: StatusBarStackedView) {
        rootView = view
        updateHost()
    }

    private func updateHost() {
        if let hostingView {
            hostingView.rootView = rootView
            return
        }
        let hosted = NSHostingView(rootView: rootView)
        hosted.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosted)
        hostingView = hosted
        NSLayoutConstraint.activate([
            hosted.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosted.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosted.topAnchor.constraint(equalTo: topAnchor),
            hosted.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    // The hosting view must not become a second mouse or accessibility target.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
