//
//  TemporaryShowCoordinatorTests.swift
//  Ice
//

import CoreGraphics
import Testing

@testable import Ice

// MARK: - State Transition Tests

@Suite("TemporaryShowCoordinator State Transitions")
@MainActor
struct CoordinatorStateTransitionTests {
    let coordinator = TemporaryShowCoordinator()

    private func destination() -> MenuBarItemManager.MoveDestination {
        let item = makeItem()
        return .leftOfItem(item)
    }

    @Test func registerShowCreatesActiveRecord() {
        coordinator.registerShow(
            tag: makeTag(),
            returnDestination: destination(),
            originSection: .hidden
        )
        let record = coordinator.record(for: makeTag())
        #expect(record?.state == .active)
    }

    @Test func registerShowForExistingTagResetsToActive() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.markForImmediateRehide(tag)
        #expect(coordinator.record(for: tag)?.state == .awaitingRehide)

        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        #expect(coordinator.record(for: tag)?.state == .active)
    }

    @Test func registerShowForRehidingTagResetsToActive() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        _ = coordinator.beginRehide(for: [tag])
        #expect(coordinator.record(for: tag)?.state == .rehiding)

        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        #expect(coordinator.record(for: tag)?.state == .active)
    }

    @Test func markForImmediateRehideTransitionsActiveToAwaiting() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.markForImmediateRehide(tag)
        #expect(coordinator.record(for: tag)?.state == .awaitingRehide)
    }

    @Test func markForImmediateRehideIsNoOpForNonActive() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .visible
        )
        coordinator.releaseToOffScreen(tag)
        #expect(coordinator.record(for: tag)?.state == .releasedToOffScreen)

        coordinator.markForImmediateRehide(tag)
        #expect(coordinator.record(for: tag)?.state == .releasedToOffScreen)
    }

    @Test func releaseToOffScreenTransitionsState() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .visible
        )
        coordinator.releaseToOffScreen(tag)
        #expect(coordinator.record(for: tag)?.state == .releasedToOffScreen)
    }

    @Test func removeRecordRemovesEntirely() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.removeRecord(for: tag)
        #expect(coordinator.record(for: tag) == nil)
    }

    @Test func removeRecordForNonExistentTagIsNoOp() {
        coordinator.removeRecord(for: makeTag(title: "nonexistent"))
        #expect(coordinator.record(for: makeTag(title: "nonexistent")) == nil)
    }

    @Test func multipleItemsTrackedIndependently() {
        let tag1 = makeTag(title: "Item1")
        let tag2 = makeTag(title: "Item2")
        coordinator.registerShow(
            tag: tag1,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.registerShow(
            tag: tag2,
            returnDestination: destination(),
            originSection: .visible
        )
        coordinator.markForImmediateRehide(tag1)
        #expect(coordinator.record(for: tag1)?.state == .awaitingRehide)
        #expect(coordinator.record(for: tag2)?.state == .active)
    }
}

// MARK: - Suppressed Tags Tests

@Suite("TemporaryShowCoordinator Suppressed Tags")
@MainActor
struct CoordinatorSuppressedTagsTests {
    let coordinator = TemporaryShowCoordinator()

    private func destination() -> MenuBarItemManager.MoveDestination {
        .leftOfItem(makeItem())
    }

    @Test func activeItemIsSuppressed() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        #expect(coordinator.suppressedTags.contains(tag))
    }

    @Test func awaitingRehideItemIsSuppressed() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.markForImmediateRehide(tag)
        #expect(coordinator.suppressedTags.contains(tag))
    }

    @Test func rehidingItemIsSuppressed() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        _ = coordinator.beginRehide(for: [tag])
        #expect(coordinator.suppressedTags.contains(tag))
    }

    @Test func releasedToOffScreenItemIsNotSuppressed() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .visible
        )
        coordinator.releaseToOffScreen(tag)
        #expect(!coordinator.suppressedTags.contains(tag))
    }

    @Test func mixedStatesOnlyNonReleasedSuppressed() {
        let tag1 = makeTag(title: "Active")
        let tag2 = makeTag(title: "Released")
        coordinator.registerShow(
            tag: tag1,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.registerShow(
            tag: tag2,
            returnDestination: destination(),
            originSection: .visible
        )
        coordinator.releaseToOffScreen(tag2)
        #expect(coordinator.suppressedTags.contains(tag1))
        #expect(!coordinator.suppressedTags.contains(tag2))
    }

    @Test func removeRecordUpdatesSuppressedTags() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        #expect(coordinator.suppressedTags.contains(tag))
        coordinator.removeRecord(for: tag)
        #expect(!coordinator.suppressedTags.contains(tag))
    }

    @Test func emptyRecordsEmptySuppressedTags() {
        #expect(coordinator.suppressedTags.isEmpty)
    }
}

// MARK: - Cache Disposition Tests

@Suite("TemporaryShowCoordinator Cache Disposition")
@MainActor
struct CoordinatorCacheDispositionTests {
    let coordinator = TemporaryShowCoordinator()

    private func destination() -> MenuBarItemManager.MoveDestination {
        .leftOfItem(makeItem())
    }

    @Test func hiddenOriginActivelyVisible() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        let disposition = coordinator.cacheDisposition(
            for: tag,
            isActivelyVisible: true,
            isConfirmedNotVisible: false,
            isNotchOccluded: false
        )
        #expect(disposition == .keepInTemporaryPosition)
    }

    @Test func hiddenOriginNotVisible() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        let disposition = coordinator.cacheDisposition(
            for: tag,
            isActivelyVisible: false,
            isConfirmedNotVisible: true,
            isNotchOccluded: false
        )
        #expect(disposition == .suppress)
        #expect(coordinator.record(for: tag)?.state == .awaitingRehide)
    }

    @Test func hiddenOriginAwaitingRehideBecomesVisibleAgain() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.markForImmediateRehide(tag)
        #expect(coordinator.record(for: tag)?.state == .awaitingRehide)

        let disposition = coordinator.cacheDisposition(
            for: tag,
            isActivelyVisible: true,
            isConfirmedNotVisible: false,
            isNotchOccluded: false
        )
        #expect(disposition == .keepInTemporaryPosition)
        #expect(coordinator.record(for: tag)?.state == .active)
    }

    @Test func visibleOriginActivelyVisible() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .visible
        )
        let disposition = coordinator.cacheDisposition(
            for: tag,
            isActivelyVisible: true,
            isConfirmedNotVisible: false,
            isNotchOccluded: false
        )
        #expect(disposition == .keepInTemporaryPosition)
    }

    @Test func visibleOriginConfirmedNotVisible() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .visible
        )
        let disposition = coordinator.cacheDisposition(
            for: tag,
            isActivelyVisible: false,
            isConfirmedNotVisible: true,
            isNotchOccluded: false
        )
        #expect(disposition == .releaseToNormalClassification)
        #expect(
            coordinator.record(for: tag)?.state == .releasedToOffScreen
        )
    }

    @Test func visibleOriginUnknownVisibility() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .visible
        )
        let disposition = coordinator.cacheDisposition(
            for: tag,
            isActivelyVisible: false,
            isConfirmedNotVisible: false,
            isNotchOccluded: false
        )
        #expect(disposition == .suppress)
    }

    @Test func unknownTag() {
        let disposition = coordinator.cacheDisposition(
            for: makeTag(title: "unknown"),
            isActivelyVisible: false,
            isConfirmedNotVisible: false,
            isNotchOccluded: false
        )
        #expect(disposition == .releaseToNormalClassification)
    }

    @Test func notchOccludedHiddenOrigin() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .alwaysHidden
        )
        let disposition = coordinator.cacheDisposition(
            for: tag,
            isActivelyVisible: false,
            isConfirmedNotVisible: true,
            isNotchOccluded: true
        )
        #expect(disposition == .suppress)
        #expect(coordinator.record(for: tag)?.state == .awaitingRehide)
    }
}

// MARK: - Query Method Tests

@Suite("TemporaryShowCoordinator Queries")
@MainActor
struct CoordinatorQueryTests {
    let coordinator = TemporaryShowCoordinator()

    private func destination() -> MenuBarItemManager.MoveDestination {
        .leftOfItem(makeItem())
    }

    @Test func hasActiveRecordsWhenEmpty() {
        #expect(!coordinator.hasActiveRecords)
    }

    @Test func hasActiveRecordsWhenPopulated() {
        coordinator.registerShow(
            tag: makeTag(),
            returnDestination: destination(),
            originSection: .hidden
        )
        #expect(coordinator.hasActiveRecords)
    }

    @Test func recordForTagReturnsCorrectRecord() {
        let tag = makeTag(title: "Specific")
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        #expect(coordinator.record(for: tag)?.tag == tag)
    }

    @Test func recordForTagReturnsNilForUnknown() {
        #expect(coordinator.record(for: makeTag(title: "nope")) == nil)
    }

    @Test func trackedTagsReturnsAllRegistered() {
        let tag1 = makeTag(title: "A")
        let tag2 = makeTag(title: "B")
        coordinator.registerShow(
            tag: tag1,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.registerShow(
            tag: tag2,
            returnDestination: destination(),
            originSection: .visible
        )
        #expect(coordinator.trackedTags == [tag1, tag2])
    }

    @Test func tagsAwaitingRehideOnlyReturnsAwaiting() {
        let tag1 = makeTag(title: "Active")
        let tag2 = makeTag(title: "Awaiting")
        coordinator.registerShow(
            tag: tag1,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.registerShow(
            tag: tag2,
            returnDestination: destination(),
            originSection: .hidden
        )
        coordinator.markForImmediateRehide(tag2)
        #expect(coordinator.tagsAwaitingRehide == [tag2])
    }

    @Test func isSuppressedMatchesSuppressedTags() {
        let tag = makeTag()
        coordinator.registerShow(
            tag: tag,
            returnDestination: destination(),
            originSection: .hidden
        )
        #expect(coordinator.isSuppressed(tag))
        #expect(!coordinator.isSuppressed(makeTag(title: "other")))
    }
}
