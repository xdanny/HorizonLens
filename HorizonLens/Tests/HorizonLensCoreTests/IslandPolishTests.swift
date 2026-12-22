import Foundation
import XCTest
@testable import HorizonLensCore

final class IslandPolishTests: XCTestCase {
    func testNotchBezelReserves185x32CutoutAndMatchesSafeAreaHeight() {
        let screen = Fixtures.rect(0, 0, 1512, 982)
        let visible = Fixtures.rect(0, 0, 1512, 954)
        let cutout = Fixtures.rect(663.5, 950, 185, 32)
        let left = Fixtures.rect(0, 950, 663.5, 32)
        let right = Fixtures.rect(848.5, 950, 663.5, 32)
        let geometry = IslandGeometryResolver.resolve(
            screenRect: screen,
            visibleFrame: visible,
            safeAreaTop: 32,
            auxiliaryTopLeftArea: left,
            auxiliaryTopRightArea: right,
            cutoutRect: cutout
        )
        guard case .bezelNotch = geometry else {
            return XCTFail("Expected a physical bezel notch")
        }
        let resting = IslandGeometryResolver.mountingFrame(
            for: geometry,
            state: .collapsed,
            screenRect: screen,
            auxiliaryTopLeftArea: left,
            auxiliaryTopRightArea: right,
            useMatteBlackRestingNotch: true
        )
        XCTAssertEqual(resting.frame.height, 32)
        XCTAssertEqual(resting.frame.midX, cutout.midX)
        XCTAssertEqual(resting.frame.maxY, cutout.maxY)
        XCTAssertGreaterThan(resting.frame.width, 185 + 2 * 48)
        XCTAssertEqual(resting.cutoutWidth, 185)
        XCTAssertGreaterThanOrEqual(resting.wingWidth, 48)

        let expanded = IslandGeometryResolver.mountingFrame(
            for: geometry,
            state: .expanded,
            screenRect: screen,
            auxiliaryTopLeftArea: left,
            auxiliaryTopRightArea: right,
            useMatteBlackRestingNotch: true
        )
        XCTAssertEqual(expanded.frame.maxY, cutout.minY - 8)
        XCTAssertEqual(expanded.size, IslandGeometryResolver.expandedSize)
    }

    func testPillCutoutSymmetricWingsAndMissingAuxFallback() {
        let screen = Fixtures.rect(0, 0, 1200, 800)
        let visible = Fixtures.rect(0, 0, 1200, 772)
        let cutout = Fixtures.rect(560, 768, 80, 32)
        let left = Fixtures.rect(0, 768, 560, 32)
        let right = Fixtures.rect(640, 768, 560, 32)
        let geometry = IslandGeometryResolver.resolve(
            screenRect: screen,
            visibleFrame: visible,
            safeAreaTop: 32,
            auxiliaryTopLeftArea: left,
            auxiliaryTopRightArea: right,
            cutoutRect: cutout
        )
        guard case .topPillCutout = geometry else {
            return XCTFail("Expected a top pill cutout")
        }
        let resting = IslandGeometryResolver.mountingFrame(
            for: geometry,
            state: .collapsed,
            screenRect: screen,
            auxiliaryTopLeftArea: left,
            auxiliaryTopRightArea: right,
            useMatteBlackRestingNotch: true
        )
        XCTAssertGreaterThanOrEqual(resting.wingWidth, 48)
        XCTAssertEqual(resting.frame.midX, cutout.midX)
        XCTAssertEqual(resting.frame.width, 80 + 2 * resting.wingWidth)

        let fallback = IslandGeometryResolver.mountingFrame(
            for: geometry,
            state: .collapsed,
            screenRect: screen,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil,
            useMatteBlackRestingNotch: true
        )
        XCTAssertEqual(fallback.size, IslandGeometryResolver.restingPillSize)
        XCTAssertEqual(fallback.outerRadius, 18)
        XCTAssertEqual(fallback.frame.maxY, cutout.minY - 6)

        let tightLeft = Fixtures.rect(0, 768, 30, 32)
        let tightRight = Fixtures.rect(1170, 768, 30, 32)
        let tight = IslandGeometryResolver.mountingFrame(
            for: geometry,
            state: .collapsed,
            screenRect: screen,
            auxiliaryTopLeftArea: tightLeft,
            auxiliaryTopRightArea: tightRight,
            useMatteBlackRestingNotch: true
        )
        XCTAssertEqual(tight.size, IslandGeometryResolver.restingPillSize)
    }

    func testConcentricRestingPillAndExpandedVerticalSum() {
        XCTAssertEqual(IslandGeometryResolver.restingPillSize.height, 36)
        XCTAssertEqual(IslandGeometryResolver.restingJoinHeight, 24)
        XCTAssertEqual(
            (IslandGeometryResolver.restingPillSize.height - IslandGeometryResolver.restingJoinHeight) / 2,
            IslandGeometryResolver.restingVerticalMargin
        )
        XCTAssertEqual(IslandGeometryResolver.expandedVerticalSum, 176)
        XCTAssertEqual(IslandGeometryResolver.expandedVerticalComponents, [14, 108, 5.5, 0.5, 6, 30, 12])
    }

    func testAdaptive12HourTimeWidthFits1159PM() {
        let width = IslandTextMetrics.localizedTimeColumnWidth(
            timeFormat: .twelveHour,
            locale: Locale(identifier: "en_US_POSIX")
        )
        let rendered = IslandTextMetrics.measuredWidth("11:59 PM", font: IslandTextMetrics.timeFont)
        XCTAssertGreaterThan(width, rendered)
        XCTAssertGreaterThanOrEqual(width, 50)
        let military = IslandTextMetrics.localizedTimeColumnWidth(
            timeFormat: .military,
            locale: Locale(identifier: "en_US_POSIX")
        )
        XCTAssertLessThan(military, width)
    }

    func testPass1ASettingsDefaults() {
        XCTAssertTrue(SettingsKey.islandHoverToExpand.defaultValue)
        XCTAssertEqual(SettingsKey.islandHoverDelayMs.defaultValue, 180)
        XCTAssertTrue(SettingsKey.hideIslandInFullScreen.defaultValue)
        XCTAssertFalse(SettingsKey.showFloatingPillOnNotchlessDisplays.defaultValue)
        XCTAssertEqual(SettingsKey.alertPresentationStyle.defaultValue, .island)
    }

    func testNotchlessAnchorXPositionsUnderStatusButtonAndClampsToScreenEdges() {
        let screen = Fixtures.rect(0, 0, 2560, 1440)
        let notchless = MacDisplayCutoutGeometry.notchlessDisplay(menuBarHeight: 28)

        // Centered under a status button with room on both sides.
        let midAnchored = IslandGeometryResolver.mountingFrame(
            for: notchless,
            state: .expanded,
            screenRect: screen,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil,
            useMatteBlackRestingNotch: true,
            anchorX: 1800
        )
        XCTAssertEqual(midAnchored.frame.midX, 1800, accuracy: 0.5)
        XCTAssertEqual(midAnchored.frame.maxY, 1440 - 28 - IslandGeometryResolver.floatingGlassGap, accuracy: 0.5)

        // Right-edge status button clamps with 12 pt trailing margin.
        let rightAnchored = IslandGeometryResolver.mountingFrame(
            for: notchless,
            state: .expanded,
            screenRect: screen,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil,
            useMatteBlackRestingNotch: true,
            anchorX: 2490
        )
        XCTAssertEqual(rightAnchored.frame.maxX, 2560 - 12, accuracy: 0.5)

        // Left-edge status button clamps with 12 pt leading margin.
        let leftAnchored = IslandGeometryResolver.mountingFrame(
            for: notchless,
            state: .expanded,
            screenRect: screen,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil,
            useMatteBlackRestingNotch: true,
            anchorX: 60
        )
        XCTAssertEqual(leftAnchored.frame.minX, 12, accuracy: 0.5)

        // Notched MacBooks always anchor to the physical notch, ignoring anchorX.
        let cutout = Fixtures.rect(660, 944, 192, 38)
        let notched = MacDisplayCutoutGeometry.bezelNotch(cutoutRect: cutout, menuBarHeight: 38)
        let notchedExpanded = IslandGeometryResolver.mountingFrame(
            for: notched,
            state: .expanded,
            screenRect: Fixtures.rect(0, 0, 1512, 982),
            auxiliaryTopLeftArea: Fixtures.rect(0, 944, 660, 38),
            auxiliaryTopRightArea: Fixtures.rect(852, 944, 660, 38),
            useMatteBlackRestingNotch: true,
            anchorX: 1400
        )
        XCTAssertEqual(notchedExpanded.frame.midX, cutout.midX, accuracy: 0.5)
    }
}
