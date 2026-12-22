import AppKit
import SwiftUI
import HorizonLensCore

@MainActor
final class WindowCoordinator: NSObject, NSWindowDelegate {
    private let app: AppController
    private let hotkeys: GlobalHotkeyManager
    private let localization: LocalizationService
    private let notificationPermissionHandler: (() async -> Void)?
    private var settingsController: NSWindowController?
    private var onboardingController: NSWindowController?
    private var onboardingFlow: OnboardingFlowModel?
    private var terminating = false

    var settingsWindow: NSWindow? { settingsController?.window }
    var onboardingWindow: NSWindow? { onboardingController?.window }

    init(
        app: AppController,
        hotkeys: GlobalHotkeyManager,
        localization: LocalizationService,
        requestNotificationPermission: (() async -> Void)? = nil
    ) {
        self.app = app
        self.hotkeys = hotkeys
        self.localization = localization
        self.notificationPermissionHandler = requestNotificationPermission
        super.init()
    }

    convenience init(app: AppController) {
        self.init(
            app: app,
            hotkeys: GlobalHotkeyManager(handler: app),
            localization: LocalizationService()
        )
    }

    /// Called after the composition root has installed its status item and observers.
    /// After setup is finished, cold launches stay quiet in the menu bar and notch.
    func presentInitialWindow() {
        guard !isDemo else { return }
        if !app.onboardingCompleted {
            showOnboarding()
        }
    }

    /// Called when the user explicitly reopens HorizonLens from Finder or Spotlight.
    func presentReopenWindow() {
        guard !isDemo else { return }
        if app.onboardingCompleted { showSettings() }
        else { showOnboarding() }
    }

    func showSettings() {
        if !app.onboardingCompleted && !isDemo {
            showOnboarding()
            return
        }
        onboardingController?.close()
        if settingsController == nil {
            let hosting = NSHostingController(
                rootView: SettingsWindowView(app: app, hotkeys: hotkeys, localization: localization)
            )
            let window = makeWindow(
                title: "HorizonLens Settings",
                size: SettingsWindowSpec.initialSize
            )
            if #available(macOS 13.0, *) {
                window.minSize = SettingsWindowSpec.navigationSplitMinimumSize
            } else {
                window.minSize = SettingsWindowSpec.legacyMinimumSize
            }
            window.contentViewController = hosting
            let controller = NSWindowController(window: window)
            controller.contentViewController = hosting
            settingsController = controller
        }
        activate(settingsController)
    }

    @objc func showSettingsFromMenu(_ sender: Any) {
        showSettings()
    }

    @objc func showOnboardingFromMenu(_ sender: Any) {
        showOnboarding()
    }

    func showOnboarding() {
        if onboardingFlow == nil {
            let flow = OnboardingFlowModel(
                app: app,
                hotkeys: hotkeys,
                requestNotificationPermission: notificationPermissionHandler
            )
            flow.onAuthorizationFinished = { [weak self] in
                guard let self, let controller = self.onboardingController else { return }
                self.activate(controller)
            }
            onboardingFlow = flow
        }
        guard let flow = onboardingFlow else { return }
        if onboardingController == nil {
            let hosting = NSHostingController(
                rootView: OnboardingView(flow: flow, onDone: { [weak self] in
                    self?.onboardingController?.close()
                })
            )
            let onboardingSize = NSSize(width: 520, height: 560)
            let window = makeWindow(title: "Set Up HorizonLens", size: onboardingSize)
            window.minSize = NSSize(width: 500, height: 520)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            if #available(macOS 26.0, *) {
                window.backgroundColor = .clear
            } else {
                window.backgroundColor = .windowBackgroundColor
            }
            if #available(macOS 13.0, *) {
                hosting.sizingOptions = []
            }
            window.delegate = self
            window.contentViewController = hosting
            window.setContentSize(onboardingSize)
            let controller = NSWindowController(window: window)
            controller.contentViewController = hosting
            onboardingController = controller
        }
        activate(onboardingController)
    }

    func stop() {
        terminating = true
        settingsController?.close()
        onboardingController?.close()
        settingsController = nil
        onboardingController = nil
        onboardingFlow = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !terminating,
              sender === onboardingController?.window,
              !app.onboardingCompleted,
              !isDemo else { return true }
        // Closing setup is a hide operation, not an application termination. The
        // existing controller and flow remain available from the application menu.
        sender.orderOut(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard !terminating,
              let window = notification.object as? NSWindow,
              window === onboardingController?.window,
              !app.onboardingCompleted,
              !isDemo else { return }
        window.orderOut(nil)
    }

    private func makeWindow(title: String, size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        if #available(macOS 26.0, *) {
            // Leave Tahoe's native floating glass chrome untouched.
            window.titlebarAppearsTransparent = true
        } else {
            window.backgroundColor = .windowBackgroundColor
            window.titlebarAppearsTransparent = false
        }
        window.center()
        return window
    }

    private func activate(_ controller: NSWindowController?) {
        guard let controller, let window = controller.window else { return }
        app.collapseIsland()
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private var isDemo: Bool {
        app.demoMode
            || CommandLine.arguments.contains("--demo")
            || ProcessInfo.processInfo.environment["HORIZONLENS_DEMO"] == "1"
    }
}
