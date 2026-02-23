//
//  ReturnPlacementVerifier.swift
//  Ice
//

import Cocoa

/// Result of verifying a temporary item's restored placement.
enum ReturnVerificationResult: Equatable {
    /// Item is in the expected section.
    case correctSection

    /// Item is in a different section than expected.
    case wrongSection(expected: MenuBarSection.Name, actual: MenuBarSection.Name)

    /// Item no longer exists in the current menu bar ordering.
    case itemMissing

    /// Placement could not be classified.
    case couldNotClassify
}

/// Verifies and resolves return placement for temporary exposure sessions.
struct ReturnPlacementVerifier {
    /// Resolves the best current anchor for the given return-placement plan.
    func resolveReturnAnchor(
        for plan: ReturnPlacementPlan,
        in items: [MenuBarItem]
    ) -> RelativeAnchor? {
        if let primaryAnchor = plan.primaryAnchor,
            items.firstIndex(matching: primaryAnchor.targetTag) != nil
        {
            return primaryAnchor
        }

        return plan.secondaryAnchors.first { anchor in
            items.firstIndex(matching: anchor.targetTag) != nil
        }
    }

    /// Verifies that the item is in the expected section using the provided control items.
    func verifyPlacement(
        of itemTag: MenuBarItemTag,
        expected expectedSection: MenuBarSection.Name,
        in items: [MenuBarItem],
        bestBounds: (MenuBarItem) -> CGRect
    ) -> ReturnVerificationResult {
        guard let item = items.first(matching: itemTag) else {
            return .itemMissing
        }
        guard let actualSection = section(of: item, in: items, bestBounds: bestBounds) else {
            return .couldNotClassify
        }
        guard actualSection == expectedSection else {
            return .wrongSection(expected: expectedSection, actual: actualSection)
        }
        return .correctSection
    }

    /// Creates a section fallback anchor for the given return-placement plan.
    func fallbackAnchor(for plan: ReturnPlacementPlan) -> SectionFallbackAnchor {
        plan.sectionFallback
    }

    /// Resolves a section fallback destination from current items.
    func resolveFallbackDestination(
        for fallback: SectionFallbackAnchor,
        in items: [MenuBarItem]
    ) -> TemporaryExposureLegacyReturnDestination? {
        switch fallback {
        case .section(let section):
            switch section {
            case .visible:
                guard let hiddenControlItem = items.first(matching: .hiddenControlItem) else {
                    return nil
                }
                return TemporaryExposureLegacyReturnDestination(
                    position: .rightOf,
                    targetTag: hiddenControlItem.tag
                )
            case .hidden:
                guard let hiddenControlItem = items.first(matching: .hiddenControlItem) else {
                    return nil
                }
                return TemporaryExposureLegacyReturnDestination(
                    position: .leftOf,
                    targetTag: hiddenControlItem.tag
                )
            case .alwaysHidden:
                if let alwaysHiddenControlItem = items.first(matching: .alwaysHiddenControlItem) {
                    return TemporaryExposureLegacyReturnDestination(
                        position: .leftOf,
                        targetTag: alwaysHiddenControlItem.tag
                    )
                }
                guard let hiddenControlItem = items.first(matching: .hiddenControlItem) else {
                    return nil
                }
                return TemporaryExposureLegacyReturnDestination(
                    position: .leftOf,
                    targetTag: hiddenControlItem.tag
                )
            }
        }
    }

    /// Classifies the section for an item in the given ordering.
    func section(
        of item: MenuBarItem,
        in items: [MenuBarItem],
        bestBounds: (MenuBarItem) -> CGRect
    ) -> MenuBarSection.Name? {
        guard let hiddenControlItem = items.first(matching: .hiddenControlItem) else {
            return nil
        }

        let itemBounds = bestBounds(item)
        let hiddenBounds = bestBounds(hiddenControlItem)

        if itemBounds.minX >= hiddenBounds.maxX {
            return .visible
        }

        if let alwaysHiddenControlItem = items.first(matching: .alwaysHiddenControlItem) {
            let alwaysHiddenBounds = bestBounds(alwaysHiddenControlItem)
            if itemBounds.maxX <= hiddenBounds.minX &&
                itemBounds.minX >= alwaysHiddenBounds.maxX
            {
                return .hidden
            }
            if itemBounds.maxX <= alwaysHiddenBounds.minX {
                return .alwaysHidden
            }
        } else if itemBounds.maxX <= hiddenBounds.minX {
            return .hidden
        }

        return nil
    }
}
