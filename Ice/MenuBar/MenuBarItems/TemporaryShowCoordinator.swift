//
//  TemporaryShowCoordinator.swift
//  Ice
//

import Cocoa
import Combine
import OSLog

/// Lifecycle states for a temporarily shown menu bar item.
enum TemporaryItemState: Equatable {
    /// Item has been moved to the visible area and is actively shown.
    case active

    /// Item was active but got pushed off-screen. Queued for
    /// immediate rehide. Still suppressed from IceBar.
    case awaitingRehide

    /// Item is currently being moved back to its origin section.
    case rehiding

    /// Item originated from the visible section and is no longer
    /// actively visible. It should appear in IceBar as off-screen
    /// content (not suppressed).
    case releasedToOffScreen
}

/// Record for a temporarily shown menu bar item.
struct TemporaryItemRecord {
    let tag: MenuBarItemTag
    let returnDestination: MenuBarItemManager.MoveDestination
    let originSection: MenuBarSection.Name
    var state: TemporaryItemState
    var shownInterfaceWindow: WindowInfo?
    var rehideAttempts: Int = 0

    /// Whether the menu bar item's interface is showing.
    var isShowingInterface: Bool {
        guard
            let window = shownInterfaceWindow,
            let current = WindowInfo(windowID: window.windowID)
        else {
            return false
        }
        if
            current.layer != CGWindowLevelForKey(.popUpMenuWindow),
            current.layer != CGWindowLevelForKey(.popUpMenuWindow) - 1,
            current.layer != CGWindowLevelForKey(.statusWindow),
            current.layer != CGWindowLevelForKey(.mainMenuWindow),
            let app = current.owningApplication
        {
            return app.isActive && current.isOnScreen
        }
        return current.isOnScreen
    }
}

/// Coordinates the lifecycle of temporarily shown menu bar items.
///
/// Owns all mutable state related to temporary showing, including
/// per-item state tracking, rehide scheduling, and IceBar
/// suppression tag publishing.
@MainActor
final class TemporaryShowCoordinator: ObservableObject {
    /// Per-item state records, keyed by tag.
    private var records = [MenuBarItemTag: TemporaryItemRecord]()

    /// Tags that should be filtered out of IceBar display.
    @Published private(set) var suppressedTags = Set<MenuBarItemTag>()

    /// A timer for rehiding temporarily shown menu bar items.
    private var rehideTimer: Timer?

    /// Pending task for retrying immediate rehide attempts.
    private var immediateRehideTask: Task<Void, Never>?

    /// Pending task for post-show visibility refresh.
    private var visibilityRefreshTask: Task<Void, Never>?

    /// Serialization flag — prevents overlapping rehide operations.
    private(set) var isRehiding = false

    /// Logger for the coordinator.
    private nonisolated let logger = Logger(
        category: "TemporaryShowCoordinator"
    )

    /// Timing constants.
    enum Timing {
        /// Delay before forced post-show visibility refresh.
        static let visibilityRefreshDelay: Duration = .milliseconds(200)

        /// Retry interval for immediate rehide after failure.
        static let immediateRehideRetryInterval: TimeInterval = 1

        /// Retry interval for scheduled rehide after failure.
        static let scheduledRehideRetryInterval: TimeInterval = 3

        /// Max rehide attempts before escalating to retry.
        static let maxRehideAttempts = 3
    }

    /// The shared app state.
    private(set) weak var appState: AppState?

    /// Sets up the coordinator.
    func performSetup(with appState: AppState) {
        self.appState = appState
    }

    // MARK: - Suppression Tag Sync

    /// Recomputes the set of tags that should be suppressed from
    /// IceBar. Called after any state change.
    private func syncSuppressedTags() {
        suppressedTags = Set(
            records.filter { _, record in
                switch record.state {
                case .active, .awaitingRehide, .rehiding:
                    return true
                case .releasedToOffScreen:
                    return false
                }
            }.keys
        )
    }

    // MARK: - State Queries

    /// Whether any items are currently tracked.
    var hasActiveRecords: Bool {
        !records.isEmpty
    }

    /// Returns the record for the given tag, if it exists.
    func record(for tag: MenuBarItemTag) -> TemporaryItemRecord? {
        records[tag]
    }

    /// All tags with records.
    var trackedTags: Set<MenuBarItemTag> {
        Set(records.keys)
    }

    /// Tags currently awaiting immediate rehide.
    var tagsAwaitingRehide: Set<MenuBarItemTag> {
        Set(
            records
                .filter { $0.value.state == .awaitingRehide }
                .keys
        )
    }

    /// Whether a specific tag is in active suppression.
    func isSuppressed(_ tag: MenuBarItemTag) -> Bool {
        suppressedTags.contains(tag)
    }

    // MARK: - State Mutations

    /// Registers a new temporarily shown item or updates an
    /// existing one to active state.
    func registerShow(
        tag: MenuBarItemTag,
        returnDestination: MenuBarItemManager.MoveDestination,
        originSection: MenuBarSection.Name
    ) {
        if records[tag] != nil {
            records[tag]?.state = .active
        } else {
            records[tag] = TemporaryItemRecord(
                tag: tag,
                returnDestination: returnDestination,
                originSection: originSection,
                state: .active
            )
        }
        syncSuppressedTags()
    }

    /// Marks an item as having had its interface shown.
    func setInterfaceWindow(
        _ window: WindowInfo?,
        for tag: MenuBarItemTag
    ) {
        records[tag]?.shownInterfaceWindow = window
    }

    /// Transitions an active item to awaitingRehide.
    func markForImmediateRehide(_ tag: MenuBarItemTag) {
        guard records[tag]?.state == .active else { return }
        records[tag]?.state = .awaitingRehide
        syncSuppressedTags()
    }

    /// Transitions a visible-origin item to released state.
    func releaseToOffScreen(_ tag: MenuBarItemTag) {
        guard records[tag] != nil else { return }
        records[tag]?.state = .releasedToOffScreen
        syncSuppressedTags()
    }

    /// Removes a record entirely.
    func removeRecord(for tag: MenuBarItemTag) {
        records.removeValue(forKey: tag)
        syncSuppressedTags()
    }

    // MARK: - Cache Integration

    /// Cache disposition for a temporarily shown item.
    enum CacheDisposition {
        /// Keep the item in its temporary position.
        case keepInTemporaryPosition

        /// Suppress the item from cache entirely.
        case suppress

        /// Release: let the item fall through to normal cache
        /// classification.
        case releaseToNormalClassification
    }

    /// Called during each cache pass for items that have a
    /// temporary-show record.
    func cacheDisposition(
        for tag: MenuBarItemTag,
        isActivelyVisible: Bool,
        isConfirmedNotVisible: Bool,
        isNotchOccluded: Bool
    ) -> CacheDisposition {
        guard let record = records[tag] else {
            return .releaseToNormalClassification
        }

        switch record.originSection {
        case .hidden, .alwaysHidden:
            if isActivelyVisible {
                if record.state == .awaitingRehide {
                    records[tag]?.state = .active
                    syncSuppressedTags()
                }
                return .keepInTemporaryPosition
            }
            if record.state == .active {
                records[tag]?.state = .awaitingRehide
                syncSuppressedTags()
            }
            return .suppress

        case .visible:
            if isActivelyVisible {
                return .keepInTemporaryPosition
            }
            if isConfirmedNotVisible {
                if record.state != .releasedToOffScreen {
                    records[tag]?.state = .releasedToOffScreen
                    syncSuppressedTags()
                }
                return .releaseToNormalClassification
            }
            return .suppress
        }
    }

    // MARK: - Rehide Scheduling

    /// Schedules the rehide timer for a scheduled (non-immediate)
    /// rehide.
    func scheduleRehide(interval: TimeInterval? = nil) {
        guard let appState else { return }
        let resolvedInterval = interval
            ?? appState.settings.advanced.tempShowInterval
        logger.debug(
            """
            Running rehide timer for interval: \
            \(resolvedInterval, format: .fixed, privacy: .public)
            """
        )
        rehideTimer?.invalidate()
        rehideTimer = .scheduledTimer(
            withTimeInterval: resolvedInterval,
            repeats: false
        ) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            logger.debug("Rehide timer fired")
            Task { @MainActor in
                await self.appState?.itemManager
                    .rehideTemporarilyShownItems(
                        matching: nil,
                        retryInterval: Timing
                            .scheduledRehideRetryInterval
                    )
            }
        }
    }

    /// Cancels the rehide timer.
    func cancelRehideTimer() {
        rehideTimer?.invalidate()
        rehideTimer = nil
    }

    /// Schedules immediate rehide for tags in awaitingRehide state.
    func scheduleImmediateRehideIfNeeded(
        after delay: Duration? = nil
    ) {
        let tags = tagsAwaitingRehide
        guard !tags.isEmpty else {
            immediateRehideTask?.cancel()
            immediateRehideTask = nil
            return
        }
        guard !isRehiding else { return }

        if let delay {
            immediateRehideTask?.cancel()
            immediateRehideTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: delay)
                } catch { return }
                guard let self else { return }
                await self.appState?.itemManager
                    .rehideTemporarilyShownItems(
                        matching: tags,
                        retryInterval: Timing
                            .immediateRehideRetryInterval
                    )
            }
            return
        }

        immediateRehideTask?.cancel()
        immediateRehideTask = nil

        Task { [weak self] in
            guard let self else { return }
            await self.appState?.itemManager
                .rehideTemporarilyShownItems(
                    matching: tags,
                    retryInterval: Timing
                        .immediateRehideRetryInterval
                )
        }
    }

    /// Runs a coalesced forced cache refresh after temporary-show
    /// moves.
    func scheduleVisibilityRefresh() {
        visibilityRefreshTask?.cancel()
        visibilityRefreshTask = Task { [weak self] in
            do {
                guard let self else { return }
                try await Task.sleep(
                    for: Timing.visibilityRefreshDelay
                )
                self.logger.debug(
                    "Running forced post-show visibility refresh"
                )
                await self.appState?.itemManager
                    .cacheItemsRegardless(allowRecentMove: true)
                self.logger.debug(
                    "Finished forced post-show visibility refresh"
                )
            } catch {
                self?.logger.debug(
                    """
                    Cancelled/coalesced forced post-show \
                    visibility refresh
                    """
                )
            }
        }
    }

    // MARK: - Rehide State Management

    /// Transitions target records to `.rehiding` state before
    /// execution begins.
    func beginRehide(
        for tags: Set<MenuBarItemTag>
    ) -> [MenuBarItemTag: TemporaryItemRecord] {
        isRehiding = true
        var toRehide = [MenuBarItemTag: TemporaryItemRecord]()
        for tag in tags {
            guard let record = records[tag] else { continue }
            records[tag]?.state = .rehiding
            toRehide[tag] = record
        }
        syncSuppressedTags()
        return toRehide
    }

    /// Called after a single item was successfully rehidden.
    func completeRehide(for tag: MenuBarItemTag) {
        removeRecord(for: tag)
    }

    /// Called after a single item failed to rehide.
    func failRehide(for tag: MenuBarItemTag) {
        guard records[tag] != nil else { return }
        records[tag]?.rehideAttempts += 1
        let attempts = records[tag]?.rehideAttempts ?? 0
        if attempts >= Timing.maxRehideAttempts {
            records[tag]?.rehideAttempts = 0
        }
        records[tag]?.state = .awaitingRehide
    }

    /// Called when all rehide processing for a batch is done.
    func endRehide(
        failedTags: Set<MenuBarItemTag>,
        wasScheduledRehide: Bool
    ) {
        isRehiding = false
        syncSuppressedTags()

        if !failedTags.isEmpty {
            let interval = wasScheduledRehide
                ? Timing.scheduledRehideRetryInterval
                : Timing.immediateRehideRetryInterval
            if wasScheduledRehide {
                scheduleRehide(interval: interval)
            } else {
                scheduleImmediateRehideIfNeeded(
                    after: .seconds(interval)
                )
            }
        }

        scheduleImmediateRehideIfNeeded()
    }

    /// Checks whether any records in the given set are showing
    /// their interface.
    func anyShowingInterface(
        in tags: Set<MenuBarItemTag>
    ) -> Bool {
        tags.contains { tag in
            records[tag]?.isShowingInterface ?? false
        }
    }

    /// Returns all currently tracked tags.
    var allTags: Set<MenuBarItemTag> {
        Set(records.keys)
    }
}
