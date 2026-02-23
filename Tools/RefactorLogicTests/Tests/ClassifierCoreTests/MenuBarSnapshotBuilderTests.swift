//
//  MenuBarSnapshotBuilderTests.swift
//  Ice
//

import Cocoa
@testable import ClassifierCore
import XCTest

final class MenuBarSnapshotBuilderTests: XCTestCase {
    private let builder = MenuBarSnapshotBuilder()

    func testBuildExtractsControlsAndPreservesSectionOrdering() {
        let alwaysHiddenControl = fixtureItem(
            tag: .alwaysHiddenControlItem,
            windowID: 10,
            bounds: rect(40, 0, 10, 20),
            isControlItem: true
        )
        let hiddenControl = fixtureItem(
            tag: .hiddenControlItem,
            windowID: 11,
            bounds: rect(100, 0, 10, 20),
            isControlItem: true
        )
        let alwaysHidden = fixtureItem(
            tag: .named("always"),
            windowID: 12,
            bounds: rect(10, 0, 12, 20)
        )
        let hidden = fixtureItem(
            tag: .named("hidden"),
            windowID: 13,
            bounds: rect(70, 0, 12, 20)
        )
        let visibleOnScreen = fixtureItem(
            tag: .named("visible"),
            windowID: 14,
            bounds: rect(130, 0, 12, 20)
        )
        let visibleOffScreen = fixtureItem(
            tag: .named("offscreen"),
            windowID: 15,
            bounds: rect(150, 0, 12, 20),
            isOnScreen: false
        )

        let rawItems = [
            alwaysHiddenControl,
            hiddenControl,
            alwaysHidden,
            hidden,
            visibleOnScreen,
            visibleOffScreen,
        ]
        let rawOrdering: [CGWindowID] = [15, 14, 13, 12, 11, 10]

        let snapshot = builder.build(
            rawItems: rawItems,
            screenContext: screenContext(),
            rawWindowIDOrdering: rawOrdering,
            bestBounds: { $0.bounds }
        )

        XCTAssertNotNil(snapshot.controlItems)
        XCTAssertEqual(snapshot.rawWindowIDOrdering, rawOrdering)
        XCTAssertEqual(
            snapshot.items(in: .alwaysHidden).map(\.tag),
            [.named("always")]
        )
        XCTAssertEqual(snapshot.items(in: .hidden).map(\.tag), [.named("hidden")])
        XCTAssertEqual(
            snapshot.visibleOnScreenItems.map(\.tag),
            [.named("visible")]
        )
        XCTAssertEqual(
            snapshot.visibleOffScreenItems.map(\.tag),
            [.named("offscreen")]
        )
        XCTAssertEqual(
            snapshot.fingerprintOrdering.map(\.tag),
            snapshot.items.map(\.tag)
        )
        XCTAssertFalse(snapshot.diagnostics.hasIssues)
    }

    func testBuildCollectsDroppedAndUnclassifiedDiagnostics() {
        let controlItems = MenuBarControlItems(
            hidden: fixtureItem(
                tag: .hiddenControlItem,
                windowID: 21,
                bounds: rect(100, 0, 10, 20),
                isControlItem: true
            ),
            alwaysHidden: fixtureItem(
                tag: .alwaysHiddenControlItem,
                windowID: 22,
                bounds: rect(40, 0, 10, 20),
                isControlItem: true
            ),
            hiddenBounds: rect(100, 0, 10, 20),
            alwaysHiddenBounds: rect(40, 0, 10, 20)
        )
        let notHideable = fixtureItem(
            tag: .named("not-hideable"),
            windowID: 31,
            bounds: rect(130, 0, 10, 20),
            canBeHidden: false
        )
        let systemClone = fixtureItem(
            tag: .named("clone"),
            windowID: 32,
            bounds: rect(135, 0, 10, 20),
            isSystemClone: true
        )
        let unsupportedControl = fixtureItem(
            tag: .hiddenControlItem,
            windowID: 33,
            bounds: rect(140, 0, 10, 20),
            isControlItem: true
        )
        let unclassified = fixtureItem(
            tag: .named("overlap-hidden"),
            windowID: 34,
            bounds: rect(105, 0, 10, 20)
        )
        let missingSourcePID = fixtureItem(
            tag: .named("missing-source"),
            windowID: 35,
            bounds: rect(150, 0, 10, 20),
            sourcePID: nil
        )

        let snapshot = builder.build(
            items: [
                notHideable,
                systemClone,
                unsupportedControl,
                unclassified,
                missingSourcePID,
            ],
            controlItems: controlItems,
            screenContext: screenContext(),
            rawWindowIDOrdering: [35, 34, 33, 32, 31],
            bestBounds: { $0.bounds }
        )

        XCTAssertEqual(snapshot.items.map(\.tag), [.named("missing-source")])
        XCTAssertEqual(
            snapshot.diagnostics.droppedItems.map(\.reason),
            [.notHideable, .systemClone, .unsupportedControlItem]
        )
        XCTAssertEqual(snapshot.diagnostics.unclassifiedItems.count, 1)
        XCTAssertEqual(
            snapshot.diagnostics.unclassifiedItems.first?.item.tag,
            .named("overlap-hidden")
        )
        XCTAssertEqual(
            snapshot.diagnostics.missingSourcePIDItems.map(\.tag),
            [.named("missing-source")]
        )
        XCTAssertTrue(snapshot.diagnostics.hasIssues)
    }

    func testBuildReportsMissingHiddenControlItem() {
        let snapshot = builder.build(
            rawItems: [
                fixtureItem(
                    tag: .alwaysHiddenControlItem,
                    windowID: 41,
                    bounds: rect(40, 0, 10, 20),
                    isControlItem: true
                ),
                fixtureItem(
                    tag: .named("visible"),
                    windowID: 42,
                    bounds: rect(140, 0, 10, 20)
                ),
            ],
            screenContext: screenContext(),
            rawWindowIDOrdering: [42, 41],
            bestBounds: { $0.bounds }
        )

        XCTAssertNil(snapshot.controlItems)
        XCTAssertEqual(snapshot.items.count, 0)
        XCTAssertEqual(
            snapshot.diagnostics.controlItemIssues,
            [.missingHiddenControlItem]
        )
        XCTAssertTrue(snapshot.diagnostics.hasIssues)
    }
}

private func fixtureItem(
    tag: MenuBarItemTag,
    windowID: CGWindowID,
    bounds: CGRect,
    sourcePID: pid_t? = 1,
    canBeHidden: Bool = true,
    isSystemClone: Bool = false,
    isControlItem: Bool = false,
    isOnScreen: Bool = true
) -> MenuBarItem {
    MenuBarItem(
        tag: tag,
        windowID: windowID,
        ownerPID: 1,
        sourcePID: sourcePID,
        bounds: bounds,
        canBeHidden: canBeHidden,
        isSystemClone: isSystemClone,
        isControlItem: isControlItem,
        isOnScreen: isOnScreen
    )
}

private func screenContext(
    displayID: CGDirectDisplayID? = nil,
    screenFrame: CGRect? = nil,
    frameOfNotch: CGRect? = nil,
    applicationMenuFrame: CGRect? = nil
) -> MenuBarScreenContext {
    MenuBarScreenContext(
        displayID: displayID,
        screenFrame: screenFrame,
        frameOfNotch: frameOfNotch,
        applicationMenuFrame: applicationMenuFrame
    )
}

private extension MenuBarItemTag {
    static func named(_ rawValue: String) -> MenuBarItemTag {
        MenuBarItemTag(rawValue: rawValue)
    }
}
