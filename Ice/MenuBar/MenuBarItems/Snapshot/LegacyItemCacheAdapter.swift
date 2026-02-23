//
//  LegacyItemCacheAdapter.swift
//  Ice
//

import Foundation

/// Builds legacy `ItemCache` output and surface projections from a snapshot.
struct LegacyItemCacheAdapter {
    /// Snapshot used as the normalized truth source.
    let snapshot: ObservedMenuBarSnapshot

    /// Projector used for surface-specific projections.
    let projector: MenuBarPresentationProjector

    /// Tags that should be temporarily suppressed for surfaces that opt in.
    let temporarilySuppressedTags: Set<MenuBarItemTag>

    /// Temporary reinsertions applied to emulate current legacy cache behavior.
    let temporaryInsertions: [(item: MenuBarItem, destination: MenuBarItemManager.MoveDestination)]

    /// Creates a compatibility adapter for a snapshot.
    init(
        snapshot: ObservedMenuBarSnapshot,
        projector: MenuBarPresentationProjector = .init(),
        temporarilySuppressedTags: Set<MenuBarItemTag> = [],
        temporaryInsertions: [(MenuBarItem, MenuBarItemManager.MoveDestination)] = []
    ) {
        self.snapshot = snapshot
        self.projector = projector
        self.temporarilySuppressedTags = temporarilySuppressedTags
        self.temporaryInsertions = temporaryInsertions.map { ($0.0, $0.1) }
    }

    /// Returns a compatibility cache with the current `ItemCache` API shape.
    func makeItemCache() -> MenuBarItemManager.ItemCache {
        var itemCache = MenuBarItemManager.ItemCache(
            displayID: snapshot.screenContext.displayID
        )
        itemCache[.visible] = snapshot.visibleOnScreenItems.map(\.item)
        itemCache[.hidden] = snapshot.items(in: .hidden).map(\.item)
        itemCache[.alwaysHidden] = snapshot.items(in: .alwaysHidden).map(\.item)

        for item in snapshot.visibleOffScreenItems.map(\.item) {
            itemCache.addOffScreenItem(item)
        }
        for insertion in temporaryInsertions {
            itemCache.insert(insertion.item, at: insertion.destination)
        }

        return itemCache
    }

    /// Projects items for a specific surface and section.
    func projectedItems(
        for surface: MenuBarPresentationSurface,
        section: MenuBarSection.Name
    ) -> [MenuBarItem] {
        projector.projectItems(
            from: snapshot,
            for: surface,
            section: section,
            temporarilySuppressedTags: temporarilySuppressedTags
        )
    }
}
