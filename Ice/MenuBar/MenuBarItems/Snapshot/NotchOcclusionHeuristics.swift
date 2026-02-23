//
//  NotchOcclusionHeuristics.swift
//  Ice
//

import Cocoa

/// Heuristics used to classify menu bar items as notch-occluded.
struct NotchOcclusionHeuristics: Equatable {
    /// Horizontal padding applied to the notch frame before overlap checks.
    var horizontalTolerance: CGFloat = 6

    /// Minimum overlap width required for notch occlusion.
    var minimumOverlapWidth: CGFloat = 8

    /// Fraction of item width that must overlap the notch.
    var minimumOverlapFraction: CGFloat = 0.55
}
