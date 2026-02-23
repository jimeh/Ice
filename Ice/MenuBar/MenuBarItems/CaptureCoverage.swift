//
//  CaptureCoverage.swift
//  Ice
//

import Foundation

/// Explicit image-capture coverage for a projected menu bar section.
struct CaptureCoverage: Equatable {
    /// Coverage classification for the expected item set.
    enum Status: Equatable {
        /// No item images are expected for the section.
        case noneExpected

        /// All expected items have cached images.
        case complete

        /// Some, but not all, expected items have cached images.
        case partial

        /// No expected items have cached images.
        case failedAll
    }

    /// Tags expected to be displayable/capturable for the section.
    let expectedTags: Set<MenuBarItemTag>

    /// Expected tags that currently have cached images available.
    let capturedTags: Set<MenuBarItemTag>

    /// Creates coverage from an expected item set and available cached image tags.
    init(expectedTags: Set<MenuBarItemTag>, availableTags: Set<MenuBarItemTag>) {
        self.expectedTags = expectedTags
        capturedTags = expectedTags.intersection(availableTags)
    }

    /// Number of expected item images.
    var expectedCount: Int {
        expectedTags.count
    }

    /// Number of expected items with a cached image.
    var capturedCount: Int {
        capturedTags.count
    }

    /// Expected tags currently missing a cached image.
    var missingTags: Set<MenuBarItemTag> {
        expectedTags.subtracting(capturedTags)
    }

    /// Coverage status for the expected item set.
    var status: Status {
        guard !expectedTags.isEmpty else {
            return .noneExpected
        }
        guard capturedCount > 0 else {
            return .failedAll
        }
        guard capturedCount < expectedCount else {
            return .complete
        }
        return .partial
    }

    /// Returns whether at least one expected item has a cached image.
    var hasAnyCapturedItems: Bool {
        capturedCount > 0
    }

    /// Returns whether the expected item set is fully covered.
    var isComplete: Bool {
        status == .complete
    }
}

/// Pure helper that computes capture coverage from projected item lists.
struct CaptureCoverageCalculator {
    /// Computes coverage for a projected section from available cached image tags.
    func coverage(
        for expectedItems: [MenuBarItem],
        availableTags: Set<MenuBarItemTag>
    ) -> CaptureCoverage {
        CaptureCoverage(
            expectedTags: Set(expectedItems.map(\.tag)),
            availableTags: availableTags
        )
    }
}
