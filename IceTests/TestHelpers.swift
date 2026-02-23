//
//  TestHelpers.swift
//  Ice
//

import CoreGraphics

@testable import Ice

/// Creates a `MenuBarItemTag` with the given parameters.
func makeTag(
    namespace: String = "com.test.app",
    title: String = "TestItem"
) -> MenuBarItemTag {
    MenuBarItemTag(namespace: .string(namespace), title: title)
}

/// Creates a `MenuBarItem` for testing via the internal init
/// exposed by `@testable import`.
func makeItem(
    namespace: String = "com.test.app",
    title: String = "TestItem",
    windowID: CGWindowID = 1,
    ownerPID: pid_t = 1,
    bounds: CGRect = .zero,
    isOnScreen: Bool = true
) -> MenuBarItem {
    let tag = makeTag(namespace: namespace, title: title)
    return MenuBarItem(
        tag: tag,
        windowID: windowID,
        ownerPID: ownerPID,
        sourcePID: ownerPID,
        bounds: bounds,
        title: title,
        isOnScreen: isOnScreen
    )
}
