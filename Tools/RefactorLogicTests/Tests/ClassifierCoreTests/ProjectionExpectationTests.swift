//
//  ProjectionExpectationTests.swift
//  Ice
//

import XCTest
@testable import ClassifierCore

private struct ClassifiedEntry: Equatable {
    let id: String
    let classification: MenuBarItemClassification
}

private enum TemporaryProjection {
    static func hiddenSurfaceItems(_ entries: [ClassifiedEntry]) -> [String] {
        let visibleOffScreen = entries.compactMap { entry -> String? in
            guard entry.classification.section == .visible else {
                return nil
            }
            guard entry.classification.visibility.isOffScreen else {
                return nil
            }
            return entry.id
        }
        let hiddenItems = entries.compactMap { entry -> String? in
            guard entry.classification.section == .hidden else {
                return nil
            }
            return entry.id
        }
        return visibleOffScreen + hiddenItems
    }
}

final class ProjectionExpectationTests: XCTestCase {
    func testHiddenProjectionPrependsVisibleOffScreenItems() {
        let entries = [
            ClassifiedEntry(
                id: "visible-on-screen",
                classification: .init(section: .visible, visibility: .onScreen)
            ),
            ClassifiedEntry(
                id: "visible-off-screen-a",
                classification: .init(
                    section: .visible,
                    visibility: .offScreen(.systemReportedNotOnScreen)
                )
            ),
            ClassifiedEntry(
                id: "hidden-a",
                classification: .init(section: .hidden, visibility: .onScreen)
            ),
            ClassifiedEntry(
                id: "visible-off-screen-b",
                classification: .init(
                    section: .visible,
                    visibility: .offScreen(.systemReportedNotOnScreen)
                )
            ),
            ClassifiedEntry(
                id: "hidden-b",
                classification: .init(section: .hidden, visibility: .onScreen)
            ),
        ]

        XCTAssertEqual(
            TemporaryProjection.hiddenSurfaceItems(entries),
            [
                "visible-off-screen-a",
                "visible-off-screen-b",
                "hidden-a",
                "hidden-b",
            ]
        )
    }
}

