@preconcurrency import AppKit
@preconcurrency import Carbon
import Foundation
@preconcurrency import UserNotifications
import HorizonLensCore
import HorizonLensProviders
import HorizonLensServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, AppIntentBridgeProviding {
    private var controller: AppController?
    private var statusBarController: StatusBarController?
    private var islandController: IslandWindowController?
    private var windowCoordinator: WindowCoordinator?
    private var notificationAdapter: UserNotificationsAdapter?
    private var notificationDelegate: HorizonLensNotificationDelegate?
    private var launchTask: Task<Void, Never>?
    private var minuteTask: Task<Void, Never>?
    private var alertTask: Task<Void, Never>?
    private var calendarSyncTask: Task<Void, Never>?
    private var initializationFinished = false
    private var reopenPending = false
    private var hotkeyManager: GlobalHotkeyManager?
    private var urlRouter: AppURLRouter?
    private var fullscreenPresenter: SystemFullscreenPresenter?
    var intentBridge: AppIntentRuntimeBridge?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let settings = UserDefaultsSettingsStore()
        SettingsMigrator(store: settings).migrate()
        let workspace = NSWorkspaceAdapter()
        BrowserManager(store: settings, workspace: workspace).discoverInstalled()

        let eventKitProvider = EventKitCalendarProvider(backend: SystemEventKitBackend())
        var providers: [CalendarProviderID: any CalendarProvider] = [.macOSEventKit: eventKitProvider]
        var interactiveProviders: [CalendarProviderID: any InteractiveCalendarProvider] = [:]
        var googleProvider: GoogleCalendarProvider?
        if let clientID = ProcessInfo.processInfo.environment["HORIZONLENS_GOOGLE_CLIENT_ID"],
           !clientID.isEmpty {
            let transport = URLSessionGoogleTransport()
            let oauth = NativeGoogleOAuthSession(
                clientID: clientID,
                tokenStorage: KeychainOAuthTokenStorage(service: "com.horizonlens.app.google"),
                transport: transport
            )
            let provider = GoogleCalendarProvider(oauth: oauth, transport: transport)
            googleProvider = provider
            providers[.googleCalendar] = provider
            interactiveProviders[.googleCalendar] = provider
        }

        let configuredProvider = settings.value(for: .eventStoreProvider)
        let initialProvider: CalendarProviderID = configuredProvider == .googleCalendar && googleProvider != nil
            ? .googleCalendar
            : .macOSEventKit
        let selections = Self.providerSelections(from: settings)
        let initialDateRange: CalendarDateRange = settings.value(for: .showEventsForPeriod) == .today_n_tomorrow
            ? .todayAndTomorrow
            : .today
        let coordinator = CalendarCoordinator(
            providers: providers,
            initialProvider: initialProvider,
            selectedCalendarIDsByProvider: selections,
            dateRange: initialDateRange
        )
        let messageCenter = SystemAppMessageCenter()
        let dismissalStore = DismissalStore(store: settings)
        let scriptRunner = AppleScriptRunner(
            messageCenter: messageCenter,
            joinScriptLocation: settings.value(for: .joinEventScriptLocation),
            joinScriptEnabled: settings.value(for: .runJoinEventScript)
        )
        let opener = SystemMeetingOpener(
            workspace: workspace,
            scriptRunner: scriptRunner,
            messageCenter: messageCenter,
            settings: Self.openingSettings(from: settings, workspace: workspace),
            runJoinScript: settings.value(for: .runJoinEventScript),
            customRegexes: settings.value(for: .customRegexes)
        )
        let notificationAdapter = UserNotificationsAdapter()
        let snoozeService = SnoozeService(sink: notificationAdapter)
        let screenLock = InMemoryScreenLockState()
        let fullscreenPresenter = SystemFullscreenPresenter()
        let actionRunner = NotificationActionRunner(
            store: settings,
            dismissalStore: dismissalStore,
            opener: opener,
            scriptRunner: scriptRunner,
            messageCenter: messageCenter,
            screenLock: screenLock,
            fullscreenPresenter: fullscreenPresenter
        )
        let scheduler = NotificationScheduler(
            sink: notificationAdapter,
            actionRunner: actionRunner,
            clock: LiveClock(),
            settingsStore: settings,
            observesSettings: false
        )
        let controller = AppController(
            calendarCoordinator: coordinator,
            settings: settings,
            opener: opener,
            notificationScheduler: scheduler,
            snoozeService: snoozeService,
            dismissalStore: dismissalStore,
            messageCenter: messageCenter,
            interactiveProviders: interactiveProviders,
            eventKitProvider: eventKitProvider
        )
        scheduler.alertPresenter = controller
        fullscreenPresenter.settingsStore = settings
        fullscreenPresenter.titleProvider = { [weak controller] event in
            controller?.displayTitle(for: event) ?? "Meeting"
        }
        fullscreenPresenter.joinHandler = { [weak controller] event in
            controller?.joinFromUI(event)
        }
        fullscreenPresenter.snoozeHandler = { [weak controller] event in
            guard let controller else { return false }
            return await controller.snoozeAlertForFullscreen(event)
        }
        fullscreenPresenter.dismissHandler = { [weak controller] event in
            guard let controller, controller.alertEventID == event.id else { return }
            controller.dismissAlertFromUI()
        }
        self.fullscreenPresenter = fullscreenPresenter
        self.controller = controller
        self.notificationAdapter = notificationAdapter
        self.intentBridge = AppIntentRuntimeBridge(app: controller)
        let hotkeys = GlobalHotkeyManager(handler: controller)
        self.hotkeyManager = hotkeys
        self.urlRouter = AppURLRouter(app: controller)

        let statusController = StatusBarController(app: controller)
        let islandController = IslandWindowController(app: controller)
        islandController.statusButtonRectProvider = { [weak statusController] in
            statusController?.statusButtonScreenRect ?? .zero
        }
        statusController.isRestingSurfaceSuppressed = { [weak islandController] in
            islandController?.isRestingSurfaceSuppressedOnCurrentDisplay ?? false
        }
        islandController.onRestingSurfaceSuppressionChange = { [weak statusController] in
            statusController?.render()
        }
        let localization = LocalizationService(language: settings.value(for: .preferredLanguage))
        let windowCoordinator = WindowCoordinator(
            app: controller,
            hotkeys: hotkeys,
            localization: localization,
            requestNotificationPermission: { await notificationAdapter.setup() }
        )
        self.statusBarController = statusController
        self.islandController = islandController
        self.windowCoordinator = windowCoordinator
        controller.openSettingsHandler = { [weak windowCoordinator] in
            windowCoordinator?.showSettings()
        }
        let lifecycle = LifecycleObserver(handler: controller, screenLock: screenLock)
        controller.attachLifecycle(lifecycle)
        controller.clockChangeHandler = { [weak self] in
            self?.restartMinuteLoop()
        }
        lifecycle.start()

        statusController.start()
        hotkeys.start()
        islandController.start()
        installMainMenu()
        installAppleEventHandler()
        installNotificationDelegate(controller: controller)

        let demo = CommandLine.arguments.contains("--demo")
            || ProcessInfo.processInfo.environment["HORIZONLENS_DEMO"] == "1"
        if demo {
            controller.loadDemoMeetings()
            controller.expandIsland()
        } else {
            controller.collapseIsland()
        }
        windowCoordinator.presentInitialWindow()

        launchTask = Task { @MainActor [weak self] in
            guard let self, let controller = self.controller, let notificationAdapter = self.notificationAdapter else { return }
            if controller.onboardingCompleted {
                await notificationAdapter.setup()
            } else {
                notificationAdapter.registerCategories()
            }
            await controller.start()
            self.initializationFinished = true
            if self.reopenPending {
                self.reopenPending = false
                self.windowCoordinator?.presentReopenWindow()
            }
        }
        startMinuteLoop()
        startAlertLoop()
        startCalendarSyncLoop()
    }

    func applicationWillTerminate(_ notification: Notification) {
        launchTask?.cancel()
        minuteTask?.cancel()
        alertTask?.cancel()
        calendarSyncTask?.cancel()
        launchTask = nil
        minuteTask = nil
        alertTask = nil
        calendarSyncTask = nil
        controller?.cancelOwnedTasks()
        statusBarController?.stop()
        islandController?.stop()
        fullscreenPresenter?.dismissAll()
        windowCoordinator?.stop()
        hotkeyManager?.stop()
        hotkeyManager = nil
        urlRouter = nil
        intentBridge = nil
        // Do not remove pending OS notifications here (FR-012).
        Task { @MainActor [weak self] in
            await self?.controller?.stop()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        guard !initializationFinished else {
            windowCoordinator?.presentReopenWindow()
            return true
        }
        reopenPending = true
        return true
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "HorizonLens")
        let onboardingItem = NSMenuItem(title: "Onboarding…", action: #selector(WindowCoordinator.showOnboardingFromMenu(_:)), keyEquivalent: "")
        onboardingItem.target = windowCoordinator
        appMenu.addItem(onboardingItem)
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(WindowCoordinator.showSettingsFromMenu(_:)), keyEquivalent: ",")
        settingsItem.target = windowCoordinator
        appMenu.addItem(settingsItem)
        appMenu.addItem(NSMenuItem.separator())
        let closeItem = NSMenuItem(title: "Close", action: NSSelectorFromString("performClose:"), keyEquivalent: "w")
        appMenu.addItem(closeItem)
        appMenu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "Quit HorizonLens", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        for (title, selector, equivalent) in [
            ("Cut", "cut:", "x"),
            ("Copy", "copy:", "c"),
            ("Paste", "paste:", "v"),
            ("Select All", "selectAll:", "a")
        ] {
            editMenu.addItem(NSMenuItem(title: title, action: NSSelectorFromString(selector), keyEquivalent: equivalent))
        }
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    private func installAppleEventHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(event:withReply:)),
            forEventClass: kCoreEventClass,
            andEventID: UInt32(kAEGetURL)
        )
    }

    @objc private func handleGetURL(event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let directObject = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: directObject) else { return }
        Task { @MainActor [weak self] in
            await self?.urlRouter?.handle(url)
        }
    }

    private func installNotificationDelegate(controller: AppController) {
        let delegate = HorizonLensNotificationDelegate(app: controller)
        notificationDelegate = delegate
        UNUserNotificationCenter.current().delegate = delegate
    }

    private func startMinuteLoop() {
        minuteTask?.cancel()
        minuteTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let now = Date()
                var components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: now)
                components.second = 0
                components.nanosecond = 0
                guard let boundary = Calendar.current.date(from: components),
                      let next = Calendar.current.date(byAdding: .minute, value: 1, to: boundary) else { return }
                let delay = max(0.01, next.timeIntervalSince(Date()))
                do {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                } catch {
                    return
                }
                // FR-046: redraw only; no calendar fetch or notification replan on this tick.
                self.controller?.redraw()
            }
        }
    }

    private func restartMinuteLoop() {
        startMinuteLoop()
    }

    private func startAlertLoop() {
        alertTask?.cancel()
        alertTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                self.controller?.reconcileActiveAlert()
                if self.controller?.islandState == .alert {
                    self.controller?.redraw()
                }
            }
        }
    }

    private func startCalendarSyncLoop() {
        calendarSyncTask?.cancel()
        calendarSyncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 300_000_000_000)
                } catch {
                    return
                }
                await self.controller?.refresh()
            }
        }
    }

    private static func providerSelections(from settings: any SettingsStore) -> [CalendarProviderID: [String]] {
        var result: [CalendarProviderID: [String]] = [:]
        for (rawProvider, ids) in settings.value(for: .selectedCalendarIDsByProvider) {
            if let provider = CalendarProviderID(rawValue: rawProvider) {
                result[provider] = ids
            }
        }
        return result
    }

    private static func openingSettings(
        from settings: any SettingsStore,
        workspace: NSWorkspaceAdapter
    ) -> MeetingOpeningSettings {
        let rawModes = settings.value(for: .providerOpeningModes)
        var modes: [String: MeetingOpeningMode] = [:]
        for (provider, rawValue) in rawModes {
            if let mode = MeetingOpeningMode(rawValue: rawValue) {
                modes[provider] = mode
            }
        }
        return MeetingOpeningSettings(
            providerBrowsers: settings.value(for: .providerBrowsers),
            defaultBrowser: settings.value(for: .defaultBrowser),
            providerOpeningModes: modes,
            providerOpeningModeRawValues: rawModes,
            createMeetingBrowser: settings.value(for: .browserForCreateMeeting),
            chromePWAInstalled: workspace.isApplicationInstalled(bundleID: "com.google.Chrome")
        )
    }
}

private final class HorizonLensNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let handleResponse: @MainActor (UNNotificationResponse) async -> Void

    @MainActor
    init(app: AppController) {
        self.handleResponse = { response in
            await app.handleNotification(response)
        }
        super.init()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let handler = handleResponse
        Task { @MainActor in
            await handler(response)
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.list, .banner, .badge, .sound])
    }
}
