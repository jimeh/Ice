//
//  ReturnPlacementTests.swift
//  Ice
//

import Cocoa
@testable import ClassifierCore
import XCTest

final class ReturnPlacementTests: XCTestCase {
    private let builder = ReturnPlacementPlanBuilder()
    private let verifier = ReturnPlacementVerifier()

    func testPlanBuilderCapturesPrimarySecondaryAndNeighborhood() {
        let items = [
            returnItem(tag: .named("left"), x: 80),
            returnItem(tag: .named("target"), x: 100),
            returnItem(tag: .named("right"), x: 120),
        ]

        let plan = builder.build(
            for: items[1],
            in: items,
            originSection: .hidden
        )

        XCTAssertEqual(plan?.originSection, .hidden)
        XCTAssertEqual(plan?.primaryAnchor, .leftOf(.named("right")))
        XCTAssertEqual(plan?.secondaryAnchors, [.rightOf(.named("left"))])
        XCTAssertEqual(
            plan?.originNeighborhood,
            OriginNeighborhood(
                leftNeighbor: .named("left"),
                rightNeighbor: .named("right"),
                ordinalInSection: 1
            )
        )
        XCTAssertEqual(plan?.sectionFallback, .section(.hidden))
    }

    func testPlanBuilderFallsBackToLeftNeighborWhenNoRightNeighbor() {
        let items = [
            returnItem(tag: .named("left"), x: 80),
            returnItem(tag: .named("target"), x: 100),
        ]

        let plan = builder.build(
            for: items[1],
            in: items,
            originSection: .visible
        )

        XCTAssertEqual(plan?.primaryAnchor, .rightOf(.named("left")))
        XCTAssertEqual(plan?.secondaryAnchors, [])
    }

    func testResolveReturnAnchorFallsBackToSecondaryWhenPrimaryMissing() {
        let plan = ReturnPlacementPlan(
            originSection: .hidden,
            primaryAnchor: .leftOf(.named("missing")),
            secondaryAnchors: [
                .rightOf(.named("left")),
                .leftOf(.named("other")),
            ],
            sectionFallback: .section(.hidden),
            originNeighborhood: OriginNeighborhood(
                leftNeighbor: .named("left"),
                rightNeighbor: .named("missing"),
                ordinalInSection: 1
            )
        )

        let anchor = verifier.resolveReturnAnchor(
            for: plan,
            in: [
                returnItem(tag: .named("left"), x: 80),
                returnItem(tag: .named("target"), x: 100),
            ]
        )

        XCTAssertEqual(anchor, .rightOf(.named("left")))
    }

    func testFallbackDestinationUsesSectionControlItems() {
        let items = sectionClassificationItems(
            targetTag: .named("target"),
            targetX: 80
        )

        XCTAssertEqual(
            verifier.resolveFallbackDestination(for: .section(.visible), in: items),
            TemporaryExposureLegacyReturnDestination(
                position: .rightOf,
                targetTag: .hiddenControlItem
            )
        )
        XCTAssertEqual(
            verifier.resolveFallbackDestination(for: .section(.hidden), in: items),
            TemporaryExposureLegacyReturnDestination(
                position: .leftOf,
                targetTag: .hiddenControlItem
            )
        )
        XCTAssertEqual(
            verifier.resolveFallbackDestination(
                for: .section(.alwaysHidden),
                in: items
            ),
            TemporaryExposureLegacyReturnDestination(
                position: .leftOf,
                targetTag: .alwaysHiddenControlItem
            )
        )
    }

    func testVerifyPlacementReportsCorrectWrongMissingAndUnclassified() {
        let hiddenItems = sectionClassificationItems(
            targetTag: .named("target"),
            targetX: 80
        )

        XCTAssertEqual(
            verifier.verifyPlacement(
                of: .named("target"),
                expected: .hidden,
                in: hiddenItems,
                bestBounds: \.bounds
            ),
            .correctSection
        )
        XCTAssertEqual(
            verifier.verifyPlacement(
                of: .named("target"),
                expected: .visible,
                in: hiddenItems,
                bestBounds: \.bounds
            ),
            .wrongSection(expected: .visible, actual: .hidden)
        )
        XCTAssertEqual(
            verifier.verifyPlacement(
                of: .named("missing"),
                expected: .hidden,
                in: hiddenItems,
                bestBounds: \.bounds
            ),
            .itemMissing
        )
        XCTAssertEqual(
            verifier.verifyPlacement(
                of: .named("target"),
                expected: .hidden,
                in: [returnItem(tag: .named("target"), x: 80)],
                bestBounds: \.bounds
            ),
            .couldNotClassify
        )
    }
}

private func returnItem(tag: MenuBarItemTag, x: CGFloat, width: CGFloat = 10) -> MenuBarItem {
    MenuBarItem(
        tag: tag,
        windowID: 1,
        ownerPID: 1,
        sourcePID: 1,
        bounds: rect(x, 0, width, 20),
        canBeHidden: true,
        isSystemClone: false,
        isControlItem: false,
        isOnScreen: true
    )
}

private func sectionClassificationItems(
    targetTag: MenuBarItemTag,
    targetX: CGFloat
) -> [MenuBarItem] {
    [
        returnItem(tag: .alwaysHiddenControlItem, x: 60),
        returnItem(tag: targetTag, x: targetX),
        returnItem(tag: .hiddenControlItem, x: 100),
    ]
}

private extension MenuBarItemTag {
    static func named(_ rawValue: String) -> MenuBarItemTag {
        MenuBarItemTag(rawValue: rawValue)
    }
}
