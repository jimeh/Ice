//
//  TemporaryExposureReducer.swift
//  Ice
//

import Foundation

/// Pure reducer for temporary exposure session state transitions.
struct TemporaryExposureReducer {
    /// Reducer result including next state and emitted effects.
    struct Reduction {
        /// Next reducer state.
        let state: TemporaryExposureCoordinatorState

        /// Effects emitted by the reducer.
        let effects: [TemporaryExposureEffect]
    }

    /// Reduces state and event into a new state plus effects.
    func reduce(
        state currentState: TemporaryExposureCoordinatorState,
        event: TemporaryExposureEvent
    ) -> Reduction {
        var state = currentState
        var effects = [TemporaryExposureEffect]()

        switch event {
        case .requestShow(let tag, let originSection, let returnDestination):
            state.sessions[tag] = TemporaryExposureSession(
                tag: tag,
                originSection: originSection,
                returnDestination: returnDestination
            )
            effects.append(.publishCompatibilityState)

        case .didClick(let tag, let interfaceWindow):
            guard var session = state.sessions[tag] else {
                break
            }
            session.shownInterfaceWindow = interfaceWindow
            session.interfaceState = if interfaceWindow == nil {
                .interfaceClosed
            } else {
                .interfaceOpen(interfaceWindow)
            }
            state.sessions[tag] = session
            effects.append(.publishCompatibilityState)

        case .didObserveInterfacePresentation(let tag, let isOpen):
            guard var session = state.sessions[tag] else {
                break
            }
            if isOpen {
                session.interfaceState = .interfaceOpen(session.shownInterfaceWindow)
            } else {
                session.interfaceState = .interfaceClosed
            }
            state.sessions[tag] = session
            effects.append(.publishCompatibilityState)

        case .didMoveToTemporaryPosition(let tag):
            guard var session = state.sessions[tag] else {
                break
            }
            session.phase = .exposed
            state.sessions[tag] = session
            effects.append(
                .requestForcedSnapshotRefresh(after: .milliseconds(200))
            )
            effects.append(.publishCompatibilityState)

        case .observedSnapshot(let snapshot):
            let observedByTag = Dictionary(
                uniqueKeysWithValues: snapshot.items.map { ($0.tag, $0) }
            )
            let tags = state.sessions.keys
            for tag in tags {
                guard var session = state.sessions[tag] else {
                    continue
                }
                guard session.phase == .exposed else {
                    continue
                }

                let nextVisibility = observedVisibility(
                    for: tag,
                    observedByTag: observedByTag
                )
                session.observedVisibility = nextVisibility

                switch session.origin {
                case .hidden, .alwaysHidden:
                    if nextVisibility == .activelyVisible {
                        if session.rehideState == .immediateQueued {
                            session.rehideState = .none
                            effects.append(.cancelImmediateRehide([tag]))
                        }
                    } else if nextVisibility == .notActivelyVisible,
                        !session.rehideState.isQueuedOrActive
                    {
                        session.rehideState = .immediateQueued
                        effects.append(.requestImmediateRehide([tag]))
                    }

                case .visible:
                    if nextVisibility == .notActivelyVisible,
                        session.rehideState == .immediateQueued
                    {
                        session.rehideState = .none
                        effects.append(.cancelImmediateRehide([tag]))
                    }
                }

                state.sessions[tag] = session
            }
            effects.append(.publishCompatibilityState)

        case .rehideTimerScheduled(let tags):
            for tag in tags {
                guard var session = state.sessions[tag] else {
                    continue
                }
                guard session.phase == .exposed else {
                    continue
                }
                if session.rehideState == .none {
                    session.rehideState = .timerScheduled
                    state.sessions[tag] = session
                }
            }
            effects.append(.publishCompatibilityState)

        case .rehideBlocked(let tags, let blocker, let priority):
            for tag in tags {
                guard var session = state.sessions[tag] else {
                    continue
                }
                guard session.phase == .exposed else {
                    continue
                }
                session.rehideState = .blocked(blocker, priority: priority)
                state.sessions[tag] = session
            }
            effects.append(.publishCompatibilityState)

        case .rehideWorkerStarted(let targets, let priority):
            state.rehideWorker.isActive = !targets.isEmpty
            state.rehideWorker.activeTags = targets
            for tag in targets {
                guard var session = state.sessions[tag] else {
                    continue
                }
                guard session.phase == .exposed else {
                    continue
                }
                let attempt = max(1, session.rehideAttempts + 1)
                session.rehideState = .inFlight(attempt: attempt, priority: priority)
                state.sessions[tag] = session
            }
            effects.append(.publishCompatibilityState)

        case .rehideRetryScheduled(let tags, let priority):
            for tag in tags {
                guard var session = state.sessions[tag] else {
                    continue
                }
                guard session.phase == .exposed else {
                    continue
                }
                let attempt = max(1, session.rehideAttempts)
                session.rehideState = .retryScheduled(priority: priority, attempt: attempt)
                state.sessions[tag] = session
            }
            effects.append(.publishCompatibilityState)

        case .didRehide(let tag):
            state.rehideWorker.activeTags.remove(tag)
            state.rehideWorker.isActive = !state.rehideWorker.activeTags.isEmpty
            if var session = state.sessions[tag] {
                session.rehideAttempts = 0
                session.rehideState = .none
                session.phase = .completed
                state.sessions.removeValue(forKey: tag)
            }
            effects.append(.cancelImmediateRehide([tag]))
            effects.append(.publishCompatibilityState)

        case .didFailRehide(let tag, let priority):
            state.rehideWorker.activeTags.remove(tag)
            state.rehideWorker.isActive = !state.rehideWorker.activeTags.isEmpty
            guard var session = state.sessions[tag] else {
                break
            }
            guard session.phase == .exposed else {
                break
            }
            session.rehideAttempts += 1
            session.rehideState = .retryScheduled(
                priority: priority,
                attempt: session.rehideAttempts
            )
            state.sessions[tag] = session
            effects.append(.publishCompatibilityState)

        case .removeSession(let tag):
            if var session = state.sessions[tag] {
                session.phase = .removingWithoutReturn
                session.rehideState = .none
            }
            state.rehideWorker.activeTags.remove(tag)
            state.rehideWorker.isActive = !state.rehideWorker.activeTags.isEmpty
            state.sessions.removeValue(forKey: tag)
            effects.append(.cancelImmediateRehide([tag]))
            effects.append(.publishCompatibilityState)
        }

        return Reduction(state: state, effects: effects)
    }

    /// Maps snapshot data to temporary visibility for a tracked session.
    private func observedVisibility(
        for tag: MenuBarItemTag,
        observedByTag: [MenuBarItemTag: ObservedMenuBarItem]
    ) -> ObservedTemporaryVisibility {
        guard let observedItem = observedByTag[tag] else {
            return .unknown
        }
        if observedItem.section == .visible, !observedItem.visibility.isOffScreen {
            return .activelyVisible
        }
        return .notActivelyVisible
    }
}
