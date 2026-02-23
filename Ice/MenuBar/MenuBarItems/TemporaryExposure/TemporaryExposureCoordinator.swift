//
//  TemporaryExposureCoordinator.swift
//  Ice
//

import Foundation

/// Main-actor store for temporary exposure reducer state and compatibility publication.
@MainActor
final class TemporaryExposureCoordinator {
    /// Callback used for reducer effects.
    typealias EffectHandler = (TemporaryExposureEffect) -> Void

    /// Callback used for compatibility tag publication.
    typealias CompatibilityHandler = (Set<MenuBarItemTag>) -> Void

    /// Current reducer-owned state.
    private(set) var state = TemporaryExposureCoordinatorState()

    /// Current compatibility set derived for legacy consumers.
    private(set) var temporarilyShownItemTags = Set<MenuBarItemTag>()

    private let reducer = TemporaryExposureReducer()
    private let suppressionPolicy = TemporaryExposureSuppressionPolicy()
    private let handleEffect: EffectHandler
    private let publishCompatibility: CompatibilityHandler

    /// Creates a coordinator with optional effect and publication callbacks.
    init(
        handleEffect: @escaping EffectHandler = { _ in },
        publishCompatibility: @escaping CompatibilityHandler = { _ in }
    ) {
        self.handleEffect = handleEffect
        self.publishCompatibility = publishCompatibility
    }

    /// Sends an event through the reducer/store loop.
    func send(_ event: TemporaryExposureEvent) {
        let reduction = reducer.reduce(state: state, event: event)
        state = reduction.state
        assertStateInvariants()
        publishDerivedCompatibilityState()

        for effect in reduction.effects {
            handleEffect(effect)
        }
    }

    /// Returns suppression tags for a given surface from current state.
    func suppressedTags(for surface: MenuBarPresentationSurface) -> Set<MenuBarItemTag> {
        suppressionPolicy.suppressedTags(for: surface, sessions: state.sessions)
    }

    /// Returns whether any temporary exposure sessions are currently tracked.
    var hasSessions: Bool {
        !state.sessions.isEmpty
    }

    /// Returns tags currently queued for immediate rehide work.
    var immediateRehideTags: Set<MenuBarItemTag> {
        Set(
            state.sessions.values.compactMap { session in
                guard session.phase == .exposed else {
                    return nil
                }

                switch session.rehideState {
                case .immediateQueued:
                    return session.tag
                case .blocked(_, let priority),
                    .inFlight(_, let priority),
                    .retryScheduled(let priority, _):
                    return priority == .immediate ? session.tag : nil
                case .none, .timerScheduled, .correctionInFlight:
                    return nil
                }
            }
        )
    }

    /// Publishes compatibility state derived from reducer sessions.
    private func publishDerivedCompatibilityState() {
        let nextTags = suppressedTags(for: .iceBar)
        guard nextTags != temporarilyShownItemTags else {
            return
        }
        temporarilyShownItemTags = nextTags
        publishCompatibility(nextTags)
    }

    /// Checks reducer invariants in debug builds.
    private func assertStateInvariants() {
        #if DEBUG
        let suppressed = suppressedTags(for: .iceBar)

        let inFlightTags = state.sessions.values.compactMap { session -> MenuBarItemTag? in
            if case .inFlight = session.rehideState {
                return session.tag
            }
            return nil
        }

        for session in state.sessions.values {
            assert(
                !(session.phase == .completed && suppressed.contains(session.tag)),
                "Completed temporary exposure session remained suppressed"
            )

            if session.origin != .visible {
                assert(
                    suppressed.contains(session.tag),
                    "Hidden-origin temporary exposure session lost suppression before completion"
                )
            }

            if session.phase == .completed {
                assert(
                    session.rehideState == .none,
                    "Completed temporary exposure session had non-empty rehide state"
                )
            }

            if session.phase == .pendingShow {
                if case .interfaceOpen = session.interfaceState {
                    assertionFailure(
                        "Pending-show temporary exposure session cannot have open interface"
                    )
                }
            }

            if session.phase == .removingWithoutReturn {
                assert(
                    session.rehideState == .none,
                    "Removing-without-return session must not retain rehide work"
                )
            }

            if session.origin == .visible,
                session.phase == .exposed,
                session.observedVisibility == .notActivelyVisible,
                session.rehideState == .none
            {
                assert(
                    !suppressed.contains(session.tag),
                    "Visible-origin non-visible session should be projectable again"
                )
            }
        }

        assert(
            Set(inFlightTags).count == inFlightTags.count,
            "Duplicate in-flight rehide session tags detected"
        )

        if state.rehideWorker.isActive {
            assert(
                !state.rehideWorker.activeTags.isEmpty,
                "Active rehide worker must have active tags"
            )
            let inFlightSet = Set(inFlightTags)
            assert(
                inFlightSet.isSubset(of: state.rehideWorker.activeTags) ||
                    state.rehideWorker.activeTags.isSubset(of: inFlightSet),
                "Rehide worker active tags and in-flight sessions diverged"
            )
        } else {
            assert(
                state.rehideWorker.activeTags.isEmpty,
                "Inactive rehide worker cannot retain active tags"
            )
        }
        #endif
    }
}
