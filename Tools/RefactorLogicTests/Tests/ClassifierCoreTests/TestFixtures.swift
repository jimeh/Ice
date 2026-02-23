//
//  TestFixtures.swift
//  Ice
//

import Cocoa
@testable import ClassifierCore

func rect(
    _ x: CGFloat,
    _ y: CGFloat,
    _ width: CGFloat,
    _ height: CGFloat
) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

func item(isOnScreen: Bool) -> MenuBarItem {
    MenuBarItem(isOnScreen: isOnScreen)
}
