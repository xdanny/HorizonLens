import AppKit
import SwiftUI
import QuartzCore
import HorizonLensCore

@MainActor
final class IslandWindowController: NSObject {
    let app: AppController

    private(set) var panel: IslandPanel!
    private(set) var glassContentView: TrackingHostView!
    private(set) var bezelDrawingView: NotchBezelView?
    private var glassView: NSView!
    private var hostingView: FirstMouseHostingView<HorizonLensIslandView>!
    private(set) var bezelPanel: NSPanel?
    private var bezelHostingView: FirstMouseHostingView<BezelRestingView>?
    private var geometry: MacDisplayCutoutGeometry
    private var geometryOverride: MacDisplayCutoutGeometry?
    private(set) var activeScreen: NSScreen?

    private var hoverTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    private var displayCrossingTask: Task<Void, Never>?
    private var started = false
    private var fullScreenCourtesyHidden = false
    private var lastAppliedMounting: IslandMountingFrame?
    private var lastAppliedState: IslandState?
    private var lastAppliedFullScreenValue: Bool?
    private var lastAnchorMode: IslandAnchorScreenMode?
    private var lastUseMatteNotch: Bool?
    private var lastHideRestingNotchWhenIdle: Bool?
    private var lastShowFloatingPillOnNotchless: Bool?
    private var lastRestingSurfaceSuppressed: Bool?
    private var lastRestingStatus: RestingStatus?
    private var lastIslandEnabled: Bool?
    private var lastScreenIdentifier: CGDirectDisplayID?
    private var lastHideIslandInFullScreen: Bool?
    private var lastHoverToExpand: Bool?
    private var lastRestingLeftContentWidth: CGFloat?
    private var lastRestingRightContentWidth: CGFloat?

    private(set) var transitionGeneration: UInt64 = 0
    var hoverAnchorRect: CGRect?
    private(set) var keyRequestCount = 0
    private var outsideMouseMonitors: [Any] = []
    private var mouseMovedMonitors: [Any] = []
    private var ignoreNextPanelResign = false
    var statusButtonRectProvider: (() -> CGRect)?
    var onRestingSurfaceSuppressionChange: (() -> Void)?

    var isRestingSurfaceSuppressedOnCurrentDisplay: Bool {
        geometry.isNotchless && !app.settings.value(for: .showFloatingPillOnNotchlessDisplays)
    }

    func setGeometryForTesting(_ override: MacDisplayCutoutGeometry?) {
        geometryOverride = override
        let screen = activeScreen ?? Self.preferredScreen()
        geometry = override ?? Self.geometry(for: screen)
        lastAppliedMounting = nil
        applyMounting(animated: false, activation: nil)
    }

    init(app: AppController) {
        self.app = app
        let screen = Self.preferredScreen(mode: app.settings.value(for: .islandAnchorScreenMode))
        self.activeScreen = screen
        self.lastAnchorMode = app.settings.value(for: .islandAnchorScreenMode)
        self.geometry = Self.geometry(for: screen)
        super.init()

        panel = IslandPanel(
            contentRect: .zero,
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.app = app
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false

        glassContentView = TrackingHostView(frame: .zero)
        hostingView = FirstMouseHostingView(rootView: HorizonLensIslandView(app: app))
        if #available(macOS 13.0, *) {
            hostingView.sizingOptions = []
        }
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        glassContentView.addSubview(hostingView)
        pin(hostingView, to: glassContentView)
        configureGlassHost()
        applyMounting(animated: false, activation: nil)
    }

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(wakeDidChange),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(accessibilityOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        for name in [
            TrackingHostView.enteredNotification,
            TrackingHostView.exitedNotification
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: name == TrackingHostView.enteredNotification ? #selector(pointerEntered) : #selector(pointerExited),
                name: name,
                object: nil
            )
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(islandEscape),
            name: IslandPanel.escapeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelDidResignKey),
            name: NSWindow.didResignKeyNotification,
            object: nil
        )
        app.addChangeObserver(self) { [weak self] in
            self?.handleAppChange()
        }
        installMouseMovedMonitors()
        applyMounting(animated: false, activation: nil)
        refreshFullScreenCourtesy()
    }

    func stop() {
        started = false
        hoverTask?.cancel()
        collapseTask?.cancel()
        displayCrossingTask?.cancel()
        hoverTask = nil
        collapseTask = nil
        displayCrossingTask = nil
        removeMouseMovedMonitors()
        removeOutsideMouseMonitors()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        app.removeChangeObserver(self)
        panel.resignKey()
        panel.orderOut(nil)
        bezelPanel?.orderOut(nil)
    }

    func toggle() {
        resolveActiveDisplayForExplicitInvocation()
        ignoreNextPanelResign = true
        app.toggleIsland()
        resetIgnoreNextPanelResignSoon()
    }

    func expand() {
        resolveActiveDisplayForExplicitInvocation()
        ignoreNextPanelResign = true
        app.expandIsland(source: .explicit)
        resetIgnoreNextPanelResignSoon()
    }

    private func resetIgnoreNextPanelResignSoon() {
        Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
            } catch {
                return
            }
            self?.ignoreNextPanelResign = false
        }
    }

    func collapse() {
        app.collapseIsland()
    }

    func handleEscape() {
        app.handleEscape()
    }

    func setFullScreenCourtesyHidden(_ hidden: Bool) {
        let allowed = app.settings.value(for: .hideIslandInFullScreen)
            && app.islandState == .collapsed
        fullScreenCourtesyHidden = allowed && hidden
        applyMounting(animated: true, activation: nil)
    }

    @objc private func screenParametersDidChange(_ notification: Notification) {
        cancelHover()
        refreshGeometry()
        refreshFullScreenCourtesy()
    }

    @objc private func activeSpaceDidChange(_ notification: Notification) {
        cancelHover()
        refreshGeometry()
        refreshFullScreenCourtesy()
    }

    @objc private func wakeDidChange(_ notification: Notification) {
        cancelHover()
        refreshGeometry()
        refreshFullScreenCourtesy()
    }

    @objc private func accessibilityOptionsDidChange(_ notification: Notification) {
        applyAccessibilityOptions()
        lastAppliedMounting = nil
        applyMounting(animated: true, activation: nil)
    }

    @objc private func pointerEntered(_ notification: Notification) {
        collapseTask?.cancel()
        collapseTask = nil
        cancelHover()
        guard app.settings.value(for: .islandHoverToExpand), app.islandState == .collapsed else { return }
        hoverAnchorRect = currentRestingFrame()
        let delay = Double(max(0, app.settings.value(for: .islandHoverDelayMs))) / 1000.0
        hoverTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }
            guard let self,
                  self.app.settings.value(for: .islandHoverToExpand),
                  self.app.islandState == .collapsed,
                  self.corridorContains(NSEvent.mouseLocation) else { return }
            self.app.expandIsland(source: .passiveHover)
        }
    }

    @objc private func pointerExited(_ notification: Notification) {
        hoverTask?.cancel()
        hoverTask = nil
        guard app.islandState == .expanded, app.islandActivationSource == .passiveHover else { return }
        scheduleCollapseIfNeeded()
    }

    @objc private func islandEscape(_ notification: Notification) {
        handleEscape()
    }

    @objc private func panelDidResignKey(_ notification: Notification) {
        guard notification.object as? NSWindow === panel,
              app.islandState == .expanded,
              app.islandActivationSource == .explicit else { return }
        if ignoreNextPanelResign || statusButtonRect.contains(NSEvent.mouseLocation) {
            ignoreNextPanelResign = false
            return
        }
        app.collapseIsland()
    }

    private func handleAppChange() {
        let anchorMode = app.settings.value(for: .islandAnchorScreenMode)
        let hideSetting = app.settings.value(for: .hideIslandInFullScreen)
        let hoverSetting = app.settings.value(for: .islandHoverToExpand)
        var stateChanged = lastAppliedState != app.islandState
        var hidePreferenceChanged = lastHideIslandInFullScreen != hideSetting
        let hoverPreferenceChanged = lastHoverToExpand != hoverSetting
        if lastAnchorMode != anchorMode {
            cancelHover()
            lastHoverToExpand = hoverSetting
            refreshGeometry()
            return
        }
        if stateChanged || hoverPreferenceChanged {
            cancelHover()
        }
        lastHoverToExpand = hoverSetting

        if anchorMode == .active,
           stateChanged,
           app.islandState != .collapsed,
           app.islandActivationSource == .explicit,
           lastAppliedState == .collapsed {
            let screen = Self.preferredScreen(mode: .active)
            activeScreen = screen
            geometry = geometryOverride ?? Self.geometry(for: screen)
            lastScreenIdentifier = nil
            lastAppliedMounting = nil
        }
        if hidePreferenceChanged || (stateChanged && app.islandState == .collapsed) {
            refreshFullScreenCourtesy()
            hidePreferenceChanged = lastHideIslandInFullScreen != hideSetting
            stateChanged = lastAppliedState != app.islandState
        }

        let useMatte = app.settings.value(for: .useMatteBlackRestingNotch)
        let hideWhenIdle = app.settings.value(for: .hideRestingNotchWhenIdle)
        let showFloatingPill = app.settings.value(for: .showFloatingPillOnNotchlessDisplays)
        let enabled = app.settings.value(for: .islandEnabled)
        let screenChanged = lastScreenIdentifier != Self.displayIdentifier(for: activeScreen)
        let leftWidth = restingLeftContentWidth
        let rightWidth = restingRightContentWidth
        let restingWidthChanged = lastRestingLeftContentWidth != leftWidth
            || lastRestingRightContentWidth != rightWidth
        let shouldApply = lastAppliedMounting == nil
            || stateChanged
            || hidePreferenceChanged
            || lastAppliedFullScreenValue != fullScreenCourtesyHidden
            || lastUseMatteNotch != useMatte
            || lastHideRestingNotchWhenIdle != hideWhenIdle
            || lastShowFloatingPillOnNotchless != showFloatingPill
            || lastIslandEnabled != enabled
            || screenChanged
            || restingWidthChanged
        guard shouldApply else {
            updateOutsideMouseMonitors()
            return
        }
        applyMounting(
            animated: true,
            activation: stateChanged ? app.islandActivationSource : nil
        )
    }

    private func resolveActiveDisplayForExplicitInvocation() {
        guard app.settings.value(for: .islandAnchorScreenMode) == .active,
              app.islandState == .collapsed else { return }
        let screen = Self.preferredScreen(mode: .active)
        activeScreen = screen
        geometry = geometryOverride ?? Self.geometry(for: screen)
        lastScreenIdentifier = nil
        lastAppliedMounting = nil
    }

    private func cancelHover() {
        hoverTask?.cancel()
        hoverTask = nil
    }

    private func refreshGeometry() {
        cancelHover()
        let mode = app.settings.value(for: .islandAnchorScreenMode)
        let screen = screenForCurrentMode(mode: mode)
        activeScreen = screen
        geometry = geometryOverride ?? Self.geometry(for: screen)
        lastAnchorMode = mode
        lastScreenIdentifier = Self.displayIdentifier(for: screen)
        lastAppliedMounting = nil
        applyMounting(animated: true, activation: nil)
    }

    private func screenForCurrentMode(mode: IslandAnchorScreenMode) -> NSScreen {
        if mode == .active,
           app.islandState != .collapsed || corridorContains(NSEvent.mouseLocation),
           let activeScreen,
           NSScreen.screens.contains(where: { $0 === activeScreen }) {
            return activeScreen
        }
        return Self.preferredScreen(mode: mode)
    }

    private func configureGlassHost() {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: .zero)
            glass.cornerRadius = 18
            glassContentView.frame = glass.bounds
            glassContentView.autoresizingMask = [.width, .height]
            glass.contentView = glassContentView
            glassView = glass
        } else {
            let visual = makeLegacyVisualEffectHost()
            glassView = visual
        }
        #else
        glassView = makeLegacyVisualEffectHost()
        #endif
        glassView.autoresizingMask = [.width, .height]
        glassView.wantsLayer = true
        glassView.layer?.cornerCurve = .continuous
        panel.contentView = glassView
        applyAccessibilityOptions()
    }

    private func makeLegacyVisualEffectHost() -> NSVisualEffectView {
        let visual = NSVisualEffectView(frame: .zero)
        visual.material = .hudWindow
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.masksToBounds = true
        visual.layer?.cornerCurve = .continuous
        glassContentView.translatesAutoresizingMaskIntoConstraints = false
        visual.addSubview(glassContentView)
        pin(glassContentView, to: visual)
        return visual
    }

    private func ensureBezelPanel() {
        if geometry.isNotchless { return }
        if bezelPanel != nil { return }
        let bezel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bezel.level = .statusBar
        bezel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        bezel.isOpaque = false
        bezel.backgroundColor = .clear
        bezel.hasShadow = false
        bezel.hidesOnDeactivate = false
        let drawingView = NotchBezelView(frame: .zero)
        drawingView.wantsLayer = true
        drawingView.layer?.cornerCurve = .continuous
        drawingView.pill = isPillGeometry
        bezelDrawingView = drawingView
        let content = BezelRestingView(app: app)
        let hosted = FirstMouseHostingView(rootView: content)
        if #available(macOS 13.0, *) {
            hosted.sizingOptions = []
        }
        hosted.translatesAutoresizingMaskIntoConstraints = false
        drawingView.addSubview(hosted)
        pin(hosted, to: drawingView)
        bezel.contentView = drawingView
        bezelPanel = bezel
        bezelHostingView = hosted
    }

    private var restingLeftContentWidth: CGFloat {
        let serviceName: String
        let iconAllowance: CGFloat
        switch app.restingStatus {
        case .idle:
            serviceName = "Clear"
            iconAllowance = 26
        case .issue:
            serviceName = "Setup"
            iconAllowance = 22
        default:
            serviceName = app.restingServiceName
            iconAllowance = 20
        }
        return IslandTextMetrics.measuredWidth(
            serviceName,
            font: NSFont.systemFont(ofSize: 11, weight: .medium)
        ) + iconAllowance + 12
    }

    private var restingRightContentWidth: CGFloat {
        let countdown = app.restingStatus == .idle || app.restingStatus == .issue
            ? "—"
            : app.restingCountdown
        return IslandTextMetrics.measuredWidth(
            countdown,
            font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        ) + 12
    }

    private func applyMounting(animated: Bool, activation: IslandActivationSource?) {
        if app.islandState == .collapsed {
            // Return keystrokes to the document on frame zero, not after the morph.
            panel.resignKey()
        }
        let screen = activeScreen ?? Self.preferredScreen()
        activeScreen = screen
        let hideSetting = app.settings.value(for: .hideIslandInFullScreen)
        if lastHideIslandInFullScreen != hideSetting
            || (lastAppliedState != .collapsed && app.islandState == .collapsed) {
            refreshFullScreenCourtesy(apply: false)
        }
        let previousMounting = lastAppliedMounting
        let state: IslandState = app.islandState == .settings ? .expanded : app.islandState
        let useMatte = app.settings.value(for: .useMatteBlackRestingNotch)
        let hideWhenIdle = app.settings.value(for: .hideRestingNotchWhenIdle)
        let showFloatingPillOnNotchless = app.settings.value(for: .showFloatingPillOnNotchlessDisplays)
        let enabled = app.settings.value(for: .islandEnabled)
        let restingStatus = app.restingStatus
        let leftContentWidth = restingLeftContentWidth
        let rightContentWidth = restingRightContentWidth
        let buttonRect = statusButtonRect
        let useStatusButtonAnchor = geometry.isNotchless
            && !showFloatingPillOnNotchless
            && state != .collapsed
            && buttonRect.width > 0
            && screen.frame.intersects(buttonRect)
        let mounting = IslandGeometryResolver.mountingFrame(
            for: geometry,
            state: state,
            screenRect: screen.frame,
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
            useMatteBlackRestingNotch: useMatte,
            leftContentWidth: leftContentWidth,
            rightContentWidth: rightContentWidth,
            anchorX: useStatusButtonAnchor ? buttonRect.midX : nil
        )
        let hideForFullScreen = fullScreenCourtesyHidden
            && hideSetting
            && app.islandState == .collapsed
        let hideForIdleNotch = !geometry.isNotchless
            && app.islandState == .collapsed
            && restingStatus == .idle
            && hideWhenIdle
        let hideForNotchlessResting = geometry.isNotchless
            && app.islandState == .collapsed
            && !showFloatingPillOnNotchless
        let useBezel = !geometry.isNotchless
            && app.islandState == .collapsed
            && useMatte
            && !hideForFullScreen
            && !hideForIdleNotch
            && enabled
            && screen.auxiliaryTopLeftArea != nil
            && screen.auxiliaryTopRightArea != nil
            && mounting.cutoutWidth > 0
        let shouldHideAll = !enabled || hideForFullScreen || hideForIdleNotch || hideForNotchlessResting
        let restingSuppressed = isRestingSurfaceSuppressedOnCurrentDisplay
        let suppressionChanged = lastRestingSurfaceSuppressed != restingSuppressed
        let stateChanged = lastAppliedState != app.islandState
        if stateChanged { cancelHover() }
        let mountingChanged = lastAppliedMounting != mounting
        let preferenceChanged = lastAppliedFullScreenValue != fullScreenCourtesyHidden
            || lastHideIslandInFullScreen != hideSetting
            || lastUseMatteNotch != useMatte
            || lastHideRestingNotchWhenIdle != hideWhenIdle
            || lastShowFloatingPillOnNotchless != showFloatingPillOnNotchless
            || lastRestingStatus != restingStatus
            || lastIslandEnabled != enabled
            || lastRestingLeftContentWidth != leftContentWidth
            || lastRestingRightContentWidth != rightContentWidth
        guard animated == false || stateChanged || mountingChanged || preferenceChanged else {
            updateOutsideMouseMonitors()
            return
        }

        ensureBezelPanel()
        bezelDrawingView?.pill = isPillGeometry
        bezelDrawingView?.needsDisplay = true
        let shoulderInset = isPillGeometry ? 0 : min(10, mounting.frame.height * 0.32)
        bezelHostingView?.rootView = BezelRestingView(
            app: app,
            cutoutWidth: mounting.cutoutWidth,
            compact: mounting.compact,
            shoulderInset: shoulderInset
        )
        panel.level = .floating
        bezelPanel?.level = .statusBar
        transitionGeneration &+= 1
        let generation = transitionGeneration

        lastAppliedMounting = mounting
        lastAppliedState = app.islandState
        lastAppliedFullScreenValue = fullScreenCourtesyHidden
        lastHideIslandInFullScreen = hideSetting
        lastUseMatteNotch = useMatte
        lastHideRestingNotchWhenIdle = hideWhenIdle
        lastShowFloatingPillOnNotchless = showFloatingPillOnNotchless
        lastRestingSurfaceSuppressed = restingSuppressed
        lastRestingStatus = restingStatus
        lastIslandEnabled = enabled
        lastRestingLeftContentWidth = leftContentWidth
        lastRestingRightContentWidth = rightContentWidth
        lastScreenIdentifier = Self.displayIdentifier(for: screen)
        if suppressionChanged {
            onRestingSurfaceSuppressionChange?()
        }

        let shouldMakeKey = activation == .explicit && app.islandState == .expanded && !shouldHideAll
        let panelVisible = panel.isVisible && panel.alphaValue > 0.01
        let bezelVisible = bezelPanel?.isVisible == true && (bezelPanel?.alphaValue ?? 0) > 0.01

        if shouldHideAll {
            // Courtesy and disabled states have no glass morph to preserve.
            panel.orderOut(nil)
            bezelPanel?.orderOut(nil)
            finishTransition(
                generation: generation,
                useBezel: useBezel,
                shouldHideAll: true
            )
            removeOutsideMouseMonitors()
            return
        }

        if animated == false {
            panel.setFrame(mounting.frame, display: true)
            panel.alphaValue = useBezel ? 0 : 1
            setGlassRadius(mounting.outerRadius, animated: false)
            if let bezelPanel {
                bezelPanel.setFrame(useBezel ? mounting.frame : (cutoutRect ?? mounting.frame), display: true)
                bezelPanel.alphaValue = useBezel ? 1 : 0
            }
            if shouldMakeKey {
                panel.makeKeyAndOrderFront(nil)
                keyRequestCount &+= 1
            }
            finishTransition(
                generation: generation,
                useBezel: useBezel,
                shouldHideAll: false
            )
            updateOutsideMouseMonitors()
            return
        }

        let duration = Self.reduceMotion
            ? IslandGeometryResolver.reduceMotionDuration
            : IslandGeometryResolver.morphDuration

        if Self.reduceMotion {
            let incoming = useBezel ? bezelPanel : panel
            let outgoing = useBezel ? panel : bezelPanel
            let sameWindow = useBezel ? bezelVisible : panelVisible
            if let incoming {
                if incoming === panel {
                    if #available(macOS 26.0, *) {
                        incoming.alphaValue = 1
                    } else if !panelVisible {
                        incoming.alphaValue = 0
                    }
                } else if !bezelVisible {
                    incoming.alphaValue = 0
                }
                incoming.setFrame(mounting.frame, display: true)
                if incoming === panel {
                    setGlassRadius(mounting.outerRadius, animated: false)
                }
                if shouldMakeKey && incoming === panel {
                    panel.makeKeyAndOrderFront(nil)
                    keyRequestCount &+= 1
                } else if !incoming.isVisible {
                    incoming.orderFront(nil)
                }
            }
            if sameWindow {
                Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                    } catch {
                        return
                    }
                    self?.finishTransition(
                        generation: generation,
                        useBezel: useBezel,
                        shouldHideAll: false
                    )
                }
            } else {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = duration
                    if #available(macOS 26.0, *) {
                        // Never fade the Tahoe glass window. The matte surface may
                        // crossfade while the glass hands off at the end of the snap.
                        if outgoing !== panel {
                            outgoing?.animator().alphaValue = 0
                        }
                        if incoming !== panel {
                            incoming?.animator().alphaValue = 1
                        }
                    } else {
                        outgoing?.animator().alphaValue = 0
                        incoming?.animator().alphaValue = 1
                    }
                }, completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.finishTransition(
                            generation: generation,
                            useBezel: useBezel,
                            shouldHideAll: false
                        )
                    }
                })
            }
            updateOutsideMouseMonitors()
            return
        }

        if #available(macOS 26.0, *) {
            if !useBezel {
                if !panelVisible {
                    let startFrame = bezelVisible ? (bezelPanel?.frame ?? mounting.frame) : mounting.frame
                    let startRadius = bezelVisible ? (previousMounting?.outerRadius ?? mounting.outerRadius) : mounting.outerRadius
                    panel.setFrame(startFrame, display: false)
                    setGlassRadius(startRadius, animated: false)
                }
                panel.alphaValue = 1
                if shouldMakeKey {
                    panel.makeKeyAndOrderFront(nil)
                    keyRequestCount &+= 1
                } else if !panel.isVisible {
                    panel.orderFront(nil)
                }
            } else if useBezel && !bezelVisible {
                bezelPanel?.setFrame(panel.frame, display: false)
                bezelPanel?.alphaValue = 0
                bezelPanel?.orderFront(nil)
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = Self.criticallyDampedTiming
                panel.animator().setFrame(mounting.frame, display: true)
                // NSGlassEffectView keeps alphaValue = 1 for the entire morph.
                setGlassRadius(mounting.outerRadius, animated: true)
                if let bezelPanel {
                    bezelPanel.animator().setFrame(useBezel ? mounting.frame : (cutoutRect ?? mounting.frame), display: true)
                    bezelPanel.animator().alphaValue = useBezel ? 1 : 0
                }
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.finishTransition(
                        generation: generation,
                        useBezel: useBezel,
                        shouldHideAll: false
                    )
                }
            })
        } else {
            if !useBezel && !panelVisible {
                panel.alphaValue = 0
                if shouldMakeKey {
                    panel.makeKeyAndOrderFront(nil)
                    keyRequestCount &+= 1
                } else {
                    panel.orderFront(nil)
                }
            } else if shouldMakeKey && !useBezel {
                panel.makeKeyAndOrderFront(nil)
                keyRequestCount &+= 1
            }
            if useBezel && !bezelVisible {
                bezelPanel?.alphaValue = 0
                bezelPanel?.orderFront(nil)
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = Self.criticallyDampedTiming
                panel.animator().setFrame(mounting.frame, display: true)
                panel.animator().alphaValue = useBezel ? 0 : 1
                setGlassRadius(mounting.outerRadius, animated: true)
                if let bezelPanel {
                    bezelPanel.animator().setFrame(useBezel ? mounting.frame : (cutoutRect ?? mounting.frame), display: true)
                    bezelPanel.animator().alphaValue = useBezel ? 1 : 0
                }
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.finishTransition(
                        generation: generation,
                        useBezel: useBezel,
                        shouldHideAll: false
                    )
                }
            })
        }
        updateOutsideMouseMonitors()
    }

    private func finishTransition(generation: UInt64, useBezel: Bool, shouldHideAll: Bool) {
        guard generation == transitionGeneration else { return }
        if shouldHideAll || useBezel {
            panel.orderOut(nil)
        }
        if shouldHideAll || !useBezel {
            bezelPanel?.orderOut(nil)
        } else {
            bezelPanel?.orderFront(nil)
        }
        if app.islandState == .collapsed || shouldHideAll {
            hoverAnchorRect = nil
            panel.resignKey()
            removeOutsideMouseMonitors()
        } else {
            updateOutsideMouseMonitors()
        }
    }

    private func setGlassRadius(_ radius: CGFloat, animated: Bool) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = glassView as? NSGlassEffectView
            if animated {
                glass?.animator().cornerRadius = radius
            } else {
                glass?.cornerRadius = radius
            }
            return
        }
        #endif
        let fromRadius = glassView.layer?.presentation()?.cornerRadius
            ?? glassView.layer?.cornerRadius
            ?? radius
        glassView.layer?.cornerRadius = radius
        if animated {
            let animation = CABasicAnimation(keyPath: "cornerRadius")
            animation.fromValue = fromRadius
            animation.toValue = radius
            animation.duration = IslandGeometryResolver.morphDuration
            animation.timingFunction = Self.criticallyDampedTiming
            glassView.layer?.add(animation, forKey: "HorizonLensCornerRadius")
        }
    }

    private var isPillGeometry: Bool {
        if case .topPillCutout = geometry { return true }
        return false
    }

    private var cutoutRect: CGRect? { geometry.cutoutRect }

    private func currentRestingFrame() -> CGRect {
        let useBezel = !geometry.isNotchless
            && app.islandState == .collapsed
            && app.settings.value(for: .useMatteBlackRestingNotch)
            && bezelPanel?.isVisible == true
        return useBezel ? bezelPanel?.frame ?? panel.frame : panel.frame
    }

    /// Screen-space union of the resting anchor, the current glass, and the vertical
    /// bridge between them. The extra horizontal padding forgiving diagonal travel.
    func corridorContains(_ point: CGPoint) -> Bool {
        let panelVisible = panel.isVisible
        let bezelVisible = bezelPanel?.isVisible == true
        if (panelVisible && panel.frame.contains(point))
            || (bezelVisible && (bezelPanel?.frame.contains(point) ?? false)) {
            return true
        }
        guard panelVisible || bezelVisible, let anchor = hoverAnchorRect else { return false }
        if anchor.contains(point) { return true }
        guard panelVisible else { return false }
        let panelFrame = panel.frame
        let bottom = min(anchor.minY, panelFrame.maxY)
        let top = max(anchor.minY, panelFrame.maxY)
        let minX = min(anchor.minX, panelFrame.minX) - IslandGeometryResolver.hoverBridgePadding
        let maxX = max(anchor.maxX, panelFrame.maxX) + IslandGeometryResolver.hoverBridgePadding
        let bridge = CGRect(
            x: minX,
            y: bottom,
            width: max(0, maxX - minX),
            height: max(0, top - bottom)
        )
        return bridge.contains(point)
    }

    private func scheduleCollapseIfNeeded() {
        collapseTask?.cancel()
        collapseTask = nil
        guard app.islandState == .expanded, app.islandActivationSource == .passiveHover else { return }
        collapseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(IslandGeometryResolver.collapseGrace * 1_000_000_000))
            } catch {
                return
            }
            guard let self, self.app.islandState == .expanded,
                  self.app.islandActivationSource == .passiveHover,
                  !self.corridorContains(NSEvent.mouseLocation) else { return }
            self.app.collapseIsland()
        }
    }

    private func handleMouseMoved() {
        if app.islandState == .expanded, app.islandActivationSource == .passiveHover {
            if corridorContains(NSEvent.mouseLocation) {
                collapseTask?.cancel()
                collapseTask = nil
            } else if collapseTask == nil {
                scheduleCollapseIfNeeded()
            }
        }
        guard app.settings.value(for: .islandAnchorScreenMode) == .active,
              app.islandState == .collapsed,
              !corridorContains(NSEvent.mouseLocation) else { return }
        let mouseScreen = Self.preferredScreen(mode: .active)
        guard let activeScreen, mouseScreen !== activeScreen else { return }
        displayCrossingTask?.cancel()
        cancelHover()
        displayCrossingTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
                return
            }
            self?.refreshGeometry()
            self?.refreshFullScreenCourtesy()
        }
    }

    private func installMouseMovedMonitors() {
        removeMouseMovedMonitors()
        let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.handleMouseMoved()
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            self?.handleMouseMoved()
        }
        mouseMovedMonitors = [local, global].compactMap { $0 }
    }

    private func removeMouseMovedMonitors() {
        for monitor in mouseMovedMonitors { NSEvent.removeMonitor(monitor) }
        mouseMovedMonitors.removeAll()
    }

    private func updateOutsideMouseMonitors() {
        guard app.islandState == .expanded else {
            removeOutsideMouseMonitors()
            return
        }
        guard outsideMouseMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleOutsideMouse(event)
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleOutsideMouse(event)
        }
        outsideMouseMonitors = [local, global].compactMap { $0 }
    }

    private func removeOutsideMouseMonitors() {
        for monitor in outsideMouseMonitors { NSEvent.removeMonitor(monitor) }
        outsideMouseMonitors.removeAll()
    }

    private func handleOutsideMouse(_ event: NSEvent) {
        let location = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        let insidePanel = panel.isVisible && panel.frame.contains(location)
        let insideBezel = bezelPanel?.isVisible == true && (bezelPanel?.frame.contains(location) ?? false)
        let insideStatusButton = statusButtonRect.contains(location)
        if !insidePanel && !insideBezel && !insideStatusButton {
            app.collapseIsland()
        }
        // Both monitors are passive: returning the original event lets the click reach
        // the document or the status button instead of consuming it.
    }

    private var statusButtonRect: CGRect {
        statusButtonRectProvider?() ?? .zero
    }

    private func refreshFullScreenCourtesy(apply: Bool = true) {
        guard let screen = activeScreen else { return }
        let hideSetting = app.settings.value(for: .hideIslandInFullScreen)
        let hidden = hideSetting && Self.isFullScreen(on: screen)
        if apply {
            setFullScreenCourtesyHidden(hidden)
        } else {
            fullScreenCourtesyHidden = hideSetting && app.islandState == .collapsed && hidden
        }
    }

    private static func isFullScreen(on screen: NSScreen) -> Bool {
        guard let displayID = displayIdentifier(for: screen) else { return false }
        let displayBounds = CGDisplayBounds(displayID)
        guard !displayBounds.isEmpty else { return false }
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return false }
        let systemOwners: Set<String> = [
            "Window Server", "Dock", "SystemUIServer", "Control Center",
            "Notification Center", "Spotlight"
        ]
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in windows {
            if let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == ownPID { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? -1
            guard layer == 0 else { continue }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 0
            guard alpha > 0.5 else { continue }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            if systemOwners.contains(owner) { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"],
                  let y = bounds["Y"],
                  let width = bounds["Width"],
                  let height = bounds["Height"] else { continue }
            let rect = CGRect(x: x, y: y, width: width, height: height)
            let covered = rect.intersection(displayBounds)
            if covered.width >= displayBounds.width - 1
                && covered.height >= displayBounds.height - 1 {
                return true
            }
        }
        return false
    }

    private func applyAccessibilityOptions() {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            (glassView as? NSGlassEffectView)?.tintColor = nil
            return
        }
        #endif
        if let visual = glassView as? NSVisualEffectView {
            visual.blendingMode = .behindWindow
            visual.material = Self.reduceTransparency ? .windowBackground : .hudWindow
            visual.layer?.backgroundColor = Self.reduceTransparency
                ? NSColor.windowBackgroundColor.cgColor
                : nil
        }
    }

    private static var criticallyDampedTiming: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.20, 0.80, 0.20, 1.0)
    }

    private static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    static func displayIdentifier(for screen: NSScreen?) -> CGDirectDisplayID? {
        guard let screen else { return nil }
        return screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static func preferredScreen(mode: IslandAnchorScreenMode = .active) -> NSScreen {
        let screens = NSScreen.screens
        let first = screens.first!
        switch mode {
        case .active:
            return screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? first
        case .builtIn:
            return screens.first { screen in
                guard let identifier = displayIdentifier(for: screen) else { return false }
                return CGDisplayIsBuiltin(identifier) != 0
            } ?? first
        case .primary:
            return first
        }
    }

    static func geometry(for screen: NSScreen) -> MacDisplayCutoutGeometry {
        let safeAreaTop = screen.safeAreaInsets.top
        let cutout: CGRect?
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            cutout = CGRect(
                x: left.maxX,
                y: screen.frame.maxY - safeAreaTop,
                width: max(0, right.minX - left.maxX),
                height: safeAreaTop
            )
        } else {
            cutout = nil
        }
        return IslandGeometryResolver.resolve(
            ScreenGeometryInput(
                screenRect: screen.frame,
                visibleFrame: screen.visibleFrame,
                safeAreaTop: safeAreaTop,
                auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
                auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
                cutoutRect: cutout
            )
        )
    }

    private func pin(_ view: NSView, to superview: NSView) {
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: superview.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: superview.trailingAnchor),
            view.topAnchor.constraint(equalTo: superview.topAnchor),
            view.bottomAnchor.constraint(equalTo: superview.bottomAnchor)
        ])
    }
}

final class IslandPanel: NSPanel {
    static let escapeNotification = NSNotification.Name("HorizonLensIslandEscape")

    weak var app: AppController?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.isARepeat && [36, 76, 53].contains(event.keyCode) { return }
        guard let state = app?.islandState else {
            super.keyDown(with: event)
            return
        }
        switch state {
        case .alert:
            switch event.keyCode {
            case 36, 76:
                app?.joinAlertFromUI()
            case 125, 126:
                // Arrow keys never replace an alert with agenda navigation.
                return
            case 53:
                NotificationCenter.default.post(name: Self.escapeNotification, object: self)
            default:
                super.keyDown(with: event)
            }
        case .expanded:
            switch event.keyCode {
            case 126, 125:
                app?.moveFocus(direction: event.keyCode == 126 ? -1 : 1)
            case 36, 76:
                app?.joinFocusedFromUI()
            case 53:
                NotificationCenter.default.post(name: Self.escapeNotification, object: self)
            default:
                super.keyDown(with: event)
            }
        case .collapsed, .settings:
            if event.keyCode == 53 {
                NotificationCenter.default.post(name: Self.escapeNotification, object: self)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        NotificationCenter.default.post(name: Self.escapeNotification, object: self)
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

class TrackingHostView: NSView {
    static let enteredNotification = NSNotification.Name("HorizonLensIslandPointerEntered")
    static let exitedNotification = NSNotification.Name("HorizonLensIslandPointerExited")

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        NotificationCenter.default.post(name: Self.enteredNotification, object: self)
    }

    override func mouseExited(with event: NSEvent) {
        NotificationCenter.default.post(name: Self.exitedNotification, object: self)
    }
}

final class NotchBezelView: TrackingHostView {
    var pill = false

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        let path = NSBezierPath()
        if pill {
            path.append(NSBezierPath(
                roundedRect: bounds,
                xRadius: bounds.height / 2,
                yRadius: bounds.height / 2
            ))
            path.fill()
            return
        }

        // One continuous path owns the complete matte shape. The top shoulders are
        // concave C¹-tangent cubic flares; the bottom corners remain convex fillets.
        let width = bounds.width
        let height = bounds.height
        let k: CGFloat = 0.5523
        let shoulder = min(10, height * 0.32)
        let bottom = min(12, height * 0.38)
        path.move(to: CGPoint(x: 0, y: height))
        path.curve(
            to: CGPoint(x: shoulder, y: height - shoulder),
            controlPoint1: CGPoint(x: shoulder * k, y: height),
            controlPoint2: CGPoint(x: shoulder, y: height - shoulder * (1 - k))
        )
        path.line(to: CGPoint(x: shoulder, y: bottom))
        path.curve(
            to: CGPoint(x: shoulder + bottom, y: 0),
            controlPoint1: CGPoint(x: shoulder, y: bottom * (1 - k)),
            controlPoint2: CGPoint(x: shoulder + bottom * (1 - k), y: 0)
        )
        path.line(to: CGPoint(x: width - shoulder - bottom, y: 0))
        path.curve(
            to: CGPoint(x: width - shoulder, y: bottom),
            controlPoint1: CGPoint(x: width - shoulder - bottom * (1 - k), y: 0),
            controlPoint2: CGPoint(x: width - shoulder, y: bottom * (1 - k))
        )
        path.line(to: CGPoint(x: width - shoulder, y: height - shoulder))
        path.curve(
            to: CGPoint(x: width, y: height),
            controlPoint1: CGPoint(x: width - shoulder, y: height - shoulder * (1 - k)),
            controlPoint2: CGPoint(x: width - shoulder * k, y: height)
        )
        path.close()
        path.fill()
    }
}

@MainActor
struct BezelRestingView: View {
    @ObservedObject var app: AppController
    let cutoutWidth: CGFloat
    let compact: Bool
    let shoulderInset: CGFloat

    init(
        app: AppController,
        cutoutWidth: CGFloat = 0,
        compact: Bool = false,
        shoulderInset: CGFloat = 0
    ) {
        self.app = app
        self.cutoutWidth = cutoutWidth
        self.compact = compact
        self.shoulderInset = shoulderInset
    }

    var body: some View {
        HStack(spacing: 8) {
            leadingStatus
                .frame(maxWidth: .infinity, alignment: .trailing)
                .clipped()
            // The physical camera housing is a dead zone: no glyph or text may enter it.
            Spacer(minLength: 0)
                .frame(width: cutoutWidth)
            trailingStatus
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
        }
        .foregroundStyle(Color.white)
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, shoulderInset + 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { app.expandIsland(source: .explicit) }
        .help(accessibilitySummary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityAddTraits(.isButton)
    }

    private var leadingStatus: some View {
        HStack(spacing: 5) {
            switch app.restingStatus {
            case .live:
                Circle().fill(Color.green).frame(width: 6.5, height: 6.5)
            case .soon, .issue:
                Circle().fill(Color.orange).frame(width: 6.5, height: 6.5)
            case .upcoming:
                Circle().fill(Color(NSColor.white).opacity(0.45)).frame(width: 6.5, height: 6.5)
            case .idle:
                Image(systemName: "calendar").accessibilityHidden(true)
            }
            if compact {
                Image(systemName: app.restingEvent?.meetingLink?.service == nil ? "calendar" : "video.fill")
                    .font(.system(size: 10))
                    .accessibilityHidden(true)
            } else {
                Text(statusServiceName)
                    .lineLimit(1)
            }
        }
    }

    private var trailingStatus: some View {
        Text(app.restingStatus == .idle || app.restingStatus == .issue ? "—" : app.restingCountdown)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
    }

    private var statusServiceName: String {
        switch app.restingStatus {
        case .idle: return "Clear"
        case .issue: return "Setup"
        default: return app.restingServiceName
        }
    }

    private var accessibilitySummary: String {
        if app.hasCalendarIssue { return "Horizon Lens, Setup" }
        guard let event = app.restingEvent else { return "Horizon Lens, Clear" }
        return "\(app.displayTitle(for: event)), \(app.focusStatusText(for: event))"
    }
}
