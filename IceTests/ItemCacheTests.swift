//
//  ItemCacheTests.swift
//  Ice
//

import CoreGraphics
import Testing

@testable import Ice

// MARK: - ItemCache Tests

@Suite("ItemCache")
struct ItemCacheTests {
    private func makeCache(
        visible: [MenuBarItem] = [],
        hidden: [MenuBarItem] = [],
        alwaysHidden: [MenuBarItem] = [],
        offScreen: [MenuBarItem] = []
    ) -> MenuBarItemManager.ItemCache {
        var cache = MenuBarItemManager.ItemCache(displayID: nil)
        for item in visible {
            cache[.visible].append(item)
        }
        for item in hidden {
            cache[.hidden].append(item)
        }
        for item in alwaysHidden {
            cache[.alwaysHidden].append(item)
        }
        for item in offScreen {
            cache.addOffScreenItem(item)
        }
        return cache
    }

    // MARK: - iceBarItems Tests

    @Test func iceBarItemsForHiddenIncludesOffScreen() {
        let offItem = makeItem(title: "OffScreen")
        let hidItem = makeItem(title: "Hidden")
        let cache = makeCache(hidden: [hidItem], offScreen: [offItem])
        let items = cache.iceBarItems(for: .hidden)
        #expect(items.count == 2)
        #expect(items[0].tag == offItem.tag)
        #expect(items[1].tag == hidItem.tag)
    }

    @Test func iceBarItemsForHiddenWithNoOffScreen() {
        let hidItem = makeItem(title: "Hidden")
        let cache = makeCache(hidden: [hidItem])
        let items = cache.iceBarItems(for: .hidden)
        #expect(items.count == 1)
        #expect(items[0].tag == hidItem.tag)
    }

    @Test func iceBarItemsForVisibleExcludesOffScreen() {
        let visItem = makeItem(title: "Visible")
        let offItem = makeItem(title: "OffScreen")
        let cache = makeCache(visible: [visItem], offScreen: [offItem])
        let items = cache.iceBarItems(for: .visible)
        #expect(items.count == 1)
        #expect(items[0].tag == visItem.tag)
    }

    @Test func iceBarItemsForAlwaysHidden() {
        let ahItem = makeItem(title: "AlwaysHidden")
        let cache = makeCache(alwaysHidden: [ahItem])
        let items = cache.iceBarItems(for: .alwaysHidden)
        #expect(items.count == 1)
        #expect(items[0].tag == ahItem.tag)
    }

    // MARK: - layoutItems Tests

    @Test func layoutItemsForVisibleIncludesOffScreen() {
        let visItem = makeItem(title: "Visible")
        let offItem = makeItem(title: "OffScreen")
        let cache = makeCache(visible: [visItem], offScreen: [offItem])
        let items = cache.layoutItems(for: .visible)
        #expect(items.count == 2)
        #expect(items[0].tag == offItem.tag)
        #expect(items[1].tag == visItem.tag)
    }

    @Test func layoutItemsForVisibleWithNoOffScreen() {
        let visItem = makeItem(title: "Visible")
        let cache = makeCache(visible: [visItem])
        let items = cache.layoutItems(for: .visible)
        #expect(items.count == 1)
        #expect(items[0].tag == visItem.tag)
    }

    @Test func layoutItemsForHiddenExcludesOffScreen() {
        let hidItem = makeItem(title: "Hidden")
        let offItem = makeItem(title: "OffScreen")
        let cache = makeCache(hidden: [hidItem], offScreen: [offItem])
        let items = cache.layoutItems(for: .hidden)
        #expect(items.count == 1)
        #expect(items[0].tag == hidItem.tag)
    }

    // MARK: - allItems Tests

    @Test func allItemsIncludesEverything() {
        let vis = makeItem(title: "Vis")
        let hid = makeItem(title: "Hid")
        let ah = makeItem(title: "AH")
        let off = makeItem(title: "Off")
        let cache = makeCache(
            visible: [vis],
            hidden: [hid],
            alwaysHidden: [ah],
            offScreen: [off]
        )
        let all = cache.allItems
        #expect(all.count == 4)
        #expect(all[0].tag == off.tag)
    }

    @Test func allItemsEmptyCacheReturnsEmpty() {
        let cache = makeCache()
        #expect(cache.allItems.isEmpty)
    }

    // MARK: - hasDisplayableItems Tests

    @Test func hasDisplayableItemsFalseForEmpty() {
        let cache = makeCache()
        #expect(!cache.hasDisplayableItems)
    }

    @Test func hasDisplayableItemsTrueWithOnlyOffScreen() {
        let off = makeItem(title: "Off")
        let cache = makeCache(offScreen: [off])
        #expect(cache.hasDisplayableItems)
    }

    @Test func hasDisplayableItemsTrueWithOnlySectionItems() {
        let vis = makeItem(title: "Vis")
        let cache = makeCache(visible: [vis])
        #expect(cache.hasDisplayableItems)
    }

    @Test func hasDisplayableItemsTrueWithBoth() {
        let vis = makeItem(title: "Vis")
        let off = makeItem(title: "Off")
        let cache = makeCache(visible: [vis], offScreen: [off])
        #expect(cache.hasDisplayableItems)
    }

    // MARK: - Ordering Tests

    @Test func offScreenItemsComeBeforeSectionItems() {
        let off1 = makeItem(title: "Off1")
        let off2 = makeItem(title: "Off2")
        let vis = makeItem(title: "Vis")
        let cache = makeCache(visible: [vis], offScreen: [off1, off2])

        let layout = cache.layoutItems(for: .visible)
        #expect(layout[0].tag == off1.tag)
        #expect(layout[1].tag == off2.tag)
        #expect(layout[2].tag == vis.tag)

        let all = cache.allItems
        #expect(all[0].tag == off1.tag)
        #expect(all[1].tag == off2.tag)
    }
}
