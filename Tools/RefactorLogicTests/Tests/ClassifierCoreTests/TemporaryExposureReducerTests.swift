//
//  TemporaryExposureReducerTests.swift
//  Ice
//

import Cocoa
@testable import ClassifierCore
import XCTest

final class TemporaryExposureReducerTests: XCTestCase {
    private let reducer = TemporaryExposureReducer()
    private let suppressionPolicy = TemporaryExposureSuppressionPolicy()

    func testHiddenOriginOffScreenQueuesImmediateRehideAndStaysSuppressed() {
        let tag = MenuBarItemTag.named("hidden-temp")
        var state = TemporaryExposureCoordinatorState()

        state = reducer.reduce(
            state: state,
            event: .requestShow(
                tag: tag,
                originSection: .hidden,
                returnDestination: returnDestination(anchor: .named("anchor"))
            )
        )
        .state

        let reduction = reducer.reduce(
            state: state,
            event: .observedSnapshot(snapshot(tag: tag, visibility: .offScreen(.systemReportedNotOnScreen)))
        )

        XCTAssertEqual(
            reduction.state.sessions[tag]?.rehideState,
            .immediateQueued
        )
        XCTAssertTrue(
            reduction.effects.contains(.requestImmediateRehide(Set([tag])))
        )
        XCTAssertEqual(
            suppressionPolicy.suppressedTags(
                for: .iceBar,
                sessions: reduction.state.sessions
            ),
            Set([tag])
        )
    }

    func testVisibleOriginNoLongerVisibleBecomesProjectableAgain() {
        let tag = MenuBarItemTag.named("visible-temp")
        var state = TemporaryExposureCoordinatorState()

        state = reducer.reduce(
            state: state,
            event: .requestShow(
                tag: tag,
                originSection: .visible,
                returnDestination: returnDestination(anchor: .named("anchor"))
            )
        )
        .state

        state = reducer.reduce(
            state: state,
            event: .observedSnapshot(snapshot(tag: tag, visibility: .onScreen))
        )
        .state

        XCTAssertEqual(
            suppressionPolicy.suppressedTags(for: .iceBar, sessions: state.sessions),
            Set([tag])
        )

        state = reducer.reduce(
            state: state,
            event: .observedSnapshot(snapshot(tag: tag, visibility: .offScreen(.systemReportedNotOnScreen)))
        )
        .state

        XCTAssertEqual(
            state.sessions[tag]?.observedVisibility,
            .notActivelyVisible
        )
        XCTAssertEqual(
            suppressionPolicy.suppressedTags(for: .iceBar, sessions: state.sessions),
            []
        )
    }

    func testInFlightRehideStaysSuppressedForVisibleOriginItem() {
        let tag = MenuBarItemTag.named("visible-rehide")
        var state = TemporaryExposureCoordinatorState()

        state = reducer.reduce(
            state: state,
            event: .requestShow(
                tag: tag,
                originSection: .visible,
                returnDestination: returnDestination(anchor: .named("anchor"))
            )
        )
        .state
        state = reducer.reduce(
            state: state,
            event: .observedSnapshot(snapshot(tag: tag, visibility: .offScreen(.systemReportedNotOnScreen)))
        )
        .state

        XCTAssertEqual(
            suppressionPolicy.suppressedTags(for: .iceBar, sessions: state.sessions),
            []
        )

        state = reducer.reduce(
            state: state,
            event: .rehideWorkerStarted(targets: Set([tag]), priority: .immediate)
        )
        .state

        XCTAssertEqual(
            suppressionPolicy.suppressedTags(for: .iceBar, sessions: state.sessions),
            Set([tag])
        )
    }

    func testExplicitRemoveCancelsFutureRehideAndClearsSuppression() {
        let tag = MenuBarItemTag.named("remove-me")
        var state = TemporaryExposureCoordinatorState()

        state = reducer.reduce(
            state: state,
            event: .requestShow(
                tag: tag,
                originSection: .hidden,
                returnDestination: returnDestination(anchor: .named("anchor"))
            )
        )
        .state

        state = reducer.reduce(
            state: state,
            event: .observedSnapshot(snapshot(tag: tag, visibility: .offScreen(.systemReportedNotOnScreen)))
        )
        .state

        let reduction = reducer.reduce(
            state: state,
            event: .removeSession(tag: tag)
        )

        XCTAssertNil(reduction.state.sessions[tag])
        XCTAssertTrue(
            reduction.effects.contains(.cancelImmediateRehide(Set([tag])))
        )
        XCTAssertEqual(
            suppressionPolicy.suppressedTags(for: .iceBar, sessions: reduction.state.sessions),
            []
        )
    }

    func testDuplicateShowRequestsReplaceSingleSessionCleanly() {
        let tag = MenuBarItemTag.named("duplicate")
        var state = TemporaryExposureCoordinatorState()

        state = reducer.reduce(
            state: state,
            event: .requestShow(
                tag: tag,
                originSection: .hidden,
                returnDestination: returnDestination(anchor: .named("anchor-a"))
            )
        )
        .state

        state = reducer.reduce(
            state: state,
            event: .didFailRehide(tag: tag, priority: .immediate)
        )
        .state

        state = reducer.reduce(
            state: state,
            event: .requestShow(
                tag: tag,
                originSection: .visible,
                returnDestination: TemporaryExposureLegacyReturnDestination(
                    position: .rightOf,
                    targetTag: .named("anchor-b")
                )
            )
        )
        .state

        XCTAssertEqual(state.sessions.count, 1)
        XCTAssertEqual(state.sessions[tag]?.origin, .visible)
        XCTAssertEqual(state.sessions[tag]?.originSection, .visible)
        XCTAssertEqual(state.sessions[tag]?.rehideAttempts, 0)
        XCTAssertEqual(state.sessions[tag]?.rehideState, RehideState.none)
        XCTAssertEqual(
            state.sessions[tag]?.returnDestination,
            TemporaryExposureLegacyReturnDestination(
                position: .rightOf,
                targetTag: .named("anchor-b")
            )
        )
    }

    func testDidMoveToTemporaryPositionRequestsForcedSnapshotRefresh() {
        let tag = MenuBarItemTag.named("forced-refresh")
        var state = TemporaryExposureCoordinatorState()

        state = reducer.reduce(
            state: state,
            event: .requestShow(
                tag: tag,
                originSection: .hidden,
                returnDestination: returnDestination(anchor: .named("anchor"))
            )
        )
        .state

        state.sessions[tag]?.phase = .movingToTemporaryPosition

        let reduction = reducer.reduce(
            state: state,
            event: .didMoveToTemporaryPosition(tag: tag)
        )

        XCTAssertEqual(reduction.state.sessions[tag]?.phase, .exposed)
        XCTAssertTrue(
            reduction.effects.contains(
                .requestForcedSnapshotRefresh(after: .milliseconds(200))
            )
        )
        XCTAssertTrue(reduction.effects.contains(.publishCompatibilityState))
    }

    func testRehideTimerAndBlockedStateTransitionsUpdateSessionState() {
        let tag = MenuBarItemTag.named("timer-blocked")
        var state = TemporaryExposureCoordinatorState()

        state = reducer.reduce(
            state: state,
            event: .requestShow(
                tag: tag,
                originSection: .visible,
                returnDestination: returnDestination(anchor: .named("anchor"))
            )
        )
        .state

        state = reducer.reduce(
            state: state,
            event: .rehideTimerScheduled(tags: Set([tag]))
        )
        .state

        XCTAssertEqual(state.sessions[tag]?.rehideState, .timerScheduled)

        state = reducer.reduce(
            state: state,
            event: .rehideBlocked(
                tags: Set([tag]),
                blocker: .recentUserInput,
                priority: .normalTimer
            )
        )
        .state

        XCTAssertEqual(
            state.sessions[tag]?.rehideState,
            .blocked(.recentUserInput, priority: .normalTimer)
        )
    }
}

private func returnDestination(
    anchor: MenuBarItemTag,
    position: TemporaryExposureLegacyReturnDestination.Position = .leftOf
) -> TemporaryExposureLegacyReturnDestination {
    TemporaryExposureLegacyReturnDestination(
        position: position,
        targetTag: anchor
    )
}

private func snapshot(
    tag: MenuBarItemTag,
    visibility: MenuBarItemVisibility,
    section: MenuBarSection.Name = .visible
) -> ObservedMenuBarSnapshot {
    let item = observedItem(
        tag: tag,
        section: section,
        visibility: visibility,
        sourceIndex: 0,
        isOnScreen: !visibility.isOffScreen
    )

    return ObservedMenuBarSnapshot(
        screenContext: MenuBarScreenContext(
            displayID: nil,
            screenFrame: nil,
            frameOfNotch: nil,
            applicationMenuFrame: nil
        ),
        rawWindowIDOrdering: [item.item.windowID],
        controlItems: nil,
        items: [item],
        fingerprintOrdering: [item.fingerprint],
        diagnostics: SnapshotDiagnostics()
    )
}

private func observedItem(
    tag: MenuBarItemTag,
    section: MenuBarSection.Name,
    visibility: MenuBarItemVisibility,
    sourceIndex: Int,
    isOnScreen: Bool
) -> ObservedMenuBarItem {
    let item = MenuBarItem(
        tag: tag,
        windowID: CGWindowID(sourceIndex + 100),
        ownerPID: 1,
        sourcePID: 1,
        bounds: CGRect(x: 10, y: 0, width: 10, height: 20),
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
