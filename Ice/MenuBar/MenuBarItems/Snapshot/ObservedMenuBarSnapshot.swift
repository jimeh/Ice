//
//  ObservedMenuBarSnapshot.swift
//  Ice
//

import Cocoa

/// Screen context captured for a menu bar snapshot.
struct MenuBarScreenContext: Equatable {
    /// Identifier of the display that owns the active menu bar, if known.
    let displayID: CGDirectDisplayID?

    /// Frame of the active menu bar screen, if known.
    let screenFrame: CGRect?

    /// Frame of the notch on the active menu bar screen, if present.
    let frameOfNotch: CGRect?

    /// Frame of the active application's menu items, if available.
    let applicationMenuFrame: CGRect?
}

/// Control items and bounds used for section classification.
struct MenuBarControlItems: Equatable {
    /// The hidden-section control item.
    let hidden: MenuBarItem

    /// The always-hidden-section control item, if present.
    let alwaysHidden: MenuBarItem?

    /// Resolved bounds for the hidden-section control item.
    let hiddenBounds: CGRect

    /// Resolved bounds for the always-hidden control item, if present.
    let alwaysHiddenBounds: CGRect?

    /// Bounds pair for section classifiers.
    var controlBounds: MenuBarControlItemBounds {
        MenuBarControlItemBounds(
            hidden: hiddenBounds,
            alwaysHidden: alwaysHiddenBounds
        )
    }

    /// Creates a control item model with resolved bounds.
    init(
        hidden: MenuBarItem,
        alwaysHidden: MenuBarItem?,
        hiddenBounds: CGRect,
        alwaysHiddenBounds: CGRect?
    ) {
        self.hidden = hidden
        self.alwaysHidden = alwaysHidden
        self.hiddenBounds = hiddenBounds
        self.alwaysHiddenBounds = alwaysHiddenBounds
    }

    /// Extracts control items from the given list, removing them from `items`.
    init?(
        extracting items: inout [MenuBarItem],
        bestBounds: (MenuBarItem) -> CGRect
    ) {
        guard let hiddenIndex = items.firstIndex(where: { $0.tag == .hiddenControlItem }) else {
            return nil
        }
        let hidden = items.remove(at: hiddenIndex)

        let alwaysHidden: MenuBarItem? = {
            guard let index = items.firstIndex(where: {
                $0.tag == .alwaysHiddenControlItem
            }) else {
                return nil
            }
            return items.remove(at: index)
        }()

        self.init(
            hidden: hidden,
            alwaysHidden: alwaysHidden,
            hiddenBounds: bestBounds(hidden),
            alwaysHiddenBounds: alwaysHidden.map(bestBounds)
        )
    }
}

/// Stable identifier details captured for an observed item.
struct ObservedMenuBarItemFingerprint: Equatable {
    /// The menu bar item tag.
    let tag: MenuBarItemTag

    /// The item window identifier.
    let windowID: CGWindowID

    /// The owning process identifier.
    let ownerPID: pid_t

    /// The source process identifier, if available.
    let sourcePID: pid_t?

    /// Whether macOS reports the item as on-screen.
    let isOnScreen: Bool

    /// Creates a fingerprint from a menu bar item.
    init(item: MenuBarItem) {
        tag = item.tag
        windowID = item.windowID
        ownerPID = item.ownerPID
        sourcePID = item.sourcePID
        isOnScreen = item.isOnScreen
    }
}

/// Normalized observation of a menu bar item for projector-style consumers.
struct ObservedMenuBarItem: Equatable {
    /// The original item payload.
    let item: MenuBarItem

    /// Resolved bounds used for classification.
    let resolvedBounds: CGRect

    /// Source ordering index among non-control fetched items.
    let sourceIndex: Int

    /// Classified section membership.
    let section: MenuBarSection.Name

    /// Snapshot visibility classification.
    let visibility: MenuBarItemVisibility

    /// Stable fingerprint captured for ordering/parity comparisons.
    let fingerprint: ObservedMenuBarItemFingerprint

    /// The menu bar item tag.
    var tag: MenuBarItemTag {
        item.tag
    }
}

/// Reasons a raw item was dropped before classification.
enum SnapshotDroppedItemReason: Equatable {
    /// Item cannot be hidden and is not part of the managed model.
    case notHideable

    /// Item is a system clone of another menu bar item.
    case systemClone

    /// Item is a non-visible Ice control item.
    case unsupportedControlItem
}

/// Diagnostic for a raw item dropped from snapshot observation.
struct SnapshotDroppedItemDiagnostic: Equatable {
    /// The dropped raw item.
    let item: MenuBarItem

    /// Why the item was dropped.
    let reason: SnapshotDroppedItemReason
}

/// Diagnostic for an item that could not be assigned a section.
struct SnapshotUnclassifiedItemDiagnostic: Equatable {
    /// The unclassified raw item.
    let item: MenuBarItem

    /// Bounds used during classification.
    let resolvedBounds: CGRect
}

/// Diagnostics related to control item extraction for a snapshot.
enum SnapshotControlItemDiagnostic: Equatable {
    /// Hidden control item was missing, so classification could not proceed.
    case missingHiddenControlItem
}

/// Non-fatal diagnostics collected while building a snapshot.
struct SnapshotDiagnostics: Equatable {
    /// Control-item extraction issues.
    var controlItemIssues = [SnapshotControlItemDiagnostic]()

    /// Items dropped before section/visibility classification.
    var droppedItems = [SnapshotDroppedItemDiagnostic]()

    /// Items that could not be assigned a valid section.
    var unclassifiedItems = [SnapshotUnclassifiedItemDiagnostic]()

    /// Items missing a source process identifier.
    var missingSourcePIDItems = [MenuBarItem]()

    /// Returns whether diagnostics contain any issues.
    var hasIssues: Bool {
        !controlItemIssues.isEmpty ||
            !droppedItems.isEmpty ||
            !unclassifiedItems.isEmpty ||
            !missingSourcePIDItems.isEmpty
    }
}

/// Normalized snapshot of the current observed menu bar state.
struct ObservedMenuBarSnapshot: Equatable {
    /// Context for the active menu bar screen.
    let screenContext: MenuBarScreenContext

    /// Raw window ID ordering captured during fetch.
    let rawWindowIDOrdering: [CGWindowID]

    /// Extracted control items used for classification, if available.
    let controlItems: MenuBarControlItems?

    /// Observed menu bar items after filtering and classification.
    let items: [ObservedMenuBarItem]

    /// Fingerprints in the same order as `items`.
    let fingerprintOrdering: [ObservedMenuBarItemFingerprint]

    /// Non-fatal diagnostics gathered during build.
    let diagnostics: SnapshotDiagnostics

    /// Returns observed items for the given section in stable source order.
    func items(in section: MenuBarSection.Name) -> [ObservedMenuBarItem] {
        items.filter { $0.section == section }
    }

    /// Returns visible-section items still actively visible in the menu bar.
    var visibleOnScreenItems: [ObservedMenuBarItem] {
        items.filter { $0.section == .visible && !$0.visibility.isOffScreen }
    }

    /// Returns visible-section items that are currently off-screen.
    var visibleOffScreenItems: [ObservedMenuBarItem] {
        items.filter { $0.section == .visible && $0.visibility.isOffScreen }
    }

    /// Returns whether the snapshot contains any displayable items.
    var hasDisplayableItems: Bool {
        !items.isEmpty || !visibleOffScreenItems.isEmpty
    }
}
