//
//  MenuBarSectionClassifier.swift
//  Ice
//

import Cocoa

/// Bounds for the menu bar section control items.
struct MenuBarControlItemBounds: Equatable {
    /// Bounds for the hidden-section control item.
    let hidden: CGRect

    /// Bounds for the always-hidden-section control item, if present.
    let alwaysHidden: CGRect?
}

/// Classifies which menu bar section an item belongs to.
struct MenuBarSectionClassifier {
    /// Returns the section containing the item with the given bounds.
    func classify(
        itemBounds: CGRect,
        controlBounds: MenuBarControlItemBounds
    ) -> MenuBarSection.Name? {
        for section in MenuBarSection.Name.allCases {
            switch section {
            case .visible:
                if itemBounds.minX >= controlBounds.hidden.maxX {
                    return .visible
                }
            case .hidden:
                if let alwaysHiddenBounds = controlBounds.alwaysHidden {
                    if itemBounds.maxX <= controlBounds.hidden.minX &&
                        itemBounds.minX >= alwaysHiddenBounds.maxX
                    {
                        return .hidden
                    }
                } else if itemBounds.maxX <= controlBounds.hidden.minX {
                    return .hidden
                }
            case .alwaysHidden:
                if let alwaysHiddenBounds = controlBounds.alwaysHidden,
                    itemBounds.maxX <= alwaysHiddenBounds.minX
                {
                    return .alwaysHidden
                }
            }
        }
        return nil
    }
}
