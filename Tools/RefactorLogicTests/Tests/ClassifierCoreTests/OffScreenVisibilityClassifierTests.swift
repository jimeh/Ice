//
//  OffScreenVisibilityClassifierTests.swift
//  Ice
//

import XCTest
@testable import ClassifierCore

final class OffScreenVisibilityClassifierTests: XCTestCase {
    func testNotchRangeAppliesHorizontalTolerance() {
        let classifier = OffScreenVisibilityClassifier(
            heuristics: .init(
                horizontalTolerance: 6,
                minimumOverlapWidth: 8,
                minimumOverlapFraction: 0.55
            )
        )

        let range = classifier.notchHorizontalRange(
            frameOfNotch: rect(100, 0, 40, 20)
        )

        XCTAssertEqual(range?.lowerBound, 94)
        XCTAssertEqual(range?.upperBound, 146)
    }

    func testSystemReportedNotOnScreenAlwaysClassifiesAsOffScreen() {
        let classifier = OffScreenVisibilityClassifier()

        let result = classifier.classify(
            item: item(isOnScreen: false),
            itemBounds: rect(200, 0, 16, 20),
            frameOfNotch: nil
        )

        XCTAssertEqual(result, .offScreen(.systemReportedNotOnScreen))
    }

    func testNotchOcclusionRequiresMeaningfulOverlapAndCenterUnderNotch() {
        let classifier = OffScreenVisibilityClassifier()
        let frameOfNotch = rect(100, 0, 40, 20)

        let smallOverlap = rect(87, 0, 14, 20)
        XCTAssertNil(
            classifier.notchOcclusionEvidence(
                itemBounds: smallOverlap,
                frameOfNotch: frameOfNotch
            )
        )

        let centerCheckClassifier = OffScreenVisibilityClassifier(
            heuristics: .init(
                horizontalTolerance: 6,
                minimumOverlapWidth: 8,
                minimumOverlapFraction: 0.1
            )
        )
        let centerOutside = rect(138, 0, 20, 20)
        XCTAssertNil(
            centerCheckClassifier.notchOcclusionEvidence(
                itemBounds: centerOutside,
                frameOfNotch: frameOfNotch
            )
        )
    }

    func testNotchOcclusionClassificationAtThreshold() {
        let classifier = OffScreenVisibilityClassifier()
        let frameOfNotch = rect(100, 0, 40, 20)
        let itemBounds = rect(102, 0, 20, 20)

        let result = classifier.classify(
            item: item(isOnScreen: true),
            itemBounds: itemBounds,
            frameOfNotch: frameOfNotch
        )

        guard case .offScreen(.notchOccluded(let evidence)) = result else {
            XCTFail("Expected notch occlusion classification")
            return
        }
        XCTAssertGreaterThanOrEqual(evidence.overlapWidth, evidence.requiredOverlap)
        XCTAssertEqual(evidence.notchRange.lowerBound, 94)
        XCTAssertEqual(evidence.notchRange.upperBound, 146)
    }

    func testNearNotchItemCanRemainOnScreenRegressionCase() {
        let classifier = OffScreenVisibilityClassifier()
        let frameOfNotch = rect(100, 0, 40, 20)

        let itemBounds = rect(84, 0, 20, 20)

        let result = classifier.classify(
            item: item(isOnScreen: true),
            itemBounds: itemBounds,
            frameOfNotch: frameOfNotch
        )

        XCTAssertEqual(result, .onScreen)
    }
}
