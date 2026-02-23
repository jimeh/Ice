//
//  MenuBarSectionClassifierTests.swift
//  Ice
//

import XCTest
@testable import ClassifierCore

final class MenuBarSectionClassifierTests: XCTestCase {
    func testClassifiesVisibleHiddenAndAlwaysHiddenSections() {
        let classifier = MenuBarSectionClassifier()
        let controlBounds = MenuBarControlItemBounds(
            hidden: rect(300, 0, 20, 20),
            alwaysHidden: rect(200, 0, 20, 20)
        )

        XCTAssertEqual(
            classifier.classify(
                itemBounds: rect(340, 0, 16, 20),
                controlBounds: controlBounds
            ),
            .visible
        )
        XCTAssertEqual(
            classifier.classify(
                itemBounds: rect(240, 0, 16, 20),
                controlBounds: controlBounds
            ),
            .hidden
        )
        XCTAssertEqual(
            classifier.classify(
                itemBounds: rect(160, 0, 16, 20),
                controlBounds: controlBounds
            ),
            .alwaysHidden
        )
    }

    func testClassifiesHiddenWithoutAlwaysHiddenControlItem() {
        let classifier = MenuBarSectionClassifier()
        let controlBounds = MenuBarControlItemBounds(
            hidden: rect(300, 0, 20, 20),
            alwaysHidden: nil
        )

        XCTAssertEqual(
            classifier.classify(
                itemBounds: rect(260, 0, 16, 20),
                controlBounds: controlBounds
            ),
            .hidden
        )
        XCTAssertEqual(
            classifier.classify(
                itemBounds: rect(340, 0, 16, 20),
                controlBounds: controlBounds
            ),
            .visible
        )
        XCTAssertNil(
            classifier.classify(
                itemBounds: rect(295, 0, 20, 20),
                controlBounds: controlBounds
            )
        )
    }
}

