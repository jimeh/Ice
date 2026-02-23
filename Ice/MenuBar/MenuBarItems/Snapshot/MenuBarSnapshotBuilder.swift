//
//  MenuBarSnapshotBuilder.swift
//  Ice
//

import Cocoa

/// Builds normalized menu bar snapshots from raw menu bar item observations.
struct MenuBarSnapshotBuilder {
    /// Classifier used for section and off-screen visibility decisions.
    let itemClassifier: MenuBarItemClassifier

    /// Creates a snapshot builder.
    init(itemClassifier: MenuBarItemClassifier = .init()) {
        self.itemClassifier = itemClassifier
    }

    /// Builds a snapshot from raw items, extracting control items internally.
    func build(
        rawItems: [MenuBarItem],
        screenContext: MenuBarScreenContext,
        rawWindowIDOrdering: [CGWindowID]? = nil,
        bestBounds: (MenuBarItem) -> CGRect
    ) -> ObservedMenuBarSnapshot {
        var diagnostics = SnapshotDiagnostics()
        var items = rawItems

        guard let controlItems = MenuBarControlItems(
            extracting: &items,
            bestBounds: bestBounds
        ) else {
            diagnostics.controlItemIssues.append(.missingHiddenControlItem)
            return ObservedMenuBarSnapshot(
                screenContext: screenContext,
                rawWindowIDOrdering: rawWindowIDOrdering ?? rawItems.map(\.windowID),
                controlItems: nil,
                items: [],
                fingerprintOrdering: [],
                diagnostics: diagnostics
            )
        }

        return build(
            items: items,
            controlItems: controlItems,
            screenContext: screenContext,
            rawWindowIDOrdering: rawWindowIDOrdering ?? rawItems.map(\.windowID),
            bestBounds: bestBounds,
            diagnostics: diagnostics
        )
    }

    /// Builds a snapshot using pre-extracted control items.
    func build(
        items: [MenuBarItem],
        controlItems: MenuBarControlItems,
        screenContext: MenuBarScreenContext,
        rawWindowIDOrdering: [CGWindowID],
        bestBounds: (MenuBarItem) -> CGRect
    ) -> ObservedMenuBarSnapshot {
        build(
            items: items,
            controlItems: controlItems,
            screenContext: screenContext,
            rawWindowIDOrdering: rawWindowIDOrdering,
            bestBounds: bestBounds,
            diagnostics: SnapshotDiagnostics()
        )
    }

    /// Returns whether a raw item participates in managed menu bar caching.
    func isValidForSnapshot(_ item: MenuBarItem) -> Bool {
        if !item.canBeHidden {
            return false
        }
        if item.isSystemClone {
            return false
        }
        if item.isControlItem, item.tag != .visibleControlItem {
            return false
        }
        return true
    }

    /// Returns a drop reason for an invalid raw item.
    func droppedReason(for item: MenuBarItem) -> SnapshotDroppedItemReason {
        if !item.canBeHidden {
            return .notHideable
        }
        if item.isSystemClone {
            return .systemClone
        }
        return .unsupportedControlItem
    }

    private func build(
        items: [MenuBarItem],
        controlItems: MenuBarControlItems,
        screenContext: MenuBarScreenContext,
        rawWindowIDOrdering: [CGWindowID],
        bestBounds: (MenuBarItem) -> CGRect,
        diagnostics initialDiagnostics: SnapshotDiagnostics
    ) -> ObservedMenuBarSnapshot {
        var diagnostics = initialDiagnostics
        var observedItems = [ObservedMenuBarItem]()
        observedItems.reserveCapacity(items.count)

        for (sourceIndex, item) in items.enumerated() {
            if item.sourcePID == nil {
                diagnostics.missingSourcePIDItems.append(item)
            }

            guard isValidForSnapshot(item) else {
                diagnostics.droppedItems.append(
                    SnapshotDroppedItemDiagnostic(
                        item: item,
                        reason: droppedReason(for: item)
                    )
                )
                continue
            }

            let resolvedBounds = bestBounds(item)
            guard let classification = itemClassifier.classify(
                item: item,
                itemBounds: resolvedBounds,
                controlBounds: controlItems.controlBounds,
                frameOfNotch: screenContext.frameOfNotch
            ) else {
                diagnostics.unclassifiedItems.append(
                    SnapshotUnclassifiedItemDiagnostic(
                        item: item,
                        resolvedBounds: resolvedBounds
                    )
                )
                continue
            }

            observedItems.append(
                ObservedMenuBarItem(
                    item: item,
                    resolvedBounds: resolvedBounds,
                    sourceIndex: sourceIndex,
                    section: classification.section,
                    visibility: MenuBarItemVisibility(classification.visibility),
                    fingerprint: ObservedMenuBarItemFingerprint(item: item)
                )
            )
        }

        return ObservedMenuBarSnapshot(
            screenContext: screenContext,
            rawWindowIDOrdering: rawWindowIDOrdering,
            controlItems: controlItems,
            items: observedItems,
            fingerprintOrdering: observedItems.map(\.fingerprint),
            diagnostics: diagnostics
        )
    }
}
