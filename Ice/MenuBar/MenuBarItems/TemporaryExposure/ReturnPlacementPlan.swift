//
//  ReturnPlacementPlan.swift
//  Ice
//

import Foundation

/// Relative anchor used when restoring an item after temporary exposure.
enum RelativeAnchor: Equatable {
    /// Place the item to the left of the tagged anchor.
    case leftOf(MenuBarItemTag)

    /// Place the item to the right of the tagged anchor.
    case rightOf(MenuBarItemTag)

    /// Returns the anchor tag.
    var targetTag: MenuBarItemTag {
        switch self {
        case .leftOf(let tag), .rightOf(let tag):
            tag
        }
    }

    /// Converts the anchor into legacy return-destination metadata.
    var legacyReturnDestination: TemporaryExposureLegacyReturnDestination {
        switch self {
        case .leftOf(let tag):
            TemporaryExposureLegacyReturnDestination(position: .leftOf, targetTag: tag)
        case .rightOf(let tag):
            TemporaryExposureLegacyReturnDestination(position: .rightOf, targetTag: tag)
        }
    }
}

/// Fallback anchor strategy for restoring an item to its original section.
enum SectionFallbackAnchor: Equatable {
    /// Fallback placement based on the original section boundary.
    case section(MenuBarSection.Name)
}

/// Neighborhood metadata captured at temporary-show start.
struct OriginNeighborhood: Equatable {
    /// Tag of the left neighbor in the original section, if any.
    let leftNeighbor: MenuBarItemTag?

    /// Tag of the right neighbor in the original section, if any.
    let rightNeighbor: MenuBarItemTag?

    /// Item ordinal in the original section list, if known.
    let ordinalInSection: Int?
}

/// Captured return-placement metadata for a temporary exposure session.
struct ReturnPlacementPlan: Equatable {
    /// Original section where the item came from.
    let originSection: MenuBarSection.Name

    /// Preferred restoration anchor.
    let primaryAnchor: RelativeAnchor?

    /// Backup restoration anchors in priority order.
    let secondaryAnchors: [RelativeAnchor]

    /// Guaranteed section-level fallback strategy.
    let sectionFallback: SectionFallbackAnchor

    /// Original neighborhood metadata for diagnostics/future improvements.
    let originNeighborhood: OriginNeighborhood
}

/// Builds return-placement plans from a current menu bar ordering.
struct ReturnPlacementPlanBuilder {
    /// Builds a return-placement plan for the given item in the provided ordering.
    func build(
        for item: MenuBarItem,
        in items: [MenuBarItem],
        originSection: MenuBarSection.Name
    ) -> ReturnPlacementPlan? {
        guard let index = items.firstIndex(matching: item.tag) else {
            return nil
        }

        let leftNeighbor = items.indices.contains(index - 1) ? items[index - 1].tag : nil
        let rightNeighbor = items.indices.contains(index + 1) ? items[index + 1].tag : nil

        let primaryAnchor: RelativeAnchor? = {
            if let rightNeighbor {
                return .leftOf(rightNeighbor)
            }
            if let leftNeighbor {
                return .rightOf(leftNeighbor)
            }
            return nil
        }()

        var secondaryAnchors = [RelativeAnchor]()
        if let leftNeighbor, primaryAnchor != .rightOf(leftNeighbor) {
            secondaryAnchors.append(.rightOf(leftNeighbor))
        }
        if let rightNeighbor, primaryAnchor != .leftOf(rightNeighbor) {
            secondaryAnchors.append(.leftOf(rightNeighbor))
        }

        return ReturnPlacementPlan(
            originSection: originSection,
            primaryAnchor: primaryAnchor,
            secondaryAnchors: secondaryAnchors,
            sectionFallback: .section(originSection),
            originNeighborhood: OriginNeighborhood(
                leftNeighbor: leftNeighbor,
                rightNeighbor: rightNeighbor,
                ordinalInSection: index
            )
        )
    }
}
