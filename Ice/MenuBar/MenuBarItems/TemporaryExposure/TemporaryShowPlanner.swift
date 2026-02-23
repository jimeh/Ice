//
//  TemporaryShowPlanner.swift
//  Ice
//

import Cocoa

/// Planned placement for temporarily showing a menu bar item.
struct TemporaryShowPlan: Equatable {
    /// Relative placement to apply to the chosen anchor.
    enum Placement: Equatable {
        /// Place the item to the left of the anchor.
        case leftOf

        /// Place the item to the right of the anchor.
        case rightOf
    }

    /// Tag of the chosen anchor item.
    let anchorTag: MenuBarItemTag

    /// Relative placement to the chosen anchor.
    let placement: Placement

    /// Computed minimum x-boundary for temporary placement.
    let leftBoundary: CGFloat
}

/// Computes temporary-show placement plans for menu bar items.
struct TemporaryShowPlanner {
    /// Left-edge fallback when the application menu frame is unavailable.
    private let applicationMenuFallbackInset: CGFloat = 200

    /// Additional clearance to the right of a notch.
    private let notchClearance: CGFloat = 30

    /// Final safety padding applied to the computed boundary.
    private let finalPadding: CGFloat = 8

    /// Builds a temporary-show plan for the given item using current candidates.
    func plan(
        for item: MenuBarItem,
        among items: [MenuBarItem],
        screenContext: MenuBarScreenContext,
        bestBounds: (MenuBarItem) -> CGRect
    ) -> TemporaryShowPlan? {
        let itemWidth = bestBounds(item).width
        let leftBoundary = temporaryShowLeftBoundary(screenContext: screenContext)

        let candidates = items
            .compactMap { candidate -> (item: MenuBarItem, minX: CGFloat)? in
                guard
                    candidate.tag != item.tag,
                    candidate.isOnScreen,
                    candidate.canBeHidden
                else {
                    return nil
                }
                return (item: candidate, minX: bestBounds(candidate).minX)
            }
            .sorted { $0.minX < $1.minX }

        guard let candidate = candidates.first(where: { candidate in
            let projectedMinX = candidate.minX - itemWidth
            return projectedMinX >= leftBoundary
        }) else {
            return nil
        }

        return TemporaryShowPlan(
            anchorTag: candidate.item.tag,
            placement: .leftOf,
            leftBoundary: leftBoundary
        )
    }

    /// Computes the minimum allowed x-position for temporary placement.
    func temporaryShowLeftBoundary(screenContext: MenuBarScreenContext) -> CGFloat {
        var boundary: CGFloat

        if let applicationMenuFrame = screenContext.applicationMenuFrame {
            boundary = applicationMenuFrame.maxX
        } else if let screenFrame = screenContext.screenFrame {
            boundary = screenFrame.minX + applicationMenuFallbackInset
        } else {
            boundary = applicationMenuFallbackInset
        }

        if let frameOfNotch = screenContext.frameOfNotch {
            boundary = max(boundary, frameOfNotch.maxX + notchClearance)
        }

        return boundary + finalPadding
    }
}
