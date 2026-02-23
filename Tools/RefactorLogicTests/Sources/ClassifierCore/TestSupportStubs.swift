//
//  TestSupportStubs.swift
//  Ice
//

import Cocoa

struct MenuBarItemTag: Hashable, CustomStringConvertible {
    let rawValue: String

    var description: String {
        rawValue
    }

    static let visibleControlItem = MenuBarItemTag(rawValue: "ice.visible")
    static let hiddenControlItem = MenuBarItemTag(rawValue: "ice.hidden")
    static let alwaysHiddenControlItem = MenuBarItemTag(
        rawValue: "ice.alwaysHidden"
    )
}

struct MenuBarItem: Equatable {
    let tag: MenuBarItemTag
    let windowID: CGWindowID
    let ownerPID: pid_t
    let sourcePID: pid_t?
    let bounds: CGRect
    let canBeHidden: Bool
    let isSystemClone: Bool
    let isControlItem: Bool
    let isOnScreen: Bool

    init(
        tag: MenuBarItemTag = MenuBarItemTag(rawValue: "item"),
        windowID: CGWindowID = 1,
        ownerPID: pid_t = 1,
        sourcePID: pid_t? = 1,
        bounds: CGRect = .zero,
        canBeHidden: Bool = true,
        isSystemClone: Bool = false,
        isControlItem: Bool = false,
        isOnScreen: Bool
    ) {
        self.tag = tag
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.sourcePID = sourcePID
        self.bounds = bounds
        self.canBeHidden = canBeHidden
        self.isSystemClone = isSystemClone
        self.isControlItem = isControlItem
        self.isOnScreen = isOnScreen
    }
}

final class MenuBarSection {
    enum Name: CaseIterable {
        case visible
        case hidden
        case alwaysHidden
    }
}

extension Collection where Element == MenuBarItem {
    func firstIndex(matching tag: MenuBarItemTag) -> Index? {
        firstIndex { $0.tag == tag }
    }
}

extension Sequence where Element == MenuBarItem {
    func first(matching tag: MenuBarItemTag) -> MenuBarItem? {
        first { $0.tag == tag }
    }
}
