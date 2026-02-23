//
//  MenuBarPresentationProjector.swift
//  Ice
//

import Foundation

/// Projects snapshot items for specific UI/processing surfaces.
struct MenuBarPresentationProjector {
    /// Projection policy for a surface/section pair.
    struct Policy: Equatable {
        /// Whether to prepend visible-section off-screen items.
        let prependsVisibleOffScreenItems: Bool

        /// Whether to filter items by temporary suppression tags.
        let appliesTemporarySuppression: Bool
    }

    /// Returns projection policy for a surface/section pair.
    func policy(
        for surface: MenuBarPresentationSurface,
        section: MenuBarSection.Name
    ) -> Policy {
        let prependsVisibleOffScreenItems = switch (surface, section) {
        case (.iceBar, .hidden),
            (.layoutBar, .visible),
            (.search, .visible),
            (.imageCapture, .hidden):
            true
        default:
            false
        }

        let appliesTemporarySuppression = surface == .iceBar

        return Policy(
            prependsVisibleOffScreenItems: prependsVisibleOffScreenItems,
            appliesTemporarySuppression: appliesTemporarySuppression
        )
    }

    /// Projects observed items for the given surface and section.
    func projectObservedItems(
        from snapshot: ObservedMenuBarSnapshot,
        for surface: MenuBarPresentationSurface,
        section: MenuBarSection.Name,
        temporarilySuppressedTags: Set<MenuBarItemTag> = []
    ) -> [ObservedMenuBarItem] {
        let policy = policy(for: surface, section: section)
        let sectionItems = baseSectionItems(in: section, from: snapshot)

        let result = if policy.prependsVisibleOffScreenItems {
            snapshot.visibleOffScreenItems + sectionItems
        } else {
            sectionItems
        }

        guard
            policy.appliesTemporarySuppression,
            !temporarilySuppressedTags.isEmpty
        else {
            return result
        }
        return result.filter { !temporarilySuppressedTags.contains($0.tag) }
    }

    /// Projects menu bar items for the given surface and section.
    func projectItems(
        from snapshot: ObservedMenuBarSnapshot,
        for surface: MenuBarPresentationSurface,
        section: MenuBarSection.Name,
        temporarilySuppressedTags: Set<MenuBarItemTag> = []
    ) -> [MenuBarItem] {
        projectObservedItems(
            from: snapshot,
            for: surface,
            section: section,
            temporarilySuppressedTags: temporarilySuppressedTags
        )
        .map(\.item)
    }

    private func baseSectionItems(
        in section: MenuBarSection.Name,
        from snapshot: ObservedMenuBarSnapshot
    ) -> [ObservedMenuBarItem] {
        switch section {
        case .visible:
            snapshot.visibleOnScreenItems
        case .hidden:
            snapshot.items(in: .hidden)
        case .alwaysHidden:
            snapshot.items(in: .alwaysHidden)
        }
    }
}
