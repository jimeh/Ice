//
//  MenuBarPresentationSurface.swift
//  Ice
//

import Foundation

/// Consumers that present menu bar items with distinct projection policies.
enum MenuBarPresentationSurface: CaseIterable {
    /// The interactive Ice Bar UI.
    case iceBar

    /// The layout bar used in settings/arrangement UI.
    case layoutBar

    /// The search panel.
    case search

    /// The image-capture pipeline.
    case imageCapture

    /// A short log identifier for the surface.
    var logString: String {
        switch self {
        case .iceBar:
            "iceBar"
        case .layoutBar:
            "layoutBar"
        case .search:
            "search"
        case .imageCapture:
            "imageCapture"
        }
    }
}
