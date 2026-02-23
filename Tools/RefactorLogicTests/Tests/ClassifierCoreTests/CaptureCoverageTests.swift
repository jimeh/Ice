//
//  CaptureCoverageTests.swift
//  Ice
//

import Cocoa
@testable import ClassifierCore
import XCTest

final class CaptureCoverageTests: XCTestCase {
    private let calculator = CaptureCoverageCalculator()

    func testCoverageNoneExpected() {
        let coverage = calculator.coverage(for: [], availableTags: [.named("stale")])

        XCTAssertEqual(coverage.status, .noneExpected)
        XCTAssertEqual(coverage.expectedCount, 0)
        XCTAssertEqual(coverage.capturedCount, 0)
        XCTAssertEqual(coverage.missingTags, [])
    }

    func testCoverageComplete() {
        let coverage = calculator.coverage(
            for: [
                captureItem("a"),
                captureItem("b"),
            ],
            availableTags: [
                .named("a"),
                .named("b"),
                .named("stale"),
            ]
        )

        XCTAssertEqual(coverage.status, .complete)
        XCTAssertEqual(coverage.expectedCount, 2)
        XCTAssertEqual(coverage.capturedCount, 2)
        XCTAssertEqual(coverage.missingTags, [])
        XCTAssertTrue(coverage.isComplete)
    }

    func testCoveragePartial() {
        let coverage = calculator.coverage(
            for: [
                captureItem("a"),
                captureItem("b"),
                captureItem("c"),
            ],
            availableTags: [
                .named("a"),
            ]
        )

        XCTAssertEqual(coverage.status, .partial)
        XCTAssertEqual(coverage.expectedCount, 3)
        XCTAssertEqual(coverage.capturedCount, 1)
        XCTAssertEqual(coverage.missingTags, [.named("b"), .named("c")])
        XCTAssertTrue(coverage.hasAnyCapturedItems)
        XCTAssertFalse(coverage.isComplete)
    }

    func testCoverageFailedAll() {
        let coverage = calculator.coverage(
            for: [
                captureItem("a"),
                captureItem("b"),
            ],
            availableTags: []
        )

        XCTAssertEqual(coverage.status, .failedAll)
        XCTAssertEqual(coverage.expectedCount, 2)
        XCTAssertEqual(coverage.capturedCount, 0)
        XCTAssertEqual(coverage.missingTags, [.named("a"), .named("b")])
        XCTAssertFalse(coverage.hasAnyCapturedItems)
        XCTAssertFalse(coverage.isComplete)
    }
}

private func captureItem(_ rawValue: String) -> MenuBarItem {
    MenuBarItem(
        tag: .named(rawValue),
        windowID: 1,
        ownerPID: 1,
        sourcePID: 1,
        bounds: .zero,
        canBeHidden: true,
        isSystemClone: false,
        isControlItem: false,
        isOnScreen: true
    )
}

private extension MenuBarItemTag {
    static func named(_ rawValue: String) -> MenuBarItemTag {
        MenuBarItemTag(rawValue: rawValue)
    }
}
