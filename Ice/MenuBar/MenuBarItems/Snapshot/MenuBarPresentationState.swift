//
//  MenuBarPresentationState.swift
//  Ice
//

import Cocoa

/// Aggregated presentation-ready menu bar items for UI/capture consumers.
struct MenuBarPresentationState: Equatable {
    /// Presentation lists grouped by section.
    struct SectionLists: Equatable {
        private var storage = [MenuBarSection.Name: [MenuBarItem]]()

        /// Creates section lists from explicit arrays.
        init(
            visible: [MenuBarItem] = [],
            hidden: [MenuBarItem] = [],
            alwaysHidden: [MenuBarItem] = []
        ) {
            storage[.visible] = visible
            storage[.hidden] = hidden
            storage[.alwaysHidden] = alwaysHidden
        }

        /// Accesses items for the given section.
        subscript(_ section: MenuBarSection.Name) -> [MenuBarItem] {
            get {
                storage[section] ?? []
            }
            set {
                storage[section] = newValue
            }
        }
    }

    /// Empty presentation state.
    static let empty = MenuBarPresentationState(
        displayID: nil,
        hasDisplayableItems: false,
        itemsBySurface: [:],
        searchIndexByTag: [:]
    )

    /// Display identifier of the active menu bar screen.
    let displayID: CGDirectDisplayID?

    /// Whether any items are displayable for UI surfaces.
    let hasDisplayableItems: Bool

    /// Surface-specific projected item lists.
    private let itemsBySurface: [MenuBarPresentationSurface: SectionLists]

    /// Search lookup index keyed by item tag.
    let searchIndexByTag: [MenuBarItemTag: MenuBarItem]

    /// Creates a presentation state from explicit projected lists and indexes.
    init(
        displayID: CGDirectDisplayID?,
        hasDisplayableItems: Bool,
        itemsBySurface: [MenuBarPresentationSurface: SectionLists],
        searchIndexByTag: [MenuBarItemTag: MenuBarItem]
    ) {
        self.displayID = displayID
        self.hasDisplayableItems = hasDisplayableItems
        self.itemsBySurface = itemsBySurface
        self.searchIndexByTag = searchIndexByTag
    }

    /// Returns projected items for a surface/section.
    func items(
        for surface: MenuBarPresentationSurface,
        section: MenuBarSection.Name
    ) -> [MenuBarItem] {
        itemsBySurface[surface]?[section] ?? []
    }

    /// Returns the indexed item for a tag.
    func item(for tag: MenuBarItemTag) -> MenuBarItem? {
        searchIndexByTag[tag]
    }
}

/// Builds aggregated presentation state from a snapshot and projector.
struct MenuBarPresentationStateBuilder {
    /// Builds a presentation state for the given snapshot.
    func build(
        snapshot: ObservedMenuBarSnapshot?,
        projector: MenuBarPresentationProjector,
        temporarilySuppressedTags: Set<MenuBarItemTag>
    ) -> MenuBarPresentationState {
        guard let snapshot else {
            return .empty
        }

        var itemsBySurface = [MenuBarPresentationSurface: MenuBarPresentationState.SectionLists]()

        for surface in MenuBarPresentationSurface.allCases {
            var sections = MenuBarPresentationState.SectionLists()
            for section in MenuBarSection.Name.allCases {
                sections[section] = projector.projectItems(
                    from: snapshot,
                    for: surface,
                    section: section,
                    temporarilySuppressedTags: temporarilySuppressedTags
                )
            }
            itemsBySurface[surface] = sections
        }

        let searchItems = MenuBarSection.Name.allCases.reduce(into: [MenuBarItemTag: MenuBarItem]()) { result, section in
            for item in itemsBySurface[.search]?[section] ?? [] {
                result[item.tag] = item
            }
        }

        let hasDisplayableItems = MenuBarSection.Name.allCases.contains { section in
            !(itemsBySurface[.iceBar]?[section] ?? []).isEmpty
        } || !(itemsBySurface[.layoutBar]?[.visible] ?? []).isEmpty

        return MenuBarPresentationState(
            displayID: snapshot.screenContext.displayID,
            hasDisplayableItems: hasDisplayableItems,
            itemsBySurface: itemsBySurface,
            searchIndexByTag: searchItems
        )
    }
}
