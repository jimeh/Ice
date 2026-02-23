//
//  MenuBarItemClassifierTests.swift
//  Ice
//

import XCTest
@testable import ClassifierCore

final class MenuBarItemClassifierTests: XCTestCase {
    func testVisibleSectionOnScreenClassification() {
        let classifier = MenuBarItemClassifier()

        let result = classifier.classify(
            item: item(isOnScreen: true),
            itemBounds: rect(340, 0, 16, 20),
            controlBounds: MenuBarControlItemBounds(
                hidden: rect(300, 0, 20, 20),
                alwaysHidden: rect(200, 0, 20, 20)
            ),
            frameOfNotch: rect(100, 0, 40, 20)
        )

        XCTAssertEqual(result?.section, .visible)
        XCTAssertEqual(result?.visibility, .onScreen)
    }

    func testVisibleSectionCanBeNotchOccludedWithoutChangingSection() {
        let classifier = MenuBarItemClassifier()

        let result = classifier.classify(
            item: item(isOnScreen: true),
            itemBounds: rect(104, 0, 22, 20),
            controlBounds: MenuBarControlItemBounds(
                hidden: rect(80, 0, 20, 20),
                alwaysHidden: nil
            ),
            frameOfNotch: rect(100, 0, 40, 20)
        )

        XCTAssertEqual(result?.section, .visible)
        guard case .offScreen(.notchOccluded) = result?.visibility else {
            XCTFail("Expected visible-section notch occlusion")
            return
        }
    }

    func testHiddenSectionAlwaysReturnsOnScreenVisibilityClassification() {
        let classifier = MenuBarItemClassifier()

        let result = classifier.classify(
            item: item(isOnScreen: false),
            itemBounds: rect(240, 0, 16, 20),
            controlBounds: MenuBarControlItemBounds(
                hidden: rect(300, 0, 20, 20),
                alwaysHidden: rect(200, 0, 20, 20)
            ),
            frameOfNotch: rect(100, 0, 40, 20)
        )

        XCTAssertEqual(result?.section, .hidden)
        XCTAssertEqual(result?.visibility, .onScreen)
    }
}

