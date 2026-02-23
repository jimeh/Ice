//
//  MenuBarPresentationStateBuilderTests.swift
//  Ice
//

import Cocoa
@testable import ClassifierCore
import XCTest

final class MenuBarPresentationStateBuilderTests: XCTestCase {
    private let builder = MenuBarPresentationStateBuilder()
    private let projector = MenuBarPresentationProjector()

    func testBuildReturnsEmptyStateForNilSnapshot() {
        let state = builder.build(
            snapshot: nil,
            projector: projector,
            temporarilySuppressedTags: []
        )

        XCTAssertEqual(state, .empty)
        XCTAssertFalse(state.hasDisplayableItems)
        XCTAssertEqual(state.items(for: .iceBar, section: .hidden), [])
        XCTAssertNil(state.item(for: .named("missing")))
    }

    func testBuildDerivesSurfaceListsSearchIndexAndSuppression() {
        let snapshot = presentationSnapshot(
            displayID: 42,
            items: [
                presentationObservedItem(
                    tag: .named("a1"),
                    section: .alwaysHidden,
                    visibility: .onScreen,
                    sourceIndex: 0
                ),
                presentationObservedItem(
                    tag: .named("h1"),
                    section: .hidden,
                    visibility: .onScreen,
                    sourceIndex: 1
                ),
                presentationObservedItem(
                    tag: .named("v1"),
                    section: .visible,
                    visibility: .onScreen,
                    sourceIndex: 2
                ),
                presentationObservedItem(
                    tag: .named("o1"),
                    section: .visible,
                    visibility: .offScreen(.systemReportedNotOnScreen),
                    sourceIndex: 3,
                    isOnScreen: false
                ),
            ]
        )

        let state = builder.build(
            snapshot: snapshot,
            projector: projector,
            temporarilySuppressedTags: Set([.named("o1"), .named("h1")])
        )

        XCTAssertEqual(state.displayID, 42)
        XCTAssertTrue(state.hasDisplayableItems)

        XCTAssertEqual(
            state.items(for: .iceBar, section: .hidden).map(\.tag),
            []
        )
        XCTAssertEqual(
            state.items(for: .iceBar, section: .visible).map(\.tag),
            [.named("v1")]
        )
        XCTAssertEqual(
            state.items(for: .layoutBar, section: .visible).map(\.tag),
            [.named("o1"), .named("v1")]
        )
        XCTAssertEqual(
            state.items(for: .search, section: .visible).map(\.tag),
            [.named("o1"), .named("v1")]
        )
        XCTAssertEqual(
            state.items(for: .search, section: .hidden).map(\.tag),
            [.named("h1")]
        )
        XCTAssertEqual(
            state.items(for: .imageCapture, section: .hidden).map(\.tag),
            [.named("o1"), .named("h1")]
        )

        XCTAssertEqual(state.item(for: .named("o1"))?.tag, .named("o1"))
        XCTAssertEqual(state.item(for: .named("h1"))?.tag, .named("h1"))
        XCTAssertEqual(state.item(for: .named("a1"))?.tag, .named("a1"))
        XCTAssertNil(state.item(for: .named("missing")))
    }

    func testBuildHasNoDisplayableItemsForEmptySnapshot() {
        let snapshot = presentationSnapshot(displayID: nil, items: [])

        let state = builder.build(
            snapshot: snapshot,
            projector: projector,
            temporarilySuppressedTags: []
        )

        XCTAssertFalse(state.hasDisplayableItems)
        XCTAssertEqual(state.items(for: .layoutBar, section: .visible), [])
        XCTAssertEqual(state.searchIndexByTag, [:])
    }
}

private func presentationSnapshot(
    displayID: CGDirectDisplayID?,
    items: [ObservedMenuBarItem]
) -> ObservedMenuBarSnapshot {
    ObservedMenuBarSnapshot(
        screenContext: MenuBarScreenContext(
            displayID: displayID,
            screenFrame: nil,
            frameOfNotch: nil,
            applicationMenuFrame: nil
        ),
        rawWindowIDOrdering: items.map { $0.item.windowID },
        controlItems: nil,
        items: items,
        fingerprintOrdering: items.map(\.fingerprint),
        diagnostics: SnapshotDiagnostics()
    )
}

private func presentationObservedItem(
    tag: MenuBarItemTag,
    section: MenuBarSection.Name,
    visibility: MenuBarItemVisibility,
    sourceIndex: Int,
    isOnScreen: Bool = true
) -> ObservedMenuBarItem {
    let item = MenuBarItem(
        tag: tag,
        windowID: CGWindowID(sourceIndex + 500),
        ownerPID: 1,
        sourcePID: 1,
        bounds: rect(CGFloat(sourceIndex) * 10, 0, 8, 20),
        canBeHidden: true,
        isSystemClone: false,
        isControlItem: false,
        isOnScreen: isOnScreen
    )

    return ObservedMenuBarItem(
        item: item,
        resolvedBounds: item.bounds,
        sourceIndex: sourceIndex,
        section: section,
        visibility: visibility,
        fingerprint: ObservedMenuBarItemFingerprint(item: item)
    )
}

private extension MenuBarItemTag {
    static func named(_ rawValue: String) -> MenuBarItemTag {
        MenuBarItemTag(rawValue: rawValue)
    }
}
