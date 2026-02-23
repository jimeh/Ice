//
//  TemporaryExposureSuppressionPolicy.swift
//  Ice
//

import Foundation

/// Derives temporary-exposure suppression sets from reducer-owned session state.
struct TemporaryExposureSuppressionPolicy {
    /// Returns suppressed tags for the requested presentation surface.
    func suppressedTags(
        for surface: MenuBarPresentationSurface,
        sessions: [MenuBarItemTag: TemporaryExposureSession]
    ) -> Set<MenuBarItemTag> {
        guard supportsTemporarySuppression(surface) else {
            return []
        }

        return Set(
            sessions.values.compactMap { session in
                shouldSuppress(session) ? session.tag : nil
            }
        )
    }

    /// Returns whether the surface applies temporary suppression.
    private func supportsTemporarySuppression(_ surface: MenuBarPresentationSurface) -> Bool {
        switch surface {
        case .iceBar, .search:
            true
        case .layoutBar, .imageCapture:
            false
        }
    }

    /// Returns whether a session should be suppressed for compatibility surfaces.
    private func shouldSuppress(_ session: TemporaryExposureSession) -> Bool {
        guard session.phase != .completed else {
            return false
        }
        if session.phase == .removingWithoutReturn {
            return false
        }
        if session.rehideState.isInFlight {
            return true
        }

        switch session.origin {
        case .hidden, .alwaysHidden:
            return true

        case .visible:
            switch session.observedVisibility {
            case .activelyVisible, .unknown:
                return true
            case .notActivelyVisible:
                return session.rehideState.isQueuedOrActive
            }
        }
    }
}
