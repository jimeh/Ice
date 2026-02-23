//
//  MenuBarPresentationProjectorTests.swift
//  Ice
//

import Cocoa
@testable import ClassifierCore
import XCTest

final class MenuBarPresentationProjectorTests: XCTestCase {
    private let projector = MenuBarPresentationProjector()

    func testHiddenIceBarPrependsVisibleOffScreenItems() {
        let snapshot = projectorFixtureSnapshot()

        let items = projector.projectItems(
            from: snapshot,
            for: .iceBar,
            section: .hidden
        )

        XCTAssertEqual(items.map(\.tag), [.named("o1"), .named("o2"), .named("h1")])
    }

    func testVisibleLayoutBarIncludesVisibleOffScreenItems() {
        let snapshot = projectorFixtureSnapshot()

        let items = projector.projectItems(
            from: snapshot,
            for: .layoutBar,
            section: .visible
        )

        XCTAssertEqual(
            items.map(\.tag),
            [.named("o1"), .named("o2"), .named("v1"), .named("v2")]
        )
    }

    func testSearchVisibleIncludesVisibleOffScreenItems() {
        let snapshot = projectorFixtureSnapshot()

        let items = projector.projectItems(
            from: snapshot,
            for: .search,
            section: .visible
        )

        XCTAssertEqual(
            items.map(\.tag),
            [.named("o1"), .named("o2"), .named("v1"), .named("v2")]
        )
    }

    func testHiddenAndAlwaysHiddenExcludeVisibleOffScreenUnlessPolicyAllowsIt() {
        let snapshot = projectorFixtureSnapshot()

        XCTAssertEqual(
            projector.projectItems(
                from: snapshot,
                for: .layoutBar,
                section: .hidden
            )
            .map(\.tag),
            [.named("h1")]
        )
        XCTAssertEqual(
            projector.projectItems(
                from: snapshot,
                for: .search,
                section: .alwaysHidden
            )
            .map(\.tag),
            [.named("a1")]
        )
    }

    func testStableOrderingWithinOffScreenAndSectionGroupsIsPreserved() {
        let snapshot = projectorFixtureSnapshot()

        let hiddenItems = projector.projectItems(
            from: snapshot,
            for: .imageCapture,
            section: .hidden
        )
        let visibleItems = projector.projectItems(
            from: snapshot,
            for: .layoutBar,
            section: .visible
        )

        XCTAssertEqual(
            hiddenItems.map(\.tag),
            [.named("o1"), .named("o2"), .named("h1")]
        )
        XCTAssertEqual(
            visibleItems.map(\.tag),
            [.named("o1"), .named("o2"), .named("v1"), .named("v2")]
        )
    }

    func testTemporarySuppressionHookAppliesOnlyToIceBar() {
        let snapshot = projectorFixtureSnapshot()
        let suppressed: Set<MenuBarItemTag> = [.named("o1"), .named("h1")]

        let iceBarItems = projector.projectItems(
            from: snapshot,
            for: .iceBar,
            section: .hidden,
            temporarilySuppressedTags: suppressed
        )
        let searchItems = projector.projectItems(
            from: snapshot,
            for: .search,
            section: .visible,
            temporarilySuppressedTags: suppressed
        )

        XCTAssertEqual(iceBarItems.map(\.tag), [.named("o2")])
        XCTAssertEqual(
            searchItems.map(\.tag),
            [.named("o1"), .named("o2"), .named("v1"), .named("v2")]
        )
    }
}

private func projectorFixtureSnapshot() -> ObservedMenuBarSnapshot {
    let items = [
        observedItem(tag: .named("a1"), section: .alwaysHidden, visibility: .onScreen, sourceIndex: 0),
        observedItem(tag: .named("h1"), section: .hidden, visibility: .onScreen, sourceIndex: 1),
        observedItem(tag: .named("v1"), section: .visible, visibility: .onScreen, sourceIndex: 2),
        observedItem(
            tag: .named("o1"),
            section: .visible,
            visibility: .offScreen(.systemReportedNotOnScreen),
            sourceIndex: 3,
            isOnScreen: false
        ),
        observedItem(tag: .named("v2"), section: .visible, visibility: .onScreen, sourceIndex: 4),
        observedItem(
            tag: .named("o2"),
            section: .visible,
            visibility: .offScreen(.systemReportedNotOnScreen),
            sourceIndex: 5,
            isOnScreen: false
        ),
    ]

    return ObservedMenuBarSnapshot(
        screenContext: MenuBarScreenContext(
            displayID: nil,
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

private func observedItem(
    tag: MenuBarItemTag,
    section: MenuBarSection.Name,
    visibility: MenuBarItemVisibility,
    sourceIndex: Int,
    isOnScreen: Bool = true
) -> ObservedMenuBarItem {
    let item = MenuBarItem(
        tag: tag,
        windowID: CGWindowID(sourceIndex + 1),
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
