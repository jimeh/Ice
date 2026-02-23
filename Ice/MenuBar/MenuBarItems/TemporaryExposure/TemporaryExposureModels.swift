//
//  TemporaryExposureModels.swift
//  Ice
//

import Cocoa

/// Origin section for a temporarily exposed menu bar item.
enum TemporaryExposureOrigin: Equatable {
    /// The item originated in the visible section.
    case visible

    /// The item originated in the hidden section.
    case hidden

    /// The item originated in the always-hidden section.
    case alwaysHidden

    /// Creates an origin from a menu bar section.
    init(section: MenuBarSection.Name) {
        switch section {
        case .visible:
            self = .visible
        case .hidden:
            self = .hidden
        case .alwaysHidden:
            self = .alwaysHidden
        }
    }
}

/// Compatibility representation of the legacy return destination.
struct TemporaryExposureLegacyReturnDestination: Equatable {
    /// Relative placement used to restore an item.
    enum Position: Equatable {
        /// Restore to the left of the target item.
        case leftOf

        /// Restore to the right of the target item.
        case rightOf
    }

    /// Relative position to restore the item to.
    let position: Position

    /// Tag of the anchor item used for restoration.
    let targetTag: MenuBarItemTag
}

/// Minimal reference to an interface window opened by a temporary item click.
struct TemporaryExposureInterfaceWindowRef: Equatable {
    /// Window identifier.
    let windowID: CGWindowID

    /// Owner process identifier, if known.
    let ownerPID: pid_t?
}

/// Top-level phase for a temporary exposure session.
enum SessionPhase: Equatable {
    /// Session has been created but the temporary move has not started.
    case pendingShow

    /// Session is moving to the temporary position.
    case movingToTemporaryPosition

    /// Item is temporarily exposed or awaiting rehide.
    case exposed

    /// Session is being removed without returning item to origin.
    case removingWithoutReturn

    /// Session is complete and can be dropped.
    case completed
}

/// Reducer-level observation of whether the item is still actively visible.
enum ObservedTemporaryVisibility: Equatable {
    /// Snapshot evidence is insufficient to classify the item.
    case unknown

    /// Item is actively visible in the menu bar.
    case activelyVisible

    /// Item is not actively visible in the menu bar.
    case notActivelyVisible
}

/// Reducer-visible state of the item's interface presentation.
enum InterfacePresentationState: Equatable {
    /// Interface state has not been observed yet.
    case unknown

    /// Interface is not currently presented.
    case interfaceClosed

    /// Interface is currently presented.
    case interfaceOpen(TemporaryExposureInterfaceWindowRef?)
}

/// Rehide blocker reasons.
enum RehideBlocker: Equatable {
    /// The menu bar item's UI is still open.
    case interfaceStillOpen

    /// Recent user input means rehide should be delayed.
    case recentUserInput
}

/// Rehide scheduling priority.
enum RehidePriority: Equatable {
    /// Regular timer-driven rehide.
    case normalTimer

    /// Immediate rehide due to hidden-origin visibility loss.
    case immediate
}

/// Rehide state for a temporary exposure session.
enum RehideState: Equatable {
    /// No rehide has been scheduled yet.
    case none

    /// Waiting for the normal rehide timer.
    case timerScheduled

    /// Immediate rehide should run as soon as possible.
    case immediateQueued

    /// Rehide is blocked by a known condition.
    case blocked(RehideBlocker, priority: RehidePriority)

    /// Rehide worker is actively moving the item back.
    case inFlight(attempt: Int, priority: RehidePriority)

    /// Post-rehide correction is in progress.
    case correctionInFlight(attempt: Int)

    /// Rehide failed and a retry has been scheduled.
    case retryScheduled(priority: RehidePriority, attempt: Int)

    /// Returns whether the state is actively performing a rehide/correction.
    var isInFlight: Bool {
        switch self {
        case .inFlight, .correctionInFlight:
            true
        case .none, .timerScheduled, .immediateQueued, .blocked, .retryScheduled:
            false
        }
    }

    /// Returns whether the state represents queued/active rehide work.
    var isQueuedOrActive: Bool {
        switch self {
        case .none, .timerScheduled:
            false
        case .immediateQueued, .blocked, .inFlight, .correctionInFlight, .retryScheduled:
            true
        }
    }
}

/// Explicit reducer-owned session state for a temporarily exposed item.
struct TemporaryExposureSession: Equatable {
    /// Item identifier.
    let tag: MenuBarItemTag

    /// Original menu bar section.
    let origin: TemporaryExposureOrigin

    /// Original section name (legacy compatibility data).
    let originSection: MenuBarSection.Name

    /// Legacy return destination metadata mirrored from the current implementation.
    let returnDestination: TemporaryExposureLegacyReturnDestination

    /// Top-level lifecycle phase.
    var phase: SessionPhase

    /// Reducer-observed visibility state.
    var observedVisibility: ObservedTemporaryVisibility

    /// Reducer-observed interface state.
    var interfaceState: InterfacePresentationState

    /// Last captured interface window reference.
    var shownInterfaceWindow: TemporaryExposureInterfaceWindowRef?

    /// Current rehide sub-state.
    var rehideState: RehideState

    /// Legacy retry attempt count mirrored into session state.
    var rehideAttempts: Int

    /// Creates a new session in the exposed state.
    init(
        tag: MenuBarItemTag,
        originSection: MenuBarSection.Name,
        returnDestination: TemporaryExposureLegacyReturnDestination
    ) {
        self.tag = tag
        self.origin = TemporaryExposureOrigin(section: originSection)
        self.originSection = originSection
        self.returnDestination = returnDestination
        phase = .exposed
        observedVisibility = .unknown
        interfaceState = .unknown
        shownInterfaceWindow = nil
        rehideState = .none
        rehideAttempts = 0
    }
}

/// Serialized rehide worker state mirrored into coordinator state.
struct RehideWorkerState: Equatable {
    /// Whether the worker is currently running.
    var isActive = false

    /// Tags currently being handled by the worker.
    var activeTags = Set<MenuBarItemTag>()
}

/// Reducer-owned state for temporary exposure coordination.
struct TemporaryExposureCoordinatorState: Equatable {
    /// Temporary exposure sessions keyed by item tag.
    var sessions = [MenuBarItemTag: TemporaryExposureSession]()

    /// Rehide worker state.
    var rehideWorker = RehideWorkerState()
}

/// Events sent to the temporary exposure reducer/coordinator.
enum TemporaryExposureEvent {
    /// Creates or replaces a temporary exposure session.
    case requestShow(
        tag: MenuBarItemTag,
        originSection: MenuBarSection.Name,
        returnDestination: TemporaryExposureLegacyReturnDestination
    )

    /// Updates interface/window state after the temporary click path.
    case didClick(
        tag: MenuBarItemTag,
        interfaceWindow: TemporaryExposureInterfaceWindowRef?
    )

    /// Updates interface-open state observed during rehide checks.
    case didObserveInterfacePresentation(tag: MenuBarItemTag, isOpen: Bool)

    /// Updates reducer visibility observations from a snapshot refresh.
    case observedSnapshot(ObservedMenuBarSnapshot)

    /// Indicates a temporary show move succeeded and the item is now exposed.
    case didMoveToTemporaryPosition(tag: MenuBarItemTag)

    /// Marks sessions as waiting on the normal rehide timer.
    case rehideTimerScheduled(tags: Set<MenuBarItemTag>)

    /// Marks sessions as blocked from rehiding.
    case rehideBlocked(
        tags: Set<MenuBarItemTag>,
        blocker: RehideBlocker,
        priority: RehidePriority
    )

    /// Marks rehide worker start for the given targets.
    case rehideWorkerStarted(targets: Set<MenuBarItemTag>, priority: RehidePriority)

    /// Marks retry scheduling after failed rehide attempts.
    case rehideRetryScheduled(tags: Set<MenuBarItemTag>, priority: RehidePriority)

    /// Marks a successful rehide for one tag.
    case didRehide(tag: MenuBarItemTag)

    /// Marks a failed rehide attempt for one tag.
    case didFailRehide(tag: MenuBarItemTag, priority: RehidePriority)

    /// Removes a session without returning the item.
    case removeSession(tag: MenuBarItemTag)
}

/// Side effects emitted by the temporary exposure reducer.
enum TemporaryExposureEffect: Equatable {
    /// Publish compatibility state derived from reducer sessions.
    case publishCompatibilityState

    /// Request immediate rehide for the given tags.
    case requestImmediateRehide(Set<MenuBarItemTag>)

    /// Cancel queued immediate rehide for the given tags.
    case cancelImmediateRehide(Set<MenuBarItemTag>)

    /// Request a forced cache/snapshot refresh after a temporary-show move.
    case requestForcedSnapshotRefresh(after: Duration)
}
