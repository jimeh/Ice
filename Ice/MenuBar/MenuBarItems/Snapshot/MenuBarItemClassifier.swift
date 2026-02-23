//
//  MenuBarItemClassifier.swift
//  Ice
//

import Cocoa

/// Section and visibility classification for a menu bar item.
struct MenuBarItemClassification: Equatable {
    /// The menu bar section that contains the item.
    let section: MenuBarSection.Name

    /// Visibility classification for visible-section items.
    let visibility: OffScreenVisibilityClassification
}

/// Classifies menu bar items into sections and visible-section visibility.
struct MenuBarItemClassifier {
    /// Section classifier used for bounds-based section membership.
    let sectionClassifier: MenuBarSectionClassifier

    /// Visibility classifier used for visible-section off-screen detection.
    let offScreenVisibilityClassifier: OffScreenVisibilityClassifier

    /// Creates a classifier with the given components.
    init(
        sectionClassifier: MenuBarSectionClassifier = .init(),
        offScreenVisibilityClassifier: OffScreenVisibilityClassifier = .init()
    ) {
        self.sectionClassifier = sectionClassifier
        self.offScreenVisibilityClassifier = offScreenVisibilityClassifier
    }

    /// Returns the section/visibility classification for the given item.
    func classify(
        item: MenuBarItem,
        itemBounds: CGRect,
        controlBounds: MenuBarControlItemBounds,
        frameOfNotch: CGRect?
    ) -> MenuBarItemClassification? {
        guard let section = sectionClassifier.classify(
            itemBounds: itemBounds,
            controlBounds: controlBounds
        ) else {
            return nil
        }

        let visibility: OffScreenVisibilityClassification
        if section == .visible {
            visibility = offScreenVisibilityClassifier.classify(
                item: item,
                itemBounds: itemBounds,
                frameOfNotch: frameOfNotch
            )
        } else {
            visibility = .onScreen
        }

        return MenuBarItemClassification(
            section: section,
            visibility: visibility
        )
    }
}
