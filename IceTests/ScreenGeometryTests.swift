//
//  ScreenGeometryTests.swift
//  Ice
//

import CoreGraphics
import Testing

@testable import Ice

// MARK: - NotchGeometry Tests

@Suite("NotchGeometry")
struct NotchGeometryTests {
    let notch = ScreenGeometry.NotchGeometry(
        frame: CGRect(x: 100, y: 0, width: 200, height: 32)
    )

    @Test func tolerantRange() {
        #expect(notch.tolerantRange == 94...306)
    }

    @Test func overlapWidthFullyInside() {
        let bounds = CGRect(x: 150, y: 0, width: 50, height: 24)
        #expect(notch.overlapWidth(for: bounds) == 50)
    }

    @Test func overlapWidthPartialLeft() {
        let bounds = CGRect(x: 80, y: 0, width: 30, height: 24)
        let expected: CGFloat = min(110, 306) - max(80, 94)
        #expect(notch.overlapWidth(for: bounds) == expected)
    }

    @Test func overlapWidthPartialRight() {
        let bounds = CGRect(x: 290, y: 0, width: 30, height: 24)
        let expected: CGFloat = min(320, 306) - max(290, 94)
        #expect(notch.overlapWidth(for: bounds) == expected)
    }

    @Test func overlapWidthCompletelyOutside() {
        let bounds = CGRect(x: 400, y: 0, width: 50, height: 24)
        #expect(notch.overlapWidth(for: bounds) == 0)
    }

    @Test func overlapWidthTouchingEdge() {
        let bounds = CGRect(x: 306, y: 0, width: 50, height: 24)
        #expect(notch.overlapWidth(for: bounds) == 0)
    }

    @Test func occludesCenterInsideWithSufficientOverlap() {
        let bounds = CGRect(x: 180, y: 0, width: 40, height: 24)
        #expect(notch.occludes(bounds))
    }

    @Test func occludesNotWhenOverlapBelowMinimumWidth() {
        let bounds = CGRect(x: 90, y: 0, width: 10, height: 24)
        #expect(!notch.occludes(bounds))
    }

    @Test func occludesNotWhenOverlapBelowFraction() {
        let bounds = CGRect(x: 50, y: 0, width: 100, height: 24)
        let overlap = notch.overlapWidth(
            for: CGRect(x: 50, y: 0, width: 100, height: 24)
        )
        let required = max(8, 100 * 0.55)
        let centerInRange = 100 > 94 && 100 < 306
        let expected = overlap >= required && centerInRange
        #expect(notch.occludes(bounds) == expected)
    }

    @Test func occludesNotWhenCenterOutside() {
        let bounds = CGRect(x: 60, y: 0, width: 40, height: 24)
        #expect(!notch.occludes(bounds))
    }

    @Test func occludesNarrowItemFullyUnder() {
        let bounds = CGRect(x: 190, y: 0, width: 14, height: 24)
        #expect(notch.occludes(bounds))
    }

    @Test func occludesNotForWideItemBarelyClipping() {
        let bounds = CGRect(x: 280, y: 0, width: 210, height: 24)
        #expect(!notch.occludes(bounds))
    }

    @Test(arguments: [
        (x: 170.0, width: 20.0, expected: true),
        (x: 0.0, width: 10.0, expected: false),
        (x: 310.0, width: 30.0, expected: false),
        (x: 93.0, width: 2.0, expected: false),
        (x: 200.0, width: 100.0, expected: true),
    ])
    func occludesBoundaryThresholds(
        x: Double,
        width: Double,
        expected: Bool
    ) {
        let bounds = CGRect(x: x, y: 0, width: width, height: 24)
        #expect(notch.occludes(bounds) == expected)
    }
}

// MARK: - ScreenGeometry.isOffScreen Tests

@Suite("ScreenGeometry.isOffScreen")
struct ScreenGeometryIsOffScreenTests {
    @Test func offScreenWhenNotOnScreenNoNotch() {
        let geometry = ScreenGeometry(notch: nil)
        let bounds = CGRect(x: 100, y: 0, width: 30, height: 24)
        #expect(geometry.isOffScreen(isOnScreen: false, itemBounds: bounds))
    }

    @Test func onScreenWhenOnScreenNoNotch() {
        let geometry = ScreenGeometry(notch: nil)
        let bounds = CGRect(x: 100, y: 0, width: 30, height: 24)
        #expect(!geometry.isOffScreen(isOnScreen: true, itemBounds: bounds))
    }

    @Test func onScreenWithNotchNotOccluded() {
        let notch = ScreenGeometry.NotchGeometry(
            frame: CGRect(x: 100, y: 0, width: 200, height: 32)
        )
        let geometry = ScreenGeometry(notch: notch)
        let bounds = CGRect(x: 400, y: 0, width: 30, height: 24)
        #expect(!geometry.isOffScreen(isOnScreen: true, itemBounds: bounds))
    }

    @Test func onScreenWithNotchOccluded() {
        let notch = ScreenGeometry.NotchGeometry(
            frame: CGRect(x: 100, y: 0, width: 200, height: 32)
        )
        let geometry = ScreenGeometry(notch: notch)
        let bounds = CGRect(x: 180, y: 0, width: 40, height: 24)
        #expect(geometry.isOffScreen(isOnScreen: true, itemBounds: bounds))
    }

    @Test func offScreenWithNotchOccluded() {
        let notch = ScreenGeometry.NotchGeometry(
            frame: CGRect(x: 100, y: 0, width: 200, height: 32)
        )
        let geometry = ScreenGeometry(notch: notch)
        let bounds = CGRect(x: 180, y: 0, width: 40, height: 24)
        #expect(geometry.isOffScreen(isOnScreen: false, itemBounds: bounds))
    }
}
