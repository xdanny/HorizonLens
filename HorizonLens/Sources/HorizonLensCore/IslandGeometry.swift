import Foundation

private extension CGRect {
    var rawMinX: CGFloat { origin.x }
    var rawMaxX: CGFloat { origin.x + size.width }
    var rawMinY: CGFloat { origin.y }
    var rawMaxY: CGFloat { origin.y + size.height }
    var rawMidX: CGFloat { origin.x + size.width / 2 }
    var rawWidth: CGFloat { size.width }
    var rawHeight: CGFloat { size.height }
}

private func makeRect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
    CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
}

private func rectsEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
    lhs.origin.x == rhs.origin.x && lhs.origin.y == rhs.origin.y
        && lhs.size.width == rhs.size.width && lhs.size.height == rhs.size.height
}

/// The intent with which the Island was opened. In particular, passive hover is not an
/// authorization to take keyboard focus.
public enum IslandActivationSource: Equatable, Sendable {
    case passiveHover
    case explicit
    case alert
}

public enum IslandState: Equatable, Sendable {
    case collapsed
    case expanded
    case alert
    case settings
}

/// A semantic summary shared by the resting pill and the matte bezel.
public enum RestingStatus: Equatable, Sendable {
    case live(service: String, remaining: String)
    case soon(service: String, countdown: String)
    case upcoming(service: String, countdown: String)
    case idle
    case issue
}

public enum MacDisplayCutoutGeometry: Equatable, Sendable {
    case bezelNotch(cutoutRect: CGRect, menuBarHeight: CGFloat)
    case topPillCutout(cutoutRect: CGRect, menuBarHeight: CGFloat)
    case notchlessDisplay(menuBarHeight: CGFloat)

    public var cutoutRect: CGRect? {
        switch self {
        case .bezelNotch(let rect, _), .topPillCutout(let rect, _): return rect
        case .notchlessDisplay: return nil
        }
    }

    public var menuBarHeight: CGFloat {
        switch self {
        case .bezelNotch(_, let height), .topPillCutout(_, let height), .notchlessDisplay(let height):
            return height
        }
    }

    public var isNotchless: Bool {
        if case .notchlessDisplay = self { return true }
        return false
    }

    public static func == (lhs: MacDisplayCutoutGeometry, rhs: MacDisplayCutoutGeometry) -> Bool {
        switch (lhs, rhs) {
        case let (.bezelNotch(lr, lh), .bezelNotch(rr, rh)),
             let (.topPillCutout(lr, lh), .topPillCutout(rr, rh)):
            return rectsEqual(lr, rr) && lh == rh
        case let (.notchlessDisplay(lh), .notchlessDisplay(rh)):
            return lh == rh
        default:
            return false
        }
    }
}

public struct ScreenGeometryInput: Sendable {
    public let screenRect: CGRect
    public let visibleFrame: CGRect
    public let safeAreaTop: CGFloat
    public let auxiliaryTopLeftArea: CGRect?
    public let auxiliaryTopRightArea: CGRect?
    /// When supplied by the host, this is the measured physical camera cutout. It takes
    /// precedence over inferring a cutout from the two auxiliary menu-bar rectangles.
    public let cutoutRect: CGRect?

    public init(
        screenRect: CGRect,
        visibleFrame: CGRect,
        safeAreaTop: CGFloat,
        auxiliaryTopLeftArea: CGRect? = nil,
        auxiliaryTopRightArea: CGRect? = nil,
        cutoutRect: CGRect? = nil
    ) {
        self.screenRect = screenRect
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeftArea = auxiliaryTopLeftArea
        self.auxiliaryTopRightArea = auxiliaryTopRightArea
        self.cutoutRect = cutoutRect
    }
}

public struct IslandMountingFrame: Equatable, Sendable {
    public let frame: CGRect
    public let outerRadius: CGFloat
    public let innerRadius: CGFloat
    public let padding: CGFloat
    /// True when the available auxiliary area is too tight for the full text treatment.
    public let compact: Bool
    /// The unobstructed physical cutout width, when one is known.
    public let cutoutWidth: CGFloat
    /// The symmetric content wing allocated on each side of the cutout.
    public let wingWidth: CGFloat

    public init(
        frame: CGRect,
        outerRadius: CGFloat,
        padding: CGFloat,
        compact: Bool = false,
        cutoutWidth: CGFloat = 0,
        wingWidth: CGFloat = 0
    ) {
        self.frame = frame
        self.outerRadius = outerRadius
        self.padding = padding
        self.innerRadius = IslandGeometryResolver.concentricRadius(
            outerRadius: outerRadius,
            padding: padding
        )
        self.compact = compact
        self.cutoutWidth = cutoutWidth
        self.wingWidth = wingWidth
    }

    public var size: CGSize { frame.size }

    public static func == (lhs: IslandMountingFrame, rhs: IslandMountingFrame) -> Bool {
        rectsEqual(lhs.frame, rhs.frame)
            && lhs.outerRadius == rhs.outerRadius
            && lhs.innerRadius == rhs.innerRadius
            && lhs.padding == rhs.padding
            && lhs.compact == rhs.compact
            && lhs.cutoutWidth == rhs.cutoutWidth
            && lhs.wingWidth == rhs.wingWidth
    }
}

public enum IslandGeometryResolver {
    public static let restingPillSize = CGSize(width: 316, height: 36)
    public static let restingPillRadius: CGFloat = 18
    public static let restingJoinHeight: CGFloat = 24
    public static let restingVerticalMargin: CGFloat = 6
    public static let expandedSize = CGSize(width: 576, height: 176)
    public static let alertSize = CGSize(width: 436, height: 108)
    public static let expandedRadius: CGFloat = 28
    public static let alertRadius: CGFloat = 26
    public static let notchGlassGap: CGFloat = 8
    public static let floatingGlassGap: CGFloat = 6
    public static let morphDuration: TimeInterval = 0.34
    public static let reduceMotionDuration: TimeInterval = 0.12
    public static let collapseGrace: TimeInterval = 0.36
    public static let hoverBridgePadding: CGFloat = 12

    /// 14 + 108 + 5.5 + 0.5 + 6 + 30 + 12 = 176 pt.
    public static let expandedVerticalComponents: [CGFloat] = [14, 108, 5.5, 0.5, 6, 30, 12]
    public static let expandedInteriorPaddings: [CGFloat] = [14, 16, 12]
    public static let alertInteriorPaddings: [CGFloat] = [14, 16, 12]

    public static var expandedVerticalSum: CGFloat {
        expandedVerticalComponents.reduce(0, +)
    }

    public static func resolve(_ input: ScreenGeometryInput) -> MacDisplayCutoutGeometry {
        let menuBarHeight = resolvedMenuBarHeight(input)
        guard input.safeAreaTop > 0 else {
            return .notchlessDisplay(menuBarHeight: menuBarHeight)
        }

        let cutout: CGRect
        if let measured = input.cutoutRect, measured.rawWidth > 0, measured.rawHeight > 0 {
            cutout = measured
        } else if let left = input.auxiliaryTopLeftArea, let right = input.auxiliaryTopRightArea {
            let leftMaxX = left.rawMaxX
            let rightMinX = right.rawMinX
            let width = max(0, rightMinX - leftMaxX)
            cutout = makeRect(
                x: leftMaxX,
                y: input.screenRect.rawMaxY - input.safeAreaTop,
                width: width,
                height: input.safeAreaTop
            )
        } else {
            // Keep the vertical safe-area anchor even when the host cannot provide a
            // measured cutout. A zero-width cutout selects the floating-pill fallback.
            cutout = makeRect(
                x: input.screenRect.rawMidX,
                y: input.screenRect.rawMaxY - input.safeAreaTop,
                width: 0,
                height: input.safeAreaTop
            )
        }

        if cutout.rawWidth > 0 && cutout.rawWidth <= 96 {
            return .topPillCutout(cutoutRect: cutout, menuBarHeight: menuBarHeight)
        }
        return .bezelNotch(cutoutRect: cutout, menuBarHeight: menuBarHeight)
    }

    public static func resolve(
        screenRect: CGRect,
        visibleFrame: CGRect,
        safeAreaTop: CGFloat,
        auxiliaryTopLeftArea: CGRect? = nil,
        auxiliaryTopRightArea: CGRect? = nil,
        cutoutRect: CGRect? = nil
    ) -> MacDisplayCutoutGeometry {
        resolve(ScreenGeometryInput(
            screenRect: screenRect,
            visibleFrame: visibleFrame,
            safeAreaTop: safeAreaTop,
            auxiliaryTopLeftArea: auxiliaryTopLeftArea,
            auxiliaryTopRightArea: auxiliaryTopRightArea,
            cutoutRect: cutoutRect
        ))
    }

    public static func concentricRadius(outerRadius: CGFloat, padding: CGFloat) -> CGFloat {
        max(0, outerRadius - padding)
    }

    public static func innerRadius(outerRadius: CGFloat, padding: CGFloat) -> CGFloat {
        concentricRadius(outerRadius: outerRadius, padding: padding)
    }

    public static func interiorRadii(outerRadius: CGFloat, paddings: [CGFloat]) -> [CGFloat] {
        paddings.map { concentricRadius(outerRadius: outerRadius, padding: $0) }
    }

    /// Option 3 mounting frames. This compatibility entry point retains the original
    /// inferred-geometry behavior. Hardware-aware callers should use the overload below
    /// so explicit missing auxiliary bounds and the matte-notch preference can select
    /// the floating pill.
    public static func mountingFrame(
        for geometry: MacDisplayCutoutGeometry,
        state: IslandState,
        screenRect: CGRect
    ) -> IslandMountingFrame {
        mountingFrame(
            for: geometry,
            state: state,
            screenRect: screenRect,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil,
            useMatteBlackRestingNotch: true,
            honorAuxiliaryFallback: false,
            leftContentWidth: 52,
            rightContentWidth: 52
        )
    }

    /// Hardware-aware mounting calculation. The center cutout is never included in a
    /// wing's content width; both wings receive exactly the same allocation.
    public static func mountingFrame(
        for geometry: MacDisplayCutoutGeometry,
        state: IslandState,
        screenRect: CGRect,
        auxiliaryTopLeftArea: CGRect?,
        auxiliaryTopRightArea: CGRect?,
        useMatteBlackRestingNotch: Bool,
        leftContentWidth: CGFloat = 52,
        rightContentWidth: CGFloat = 52,
        anchorX: CGFloat? = nil
    ) -> IslandMountingFrame {
        mountingFrame(
            for: geometry,
            state: state,
            screenRect: screenRect,
            auxiliaryTopLeftArea: auxiliaryTopLeftArea,
            auxiliaryTopRightArea: auxiliaryTopRightArea,
            useMatteBlackRestingNotch: useMatteBlackRestingNotch,
            honorAuxiliaryFallback: true,
            leftContentWidth: leftContentWidth,
            rightContentWidth: rightContentWidth,
            anchorX: anchorX
        )
    }

    private static func mountingFrame(
        for geometry: MacDisplayCutoutGeometry,
        state: IslandState,
        screenRect: CGRect,
        auxiliaryTopLeftArea: CGRect?,
        auxiliaryTopRightArea: CGRect?,
        useMatteBlackRestingNotch: Bool,
        honorAuxiliaryFallback: Bool,
        leftContentWidth: CGFloat,
        rightContentWidth: CGFloat,
        anchorX: CGFloat? = nil
    ) -> IslandMountingFrame {
        let menuBarBottom = screenRect.rawMaxY - geometry.menuBarHeight
        let cutout = geometry.cutoutRect

        if state == .settings {
            return centeredFrame(
                size: CGSize(width: 600, height: 360),
                in: screenRect,
                maxY: menuBarBottom - 6,
                outerRadius: 20,
                padding: 8
            )
        }

        if state == .collapsed {
            let missingAuxiliary = honorAuxiliaryFallback
                && (auxiliaryTopLeftArea == nil || auxiliaryTopRightArea == nil)
            let shouldFloat = geometry.isNotchless
                || (honorAuxiliaryFallback && (!useMatteBlackRestingNotch || missingAuxiliary))
                || (cutout?.rawWidth ?? 0) <= 0
            if shouldFloat {
                let anchor = cutout ?? makeRect(
                    x: screenRect.rawMidX,
                    y: menuBarBottom,
                    width: 0,
                    height: 0
                )
                let maxY = cutout == nil ? menuBarBottom - floatingGlassGap : anchor.rawMinY - floatingGlassGap
                return centeredFrame(
                    size: restingPillSize,
                    in: screenRect,
                    maxY: maxY,
                    outerRadius: restingPillRadius,
                    padding: restingVerticalMargin,
                    centerX: cutout.map { $0.rawMidX } ?? screenRect.rawMidX
                )
            }

            guard let cutout else {
                return centeredFrame(
                    size: restingPillSize,
                    in: screenRect,
                    maxY: menuBarBottom - floatingGlassGap,
                    outerRadius: restingPillRadius,
                    padding: restingVerticalMargin
                )
            }

            let innerClearance: CGFloat = 18
            let neededWing = max(48, ceil(max(leftContentWidth, rightContentWidth)) + innerClearance)
            var wingTotal = neededWing
            var compact = false
            if let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea {
                // Each wing must fit its own auxiliary region with 12 pt outer clearance
                // and 8 pt inner cutout clearance. If even the compact 48 pt wing cannot
                // fit, use the floating pill rather than overlapping menu-bar items.
                let leftRoom = min(
                    left.rawWidth,
                    max(0, cutout.rawMinX - screenRect.rawMinX)
                ) - 24
                let rightRoom = min(
                    right.rawWidth,
                    max(0, screenRect.rawMaxX - cutout.rawMaxX)
                ) - 24
                let available = min(leftRoom, rightRoom)
                if honorAuxiliaryFallback && available < 48 {
                    return centeredFrame(
                        size: restingPillSize,
                        in: screenRect,
                        maxY: cutout.rawMinY - floatingGlassGap,
                        outerRadius: restingPillRadius,
                        padding: restingVerticalMargin,
                        centerX: cutout.rawMidX
                    )
                }
                compact = neededWing > available
                wingTotal = compact ? max(48, available) : neededWing
            }
            let shoulderRadius = min(10, cutout.rawHeight * 0.32)

            switch geometry {
            case .bezelNotch:
                let width = cutout.rawWidth + 2 * (wingTotal + shoulderRadius)
                let height = cutout.rawHeight
                return IslandMountingFrame(
                    frame: makeRect(
                        x: cutout.rawMidX - width / 2,
                        y: cutout.rawMaxY - height,
                        width: width,
                        height: height
                    ),
                    outerRadius: min(12, height * 0.38),
                    padding: 6,
                    compact: compact,
                    cutoutWidth: cutout.rawWidth,
                    wingWidth: wingTotal
                )
            case .topPillCutout:
                let height = max(24, cutout.rawHeight)
                let width = cutout.rawWidth + 2 * wingTotal
                return IslandMountingFrame(
                    frame: makeRect(
                        x: cutout.rawMidX - width / 2,
                        y: cutout.rawMaxY - height,
                        width: width,
                        height: height
                    ),
                    outerRadius: height / 2,
                    padding: 6,
                    compact: compact,
                    cutoutWidth: cutout.rawWidth,
                    wingWidth: wingTotal
                )
            case .notchlessDisplay:
                break
            }
        }

        let size = state == .expanded ? expandedSize : alertSize
        let radius = state == .expanded ? expandedRadius : alertRadius
        let gap = cutout == nil ? floatingGlassGap : notchGlassGap
        let maxY = cutout.map { $0.rawMinY - gap } ?? (menuBarBottom - gap)
        let preferredCenterX = cutout?.rawMidX ?? anchorX ?? screenRect.rawMidX
        return centeredFrame(
            size: size,
            in: screenRect,
            maxY: maxY,
            outerRadius: radius,
            padding: 14,
            centerX: preferredCenterX,
            clampToScreen: cutout == nil && anchorX != nil,
            cutoutWidth: cutout?.rawWidth ?? 0
        )
    }

    private static func resolvedMenuBarHeight(_ input: ScreenGeometryInput) -> CGFloat {
        let height = input.screenRect.rawMaxY - input.visibleFrame.rawMaxY
        guard input.visibleFrame.rawHeight > 0,
              height.isFinite,
              height > 0,
              height <= input.screenRect.rawHeight else {
            return 28
        }
        return height
    }

    private static func centeredFrame(
        size: CGSize,
        in screenRect: CGRect,
        maxY: CGFloat,
        outerRadius: CGFloat,
        padding: CGFloat,
        centerX: CGFloat? = nil,
        clampToScreen: Bool = false,
        cutoutWidth: CGFloat = 0
    ) -> IslandMountingFrame {
        let anchorX = centerX ?? screenRect.rawMidX
        var x = anchorX - size.width / 2
        if clampToScreen {
            let margin: CGFloat = 12
            let minX = screenRect.rawMinX + margin
            let maxX = max(minX, screenRect.rawMaxX - margin - size.width)
            x = min(max(x, minX), maxX)
        }
        return IslandMountingFrame(
            frame: makeRect(
                x: x,
                y: maxY - size.height,
                width: size.width,
                height: size.height
            ),
            outerRadius: outerRadius,
            padding: padding,
            cutoutWidth: cutoutWidth
        )
    }
}
