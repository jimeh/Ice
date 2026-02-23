//
//  OffScreenVisibilityClassifier.swift
//  Ice
//

import Cocoa

/// Evidence captured when an item is classified as notch-occluded.
struct NotchOcclusionEvidence: Equatable {
    /// Notch horizontal range after applying tolerance.
    let notchRange: ClosedRange<CGFloat>

    /// Horizontal overlap width between item and notch range.
    let overlapWidth: CGFloat

    /// Required overlap width for the item to be considered occluded.
    let requiredOverlap: CGFloat
}

/// Reasons why a visible menu bar item is considered off-screen.
enum MenuBarItemOffScreenReason: Equatable {
    /// macOS reports the item's window as not on screen.
    case systemReportedNotOnScreen

    /// The item significantly overlaps the notch.
    case notchOccluded(NotchOcclusionEvidence)
}

/// Visibility classification for a menu bar item in the visible section.
enum OffScreenVisibilityClassification: Equatable {
    /// The item is actively visible in the menu bar.
    case onScreen

    /// The item is in the visible section, but not actively visible.
    case offScreen(MenuBarItemOffScreenReason)

    /// Returns whether the item is classified as off-screen.
    var isOffScreen: Bool {
        if case .offScreen = self {
            return true
        }
        return false
    }
}

/// Classifies whether a visible menu bar item is on-screen or off-screen.
struct OffScreenVisibilityClassifier {
    /// Heuristics used for notch overlap classification.
    let heuristics: NotchOcclusionHeuristics

    /// Creates a classifier with the given heuristics.
    init(heuristics: NotchOcclusionHeuristics = .init()) {
        self.heuristics = heuristics
    }

    /// Returns notch horizontal range expanded by tolerance, if available.
    func notchHorizontalRange(
        frameOfNotch: CGRect?
    ) -> ClosedRange<CGFloat>? {
        guard let frameOfNotch else {
            return nil
        }
        let minX = frameOfNotch.minX - heuristics.horizontalTolerance
        let maxX = frameOfNotch.maxX + heuristics.horizontalTolerance
        return minX...maxX
    }

    /// Returns horizontal overlap width between item and notch range.
    func notchOverlapWidth(
        itemBounds: CGRect,
        frameOfNotch: CGRect?
    ) -> CGFloat {
        guard let notchRange = notchHorizontalRange(frameOfNotch: frameOfNotch) else {
            return 0
        }
        return max(
            0,
            min(itemBounds.maxX, notchRange.upperBound) -
                max(itemBounds.minX, notchRange.lowerBound)
        )
    }

    /// Returns notch occlusion evidence when the item overlaps the notch enough
    /// to be treated as off-screen.
    func notchOcclusionEvidence(
        itemBounds: CGRect,
        frameOfNotch: CGRect?
    ) -> NotchOcclusionEvidence? {
        guard let notchRange = notchHorizontalRange(frameOfNotch: frameOfNotch) else {
            return nil
        }

        let overlapWidth = notchOverlapWidth(
            itemBounds: itemBounds,
            frameOfNotch: frameOfNotch
        )
        guard overlapWidth > 0 else {
            return nil
        }

        let requiredOverlap = max(
            heuristics.minimumOverlapWidth,
            itemBounds.width * heuristics.minimumOverlapFraction
        )
        let isItemCenterBehindNotch = itemBounds.midX > notchRange.lowerBound &&
            itemBounds.midX < notchRange.upperBound

        guard overlapWidth >= requiredOverlap, isItemCenterBehindNotch else {
            return nil
        }

        return NotchOcclusionEvidence(
            notchRange: notchRange,
            overlapWidth: overlapWidth,
            requiredOverlap: requiredOverlap
        )
    }

    /// Returns whether the item significantly overlaps the notch.
    func overlapsNotchHorizontally(
        itemBounds: CGRect,
        frameOfNotch: CGRect?
    ) -> Bool {
        notchOcclusionEvidence(itemBounds: itemBounds, frameOfNotch: frameOfNotch) != nil
    }

    /// Classifies a visible-section item as on-screen or off-screen.
    func classify(
        item: MenuBarItem,
        itemBounds: CGRect,
        frameOfNotch: CGRect?
    ) -> OffScreenVisibilityClassification {
        if !item.isOnScreen {
            return .offScreen(.systemReportedNotOnScreen)
        }
        if let evidence = notchOcclusionEvidence(
            itemBounds: itemBounds,
            frameOfNotch: frameOfNotch
        ) {
            return .offScreen(.notchOccluded(evidence))
        }
        return .onScreen
    }
}
