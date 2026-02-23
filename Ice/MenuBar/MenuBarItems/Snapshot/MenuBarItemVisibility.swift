//
//  MenuBarItemVisibility.swift
//  Ice
//

import Cocoa

/// Snapshot-level reason why a visible-section item is treated as off-screen.
enum OffScreenReason: Equatable {
    /// macOS reports the item's window as not on screen.
    case systemReportedNotOnScreen

    /// The item is significantly occluded by the notch.
    case notchOccluded(NotchOcclusionEvidence)

    /// Creates a snapshot off-screen reason from classifier output.
    init(_ reason: MenuBarItemOffScreenReason) {
        switch reason {
        case .systemReportedNotOnScreen:
            self = .systemReportedNotOnScreen
        case .notchOccluded(let evidence):
            self = .notchOccluded(evidence)
        }
    }
}

/// Snapshot-level visibility of a menu bar item within its section.
enum MenuBarItemVisibility: Equatable {
    /// The item is actively visible in the menu bar.
    case onScreen

    /// The item belongs to the visible section but is not actively visible.
    case offScreen(OffScreenReason)

    /// Returns whether the item is considered off-screen.
    var isOffScreen: Bool {
        if case .offScreen = self {
            return true
        }
        return false
    }

    /// Creates snapshot visibility from classifier output.
    init(_ classification: OffScreenVisibilityClassification) {
        switch classification {
        case .onScreen:
            self = .onScreen
        case .offScreen(let reason):
            self = .offScreen(OffScreenReason(reason))
        }
    }
}
