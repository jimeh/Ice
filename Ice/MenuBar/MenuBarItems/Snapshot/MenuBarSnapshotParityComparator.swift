//
//  MenuBarSnapshotParityComparator.swift
//  Ice
//

import Foundation

#if DEBUG
/// Compares legacy cache projections to snapshot-derived projections.
struct MenuBarSnapshotParityComparator {
    /// A non-fatal parity mismatch between legacy and snapshot outputs.
    struct Mismatch {
        /// Short category for the mismatch.
        let category: String

        /// Human-readable details for logs/debugging.
        let details: String
    }

    /// Returns parity mismatches between legacy cache and snapshot projections.
    func compare(
        legacyCache: MenuBarItemManager.ItemCache,
        snapshot: ObservedMenuBarSnapshot
    ) -> [Mismatch] {
        var mismatches = [Mismatch]()

        compareTagOrdering(
            category: "visible-on-screen",
            legacy: legacyCache.managedItems(for: .visible).map(\.tag),
            actual: snapshot.visibleOnScreenItems.map(\.tag),
            actualLabel: "snapshot",
            mismatches: &mismatches
        )
        compareTagOrdering(
            category: "visible-off-screen",
            legacy: legacyCache.offScreenItems.map(\.tag),
            actual: snapshot.visibleOffScreenItems.map(\.tag),
            actualLabel: "snapshot",
            mismatches: &mismatches
        )
        if legacyCache.offScreenItems.map(\.tag) != snapshot.visibleOffScreenItems.map(\.tag) {
            mismatches.append(
                Mismatch(
                    category: "visible-off-screen-reasons",
                    details: """
                    snapshot=[\(describeVisibleOffScreenEntries(snapshot.visibleOffScreenItems))]
                    """
                )
            )
        }
        compareTagOrdering(
            category: "hidden",
            legacy: legacyCache.managedItems(for: .hidden).map(\.tag),
            actual: snapshot.items(in: .hidden).map(\.tag),
            actualLabel: "snapshot",
            mismatches: &mismatches
        )
        compareTagOrdering(
            category: "always-hidden",
            legacy: legacyCache.managedItems(for: .alwaysHidden).map(\.tag),
            actual: snapshot.items(in: .alwaysHidden).map(\.tag),
            actualLabel: "snapshot",
            mismatches: &mismatches
        )

        if legacyCache.hasDisplayableItems != snapshot.hasDisplayableItems {
            mismatches.append(
                Mismatch(
                    category: "displayability",
                    details: """
                    legacy=\(legacyCache.hasDisplayableItems) \
                    snapshot=\(snapshot.hasDisplayableItems)
                    """
                )
            )
        }

        return mismatches
    }

    /// Returns parity mismatches between the legacy cache and adapter/projector.
    func compare(
        legacyCache: MenuBarItemManager.ItemCache,
        adapterCache: MenuBarItemManager.ItemCache,
        adapter: LegacyItemCacheAdapter
    ) -> [Mismatch] {
        var mismatches = [Mismatch]()

        compareTagOrdering(
            category: "adapter-cache-visible",
            legacy: legacyCache.managedItems(for: .visible).map(\.tag),
            actual: adapterCache.managedItems(for: .visible).map(\.tag),
            actualLabel: "adapter",
            mismatches: &mismatches
        )
        compareTagOrdering(
            category: "adapter-cache-hidden",
            legacy: legacyCache.managedItems(for: .hidden).map(\.tag),
            actual: adapterCache.managedItems(for: .hidden).map(\.tag),
            actualLabel: "adapter",
            mismatches: &mismatches
        )
        compareTagOrdering(
            category: "adapter-cache-always-hidden",
            legacy: legacyCache.managedItems(for: .alwaysHidden).map(\.tag),
            actual: adapterCache.managedItems(for: .alwaysHidden).map(\.tag),
            actualLabel: "adapter",
            mismatches: &mismatches
        )
        compareTagOrdering(
            category: "adapter-cache-off-screen",
            legacy: legacyCache.offScreenItems.map(\.tag),
            actual: adapterCache.offScreenItems.map(\.tag),
            actualLabel: "adapter",
            mismatches: &mismatches
        )
        compareTagOrdering(
            category: "adapter-cache-visibleIncludingOffScreen",
            legacy: legacyCache.visibleItemsIncludingOffScreen().map(\.tag),
            actual: adapterCache.visibleItemsIncludingOffScreen().map(\.tag),
            actualLabel: "adapter",
            mismatches: &mismatches
        )
        compareTagOrdering(
            category: "adapter-cache-hiddenIncludingOffScreen",
            legacy: legacyCache.hiddenItemsIncludingOffScreen().map(\.tag),
            actual: adapterCache.hiddenItemsIncludingOffScreen().map(\.tag),
            actualLabel: "adapter",
            mismatches: &mismatches
        )
        compareTagOrdering(
            category: "adapter-cache-allIncludingOffScreen",
            legacy: legacyCache.allItemsIncludingOffScreen.map(\.tag),
            actual: adapterCache.allItemsIncludingOffScreen.map(\.tag),
            actualLabel: "adapter",
            mismatches: &mismatches
        )

        if legacyCache.hasDisplayableItems != adapterCache.hasDisplayableItems {
            mismatches.append(
                Mismatch(
                    category: "adapter-cache-displayability",
                    details: """
                    legacy=\(legacyCache.hasDisplayableItems) \
                    adapter=\(adapterCache.hasDisplayableItems)
                    """
                )
            )
        }

        for surface in MenuBarPresentationSurface.allCases {
            for section in MenuBarSection.Name.allCases {
                compareTagOrdering(
                    category: "surface-\(surface.logString)-\(section.logString)",
                    legacy: legacySurfaceProjection(
                        legacyCache: legacyCache,
                        surface: surface,
                        section: section,
                        temporarilySuppressedTags: adapter.temporarilySuppressedTags
                    )
                    .map(\.tag),
                    actual: adapter.projectedItems(
                        for: surface,
                        section: section
                    )
                    .map(\.tag),
                    actualLabel: "projector",
                    mismatches: &mismatches
                )
            }
        }

        return mismatches
    }

    private func compareTagOrdering(
        category: String,
        legacy: [MenuBarItemTag],
        actual: [MenuBarItemTag],
        actualLabel: String,
        mismatches: inout [Mismatch]
    ) {
        guard legacy != actual else {
            return
        }

        mismatches.append(
            Mismatch(
                category: category,
                details: """
                legacy=[\(legacy.map(\.description).joined(separator: ", "))] \
                \(actualLabel)=[\(actual.map(\.description).joined(separator: ", "))]
                """
            )
        )
    }

    private func legacySurfaceProjection(
        legacyCache: MenuBarItemManager.ItemCache,
        surface: MenuBarPresentationSurface,
        section: MenuBarSection.Name,
        temporarilySuppressedTags: Set<MenuBarItemTag>
    ) -> [MenuBarItem] {
        let items: [MenuBarItem] = switch surface {
        case .iceBar:
            if section == .hidden {
                legacyCache.hiddenItemsIncludingOffScreen()
            } else {
                legacyCache.managedItems(for: section)
            }
        case .layoutBar, .search:
            if section == .visible {
                legacyCache.visibleItemsIncludingOffScreen()
            } else {
                legacyCache.managedItems(for: section)
            }
        case .imageCapture:
            if section == .hidden {
                legacyCache.hiddenItemsIncludingOffScreen()
            } else {
                legacyCache.managedItems(for: section)
            }
        }

        guard surface == .iceBar, !temporarilySuppressedTags.isEmpty else {
            return items
        }
        return items.filter { !temporarilySuppressedTags.contains($0.tag) }
    }

    private func describeVisibleOffScreenEntries(
        _ items: [ObservedMenuBarItem]
    ) -> String {
        items.map { item in
            "\(item.tag)=\(describeOffScreenReason(item.visibility))"
        }
        .joined(separator: ", ")
    }

    private func describeOffScreenReason(_ visibility: MenuBarItemVisibility) -> String {
        switch visibility {
        case .onScreen:
            "onScreen"
        case .offScreen(let reason):
            switch reason {
            case .systemReportedNotOnScreen:
                "system"
            case .notchOccluded:
                "notch"
            }
        }
    }
}
#endif
