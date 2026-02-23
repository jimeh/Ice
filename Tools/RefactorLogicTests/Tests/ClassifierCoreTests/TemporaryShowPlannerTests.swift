//
//  TemporaryShowPlannerTests.swift
//  Ice
//

import Cocoa
@testable import ClassifierCore
import XCTest

final class TemporaryShowPlannerTests: XCTestCase {
    private let planner = TemporaryShowPlanner()

    func testTemporaryShowLeftBoundaryUsesApplicationMenuNotchAndPadding() {
        let boundary = planner.temporaryShowLeftBoundary(
            screenContext: MenuBarScreenContext(
                displayID: nil,
                screenFrame: rect(0, 0, 500, 24),
                frameOfNotch: rect(120, 0, 20, 24),
                applicationMenuFrame: rect(0, 0, 90, 24)
            )
        )

        XCTAssertEqual(boundary, 178)
    }

    func testTemporaryShowLeftBoundaryFallsBackToScreenInset() {
        let boundary = planner.temporaryShowLeftBoundary(
            screenContext: MenuBarScreenContext(
                displayID: nil,
                screenFrame: rect(10, 0, 500, 24),
                frameOfNotch: nil,
                applicationMenuFrame: nil
            )
        )

        XCTAssertEqual(boundary, 218)
    }

    func testPlanChoosesFirstSortedCandidateThatFits() {
        let target = plannerItem(tag: .named("target"), x: 0, width: 20)
        let skippedSelf = target
        let offScreen = plannerItem(
            tag: .named("offscreen"),
            x: 100,
            width: 10,
            isOnScreen: false
        )
        let cannotHide = plannerItem(
            tag: .named("cannot-hide"),
            x: 100,
            width: 10,
            canBeHidden: false
        )
        let tooFarLeft = plannerItem(tag: .named("a"), x: 60, width: 10)
        let chosen = plannerItem(tag: .named("b"), x: 75, width: 10)
        let later = plannerItem(tag: .named("c"), x: 95, width: 10)

        let plan = planner.plan(
            for: target,
            among: [
                later,
                tooFarLeft,
                chosen,
                skippedSelf,
                offScreen,
                cannotHide,
            ],
            screenContext: MenuBarScreenContext(
                displayID: nil,
                screenFrame: rect(0, 0, 500, 24),
                frameOfNotch: nil,
                applicationMenuFrame: rect(0, 0, 42, 24)
            ),
            bestBounds: \.bounds
        )

        XCTAssertEqual(
            plan,
            TemporaryShowPlan(
                anchorTag: .named("b"),
                placement: .leftOf,
                leftBoundary: 50
            )
        )
    }

    func testPlanReturnsNilWhenNoCandidateFits() {
        let target = plannerItem(tag: .named("target"), x: 0, width: 30)
        let candidate = plannerItem(tag: .named("a"), x: 70, width: 10)

        let plan = planner.plan(
            for: target,
            among: [candidate],
            screenContext: MenuBarScreenContext(
                displayID: nil,
                screenFrame: rect(0, 0, 500, 24),
                frameOfNotch: rect(80, 0, 20, 24),
                applicationMenuFrame: rect(0, 0, 70, 24)
            ),
            bestBounds: \.bounds
        )

        XCTAssertNil(plan)
    }
}

private func plannerItem(
    tag: MenuBarItemTag,
    x: CGFloat,
    width: CGFloat,
    canBeHidden: Bool = true,
    isOnScreen: Bool = true
) -> MenuBarItem {
    MenuBarItem(
        tag: tag,
        windowID: 1,
        ownerPID: 1,
        sourcePID: 1,
        bounds: rect(x, 0, width, 20),
        canBeHidden: canBeHidden,
        isSystemClone: false,
        isControlItem: false,
        isOnScreen: isOnScreen
    )
}

private extension MenuBarItemTag {
    static func named(_ rawValue: String) -> MenuBarItemTag {
        MenuBarItemTag(rawValue: rawValue)
    }
}
