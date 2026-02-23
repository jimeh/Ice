//
//  ScreenGeometry.swift
//  Ice
//

import Cocoa

/// Pure geometry calculations for menu bar item classification.
/// No mutable state, no side effects — all methods are deterministic
/// given the same inputs.
struct ScreenGeometry {
    /// Tuning constants for notch overlap detection and placement.
    enum Constants {
        /// Horizontal expansion applied to each side of the notch
        /// frame before overlap testing. Accounts for sub-pixel
        /// rendering and antialiasing near the notch boundary.
        static let notchHorizontalTolerance: CGFloat = 6

        /// Minimum absolute overlap width (pt) required before an
        /// item is classified as notch-occluded.
        static let notchMinimumOverlapWidth: CGFloat = 8

        /// Minimum fraction of an item's width that must overlap
        /// the notch range.
        static let notchMinimumOverlapFraction: CGFloat = 0.55

        /// Padding between the notch's trailing edge and the
        /// leftmost allowed position for a temporarily shown item.
        static let notchTrailingPadding: CGFloat = 30

        /// Final padding added to the computed left boundary.
        static let placementEdgePadding: CGFloat = 8

        /// Fallback width estimate for the app menu area when
        /// AX queries fail.
        static let appMenuFallbackWidth: CGFloat = 200
    }

    /// Notch geometry for a specific screen.
    struct NotchGeometry {
        let frame: CGRect

        /// Notch horizontal range expanded by tolerance.
        var tolerantRange: ClosedRange<CGFloat> {
            let minX = frame.minX - Constants.notchHorizontalTolerance
            let maxX = frame.maxX + Constants.notchHorizontalTolerance
            return minX...maxX
        }

        /// Horizontal overlap width between an item and the
        /// tolerant notch range.
        func overlapWidth(for itemBounds: CGRect) -> CGFloat {
            max(
                0,
                min(itemBounds.maxX, tolerantRange.upperBound) -
                    max(itemBounds.minX, tolerantRange.lowerBound)
            )
        }

        /// Whether the item is meaningfully occluded by the notch.
        /// Requires both minimum overlap AND center-under-notch.
        func occludes(_ itemBounds: CGRect) -> Bool {
            let overlap = overlapWidth(for: itemBounds)
            guard overlap > 0 else { return false }
            let required = max(
                Constants.notchMinimumOverlapWidth,
                itemBounds.width * Constants.notchMinimumOverlapFraction
            )
            let centerBehind = itemBounds.midX > tolerantRange.lowerBound
                && itemBounds.midX < tolerantRange.upperBound
            return overlap >= required && centerBehind
        }
    }

    let notch: NotchGeometry?

    /// Direct init for testing and callers that already have geometry.
    init(notch: NotchGeometry?) {
        self.notch = notch
    }

    /// Convenience init from a screen (used in production).
    init(screen: NSScreen) {
        self.notch = screen.frameOfNotch.map(NotchGeometry.init)
    }

    /// Classifies whether a visible-section item is off-screen.
    func isOffScreen(
        isOnScreen: Bool,
        itemBounds: CGRect
    ) -> Bool {
        if !isOnScreen { return true }
        if let notch, notch.occludes(itemBounds) { return true }
        return false
    }

    /// Computes the minimum X position for a temporarily shown
    /// item's left edge.
    func temporaryShowLeftBoundary(for screen: NSScreen) -> CGFloat {
        var boundary: CGFloat
        if let applicationMenuFrame = screen.getApplicationMenuFrame() {
            boundary = applicationMenuFrame.maxX
        } else {
            let displayBounds = CGDisplayBounds(screen.displayID)
            boundary = displayBounds.origin.x + Constants.appMenuFallbackWidth
        }
        if let notch {
            boundary = max(
                boundary,
                notch.frame.maxX + Constants.notchTrailingPadding
            )
        }
        return boundary + Constants.placementEdgePadding
    }
}
