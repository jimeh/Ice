//
//  TestSupportStubs.swift
//  Ice
//

import Cocoa

struct MenuBarItem {
    let isOnScreen: Bool
}

final class MenuBarSection {
    enum Name: CaseIterable {
        case visible
        case hidden
        case alwaysHidden
    }
}

