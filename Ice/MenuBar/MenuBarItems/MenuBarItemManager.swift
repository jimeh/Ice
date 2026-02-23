//
//  MenuBarItemManager.swift
//  Ice
//

import Cocoa
import Combine
import OSLog

/// Manager for menu bar items.
@MainActor
final class MenuBarItemManager: ObservableObject {
    private enum LogPrefix {
        static let snapshotRefresh = "[snapshot-refresh]"
        static let classification = "[classification]"
        static let tempExposure = "[temp-exposure]"
        static let rehide = "[rehide]"
        static let projector = "[projector]"
    }

    /// The current cache of menu bar items.
    @Published private(set) var itemCache = ItemCache(displayID: nil)

    /// Shadow snapshot built in parallel with the legacy cache.
    @Published private(set) var observedSnapshot: ObservedMenuBarSnapshot?

    /// Projected presentation state for UI/capture consumers.
    @Published private(set) var presentationState = MenuBarPresentationState.empty

    /// Logger for the menu bar item manager.
    private nonisolated let logger = Logger.menuBarItemManager

    /// Actor for managing menu bar item cache operations.
    private let cacheActor = CacheActor()

    /// Builder for normalized menu bar snapshots.
    private let snapshotBuilder = MenuBarSnapshotBuilder()

    /// Builder for surface-specific presentation state aggregates.
    private let presentationStateBuilder = MenuBarPresentationStateBuilder()

    /// Projector for surface-specific snapshot presentations.
    private let presentationProjector = MenuBarPresentationProjector()

    /// Planner for temporary-show placement.
    private let temporaryShowPlanner = TemporaryShowPlanner()

    /// Builder for richer return placement metadata.
    private let returnPlacementPlanBuilder = ReturnPlacementPlanBuilder()

    /// Verifier for temporary return placement and section correction.
    private let returnPlacementVerifier = ReturnPlacementVerifier()

    /// Performer for low-level menu bar item move/click actions.
    private let actionPerformer = MenuBarItemActionPerformer(
        logger: .menuBarItemManager
    )

    /// Adapter-mode coordinator for temporary exposure reducer state.
    private lazy var temporaryExposureCoordinator = TemporaryExposureCoordinator(
        handleEffect: { [weak self] effect in
            self?.handleTemporaryExposureEffect(effect)
        },
        publishCompatibility: { [weak self] tags in
            self?.temporarilyShownItemTags = tags
        }
    )

    /// Scheduler for temporary exposure timers and serialized rehide work.
    private let temporaryExposureScheduler = TemporaryExposureScheduler()

    #if DEBUG
    /// Comparator for snapshot/legacy parity checks in debug builds.
    private let snapshotParityComparator = MenuBarSnapshotParityComparator()
    #endif

    /// Contexts for temporarily shown menu bar items.
    private var temporarilyShownItemContexts = [TemporarilyShownItemContext]()

    /// Tags of items that are currently temporarily shown.
    @Published private(set) var temporarilyShownItemTags = Set<MenuBarItemTag>()

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()

    /// The shared app state.
    private(set) weak var appState: AppState?

    /// Sets up the manager.
    func performSetup(with appState: AppState) async {
        self.appState = appState
        actionPerformer.performSetup(with: appState)
        await cacheItemsRegardless()
        configureCancellables(with: appState)
    }

    /// Configures the internal observers for the manager.
    private func configureCancellables(with appState: AppState) {
        var c = Set<AnyCancellable>()

        NSWorkspace.shared.publisher(for: \.runningApplications)
            .delay(for: 0.25, scheduler: DispatchQueue.main)
            .discardMerge(Timer.publish(every: 5, on: .main, in: .default).autoconnect())
            .debounce(for: 1, scheduler: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else {
                    return
                }
                Task {
                    await self.cacheItemsIfNeeded()
                }
            }
            .store(in: &c)

        appState.navigationState.$settingsNavigationIdentifier
            .sink { [weak self] identifier in
                guard let self, identifier == .menuBarLayout else {
                    return
                }
                Task {
                    await self.cacheItemsRegardless()
                }
            }
            .store(in: &c)

        cancellables = c
    }

    /// Returns a Boolean value that indicates whether the most recent
    /// menu bar item move operation occurred within the given duration.
    func lastMoveOperationOccurred(within duration: Duration) -> Bool {
        actionPerformer.lastMoveOccurred(within: duration)
    }

    /// Handles reducer effects emitted by the temporary exposure coordinator.
    private func handleTemporaryExposureEffect(_ effect: TemporaryExposureEffect) {
        switch effect {
        case .publishCompatibilityState:
            break
        case .requestImmediateRehide(let tags):
            logger.debug(
                """
                \(LogPrefix.tempExposure, privacy: .public) Coordinator requested \
                immediate rehide for tags: \(Array(tags), privacy: .public)
                """
            )
        case .cancelImmediateRehide(let tags):
            logger.debug(
                """
                \(LogPrefix.tempExposure, privacy: .public) Coordinator cancelled \
                immediate rehide for tags: \(Array(tags), privacy: .public)
                """
            )
        case .requestForcedSnapshotRefresh(let delay):
            logger.debug(
                """
                \(LogPrefix.snapshotRefresh, privacy: .public) Scheduling forced \
                post-show visibility refresh after \(delay)
                """
            )
            temporaryExposureScheduler.scheduleTimer(
                .forcedSnapshotRefresh,
                after: delay
            ) { [weak self] in
                guard let self else {
                    return
                }
                logger.debug(
                    "\(LogPrefix.snapshotRefresh, privacy: .public) Running forced post-show visibility refresh"
                )
                await self.cacheItemsRegardless(allowRecentMove: true)
                logger.debug(
                    "\(LogPrefix.snapshotRefresh, privacy: .public) Finished forced post-show visibility refresh"
                )
            }
        }
    }

    /// Returns the section where a temporarily shown item originated.
    private func temporaryOriginSection(for tag: MenuBarItemTag) -> MenuBarSection.Name {
        if itemCache[.hidden].firstIndex(matching: tag) != nil {
            return .hidden
        }
        if itemCache[.alwaysHidden].firstIndex(matching: tag) != nil {
            return .alwaysHidden
        }
        if itemCache[.visible].firstIndex(matching: tag) != nil {
            return .visible
        }
        if itemCache.offScreenItems.firstIndex(matching: tag) != nil {
            return .visible
        }
        return .visible
    }

    /// Returns the coordinator priority that matches a rehide invocation.
    private func temporaryExposureRehidePriority(
        for targetTags: Set<MenuBarItemTag>?
    ) -> RehidePriority {
        if targetTags == nil {
            return .normalTimer
        }
        return .immediate
    }

    /// Schedules immediate rehide processing for queued tags.
    private func scheduleImmediateRehideIfNeeded(after delay: Duration? = nil) {
        let immediateRehideTags = temporaryExposureCoordinator.immediateRehideTags

        guard !immediateRehideTags.isEmpty else {
            temporaryExposureScheduler.cancelTimer(.immediateRetry)
            return
        }
        guard !temporaryExposureScheduler.isRehideWorkerActive else {
            return
        }

        let tags = immediateRehideTags

        if let delay {
            temporaryExposureScheduler.scheduleTimer(
                .immediateRetry,
                after: delay
            ) { [weak self] in
                await self?.rehideTemporarilyShownItems(
                    matching: tags,
                    retryInterval: 1
                )
            }
            return
        }

        temporaryExposureScheduler.cancelTimer(.immediateRetry)

        Task { [weak self] in
            guard let self else {
                return
            }
            await self.rehideTemporarilyShownItems(
                matching: tags,
                retryInterval: 1
            )
        }
    }
}

// MARK: - Item Cache

extension MenuBarItemManager {
    /// An actor that manages menu bar item cache operations.
    private final actor CacheActor {
        /// Stored task for the current cache operation.
        private var cacheTask: Task<Void, Never>?

        /// A list of the menu bar item window identifiers at the time
        /// of the previous cache.
        private(set) var cachedItemWindowIDs = [CGWindowID]()

        /// Runs the given async closure as a task and waits for it to
        /// complete before returning.
        ///
        /// If a task from a previous call to this method is currently
        /// running, that task is cancelled and replaced.
        func runCacheTask(_ operation: @escaping () async -> Void) async {
            cacheTask.take()?.cancel()
            let task = Task(operation: operation)
            cacheTask = task
            await task.value
        }

        /// Updates the list of cached menu bar item window identifiers.
        func updateCachedItemWindowIDs(_ itemWindowIDs: [CGWindowID]) {
            cachedItemWindowIDs = itemWindowIDs
        }

        /// Clears the list of cached menu bar item window identifiers.
        func clearCachedItemWindowIDs() {
            cachedItemWindowIDs.removeAll()
        }
    }

    /// Cache for menu bar items.
    struct ItemCache: Hashable {
        /// Address of a menu bar item in cache storage.
        private enum CacheAddress {
            case section(MenuBarSection.Name, Int)
            case offScreen(Int)
        }

        /// Storage for cached menu bar items, keyed by section.
        private var storage = [MenuBarSection.Name: [MenuBarItem]]()

        /// Storage for off-screen overflow menu bar items from the visible
        /// section.
        private var offScreenStorage = [MenuBarItem]()

        /// The identifier of the display with the active menu bar at
        /// the time this cache was created.
        let displayID: CGDirectDisplayID?

        /// Off-screen overflow items from the visible section.
        var offScreenItems: [MenuBarItem] {
            offScreenStorage
        }

        /// Returns whether the cache has items that can be displayed.
        var hasDisplayableItems: Bool {
            !managedItems.isEmpty || !offScreenItems.isEmpty
        }

        /// The cached menu bar items as an array.
        var managedItems: [MenuBarItem] {
            MenuBarSection.Name.allCases.reduce(into: []) { result, section in
                guard let items = storage[section] else {
                    return
                }
                result.append(contentsOf: items)
            }
        }

        /// The cached menu bar items as an array, including off-screen
        /// overflow items.
        var allItemsIncludingOffScreen: [MenuBarItem] {
            visibleItemsIncludingOffScreen() +
                managedItems(for: .hidden) +
                managedItems(for: .alwaysHidden)
        }

        /// Creates a cache with the given display identifier.
        init(displayID: CGDirectDisplayID?) {
            self.displayID = displayID
        }

        // TODO: This is redundant now, so remove it.
        /// Returns the managed menu bar items for the given section.
        func managedItems(for section: MenuBarSection.Name) -> [MenuBarItem] {
            self[section]
        }

        /// Returns visible section items, including off-screen overflow
        /// items at the start.
        func visibleItemsIncludingOffScreen() -> [MenuBarItem] {
            offScreenStorage + managedItems(for: .visible)
        }

        /// Returns hidden section items, including off-screen overflow
        /// items at the start.
        func hiddenItemsIncludingOffScreen() -> [MenuBarItem] {
            offScreenStorage + managedItems(for: .hidden)
        }

        /// Returns the address for the menu bar item with the given tag,
        /// if it exists in the cache.
        private func address(for tag: MenuBarItemTag) -> CacheAddress? {
            for section in MenuBarSection.Name.allCases {
                guard let index = self[section].firstIndex(matching: tag) else {
                    continue
                }
                return .section(section, index)
            }
            guard let index = offScreenStorage.firstIndex(matching: tag) else {
                return nil
            }
            return .offScreen(index)
        }

        /// Returns the address with an index incremented by one.
        private func incrementedAddress(_ address: CacheAddress) -> CacheAddress {
            switch address {
            case .section(let section, let index):
                let range = self[section].startIndex...self[section].endIndex
                return .section(section, (index + 1).clamped(to: range))
            case .offScreen(let index):
                let range = offScreenStorage.startIndex...offScreenStorage.endIndex
                return .offScreen((index + 1).clamped(to: range))
            }
        }

        /// Inserts the given menu bar item into the cache at the specified
        /// destination.
        mutating func insert(_ item: MenuBarItem, at destination: MoveDestination) {
            let targetTag = destination.targetItem.tag

            if targetTag == .hiddenControlItem {
                switch destination {
                case .leftOfItem:
                    self[.hidden].append(item)
                case .rightOfItem:
                    self[.visible].insert(item, at: 0)
                }
                return
            }

            if targetTag == .alwaysHiddenControlItem {
                switch destination {
                case .leftOfItem:
                    self[.alwaysHidden].append(item)
                case .rightOfItem:
                    self[.hidden].insert(item, at: 0)
                }
                return
            }

            guard var address = address(for: targetTag) else {
                return
            }

            if case .rightOfItem = destination {
                address = incrementedAddress(address)
            }

            switch address {
            case .section(let section, let index):
                self[section].insert(item, at: index)
            case .offScreen(let index):
                offScreenStorage.insert(item, at: index)
            }
        }

        /// Accesses the items in the given section.
        subscript(section: MenuBarSection.Name) -> [MenuBarItem] {
            get { storage[section, default: []] }
            set { storage[section] = newValue }
        }

        /// Adds an off-screen overflow menu bar item.
        mutating func addOffScreenItem(_ item: MenuBarItem) {
            offScreenStorage.append(item)
        }
    }

    /// A pair of control items, taken from a list of menu bar items
    /// during a menu bar item cache operation.
    private struct ControlItemPair {
        let hidden: MenuBarItem
        let alwaysHidden: MenuBarItem?

        init?(items: inout [MenuBarItem]) {
            guard let hidden = items.removeFirst(matching: .hiddenControlItem) else {
                return nil
            }
            self.hidden = hidden
            self.alwaysHidden = items.removeFirst(matching: .alwaysHiddenControlItem)
        }
    }

    /// Context maintained during a menu bar item cache operation.
    private struct CacheContext {
        let controlItems: ControlItemPair

        /// The frame of the notch on the screen, if present.
        ///
        /// Used as one signal for determining whether an item is off-screen.
        let frameOfNotch: CGRect?

        var cache: ItemCache
        var temporarilyShownItems = [(MenuBarItem, MoveDestination)]()
        var shouldClearCachedItemWindowIDs = false

        private let itemClassifier = MenuBarItemClassifier()

        private(set) lazy var hiddenControlItemBounds = bestBounds(for: controlItems.hidden)
        private(set) lazy var alwaysHiddenControlItemBounds = controlItems.alwaysHidden.map(bestBounds)

        init(
            controlItems: ControlItemPair,
            displayID: CGDirectDisplayID?,
            frameOfNotch: CGRect?
        ) {
            self.controlItems = controlItems
            self.cache = ItemCache(displayID: displayID)
            self.frameOfNotch = frameOfNotch
        }

        func bestBounds(for item: MenuBarItem) -> CGRect {
            Bridging.getWindowBounds(for: item.windowID) ?? item.bounds
        }

        func isValidForCaching(_ item: MenuBarItem) -> Bool {
            if !item.canBeHidden {
                return false
            }
            if item.isSystemClone {
                return false
            }
            if item.isControlItem, item.tag != .visibleControlItem {
                return false
            }
            return true
        }

        /// Returns notch horizontal range expanded by tolerance, if available.
        func notchHorizontalRangeWithTolerance() -> ClosedRange<CGFloat>? {
            itemClassifier.offScreenVisibilityClassifier.notchHorizontalRange(
                frameOfNotch: frameOfNotch
            )
        }

        mutating func findSection(
            for item: MenuBarItem
        ) -> (section: MenuBarSection.Name, visibility: OffScreenVisibilityClassification)? {
            lazy var itemBounds = bestBounds(for: item)
            let controlBounds = MenuBarControlItemBounds(
                hidden: hiddenControlItemBounds,
                alwaysHidden: alwaysHiddenControlItemBounds
            )

            guard let classification = itemClassifier.classify(
                item: item,
                itemBounds: itemBounds,
                controlBounds: controlBounds,
                frameOfNotch: frameOfNotch
            ) else {
                return nil
            }
            return (
                section: classification.section,
                visibility: classification.visibility
            )
        }
    }

    /// Caches the given menu bar items, without ensuring that the provided
    /// control items are correctly ordered.
    private func uncheckedCacheItems(
        items: [MenuBarItem],
        controlItems: ControlItemPair,
        screenContext: MenuBarScreenContext,
        rawWindowIDOrdering: [CGWindowID]
    ) async {
        var context = CacheContext(
            controlItems: controlItems,
            displayID: screenContext.displayID,
            frameOfNotch: screenContext.frameOfNotch
        )
        let snapshotControlItems = MenuBarControlItems(
            hidden: controlItems.hidden,
            alwaysHidden: controlItems.alwaysHidden,
            hiddenBounds: context.hiddenControlItemBounds,
            alwaysHiddenBounds: context.alwaysHiddenControlItemBounds
        )
        let nextObservedSnapshot = snapshotBuilder.build(
            items: items,
            controlItems: snapshotControlItems,
            screenContext: screenContext,
            rawWindowIDOrdering: rawWindowIDOrdering,
            bestBounds: { context.bestBounds(for: $0) }
        )
        temporaryExposureCoordinator.send(.observedSnapshot(nextObservedSnapshot))

        for item in items where context.isValidForCaching(item) {
            if item.sourcePID == nil {
                logger.warning(
                    "\(LogPrefix.classification, privacy: .public) Missing sourcePID for \(item.logString, privacy: .public)"
                )
                context.shouldClearCachedItemWindowIDs = true
            }

            let sectionInfo = context.findSection(for: item)

            if let temp = temporarilyShownItemContexts.first(where: { $0.tag == item.tag }) {
                let tempItemBounds = context.bestBounds(for: item)
                let notchRange = context.notchHorizontalRangeWithTolerance()
                let isActivelyVisible = if let (section, visibility) = sectionInfo {
                    section == .visible && !visibility.isOffScreen
                } else {
                    true
                }
                let isConfirmedNotActivelyVisible = if let (section, visibility) = sectionInfo {
                    section != .visible || visibility.isOffScreen
                } else {
                    false
                }
                let isNotchOccluded = if let (section, visibility) = sectionInfo {
                    if section != .visible {
                        false
                    } else if case .offScreen(.notchOccluded) = visibility {
                        true
                    } else {
                        false
                    }
                } else {
                    false
                }
                if isNotchOccluded, let notchRange {
                    logger.debug(
                        """
                        \(LogPrefix.classification, privacy: .public) \
                        Classified temporary item as off-screen due notch overlap \
                        \(item.logString, privacy: .public) with itemX: \
                        \(tempItemBounds.minX, privacy: .public)...\
                        \(tempItemBounds.maxX, privacy: .public), notchX: \
                        \(notchRange.lowerBound, privacy: .public)...\
                        \(notchRange.upperBound, privacy: .public)
                        """
                    )
                }

                switch temp.originSection {
                case .hidden, .alwaysHidden:
                    if isActivelyVisible {
                        // Keep temporarily shown items in their original locations
                        // while they are still visibly shown in the menu bar.
                        context.temporarilyShownItems.append((item, temp.returnDestination))
                    } else {
                        // If a hidden-origin item gets pushed off-screen, rehide it
                        // immediately rather than showing it as far-left overflow.
                        if isNotchOccluded, let notchRange {
                            logger.debug(
                                """
                                \(LogPrefix.tempExposure, privacy: .public) \
                                Queued immediate rehide for notch-occluded temporary item: \
                                \(item.logString, privacy: .public), itemX: \
                                \(tempItemBounds.minX, privacy: .public)...\
                                \(tempItemBounds.maxX, privacy: .public), notchX: \
                                \(notchRange.lowerBound, privacy: .public)...\
                                \(notchRange.upperBound, privacy: .public)
                                """
                            )
                        }
                    }
                    continue

                case .visible:
                    if isActivelyVisible {
                        context.temporarilyShownItems.append((item, temp.returnDestination))
                        continue
                    }
                    if !isConfirmedNotActivelyVisible {
                        logger.debug(
                            """
                            \(LogPrefix.tempExposure, privacy: .public) \
                            Holding visible-origin temporary item suppressed due \
                            unconfirmed visibility state: \
                            \(item.logString, privacy: .public)
                            """
                        )
                        continue
                    }
                    if isNotchOccluded, let notchRange {
                        logger.debug(
                            """
                            \(LogPrefix.tempExposure, privacy: .public) \
                            Visible-origin temporary item transitioned behind notch and \
                            will return to normal cache classification: \
                            \(item.logString, privacy: .public), itemX: \
                            \(tempItemBounds.minX, privacy: .public)...\
                            \(tempItemBounds.maxX, privacy: .public), notchX: \
                            \(notchRange.lowerBound, privacy: .public)...\
                            \(notchRange.upperBound, privacy: .public)
                            """
                        )
                    } else {
                        logger.debug(
                            """
                            \(LogPrefix.tempExposure, privacy: .public) \
                            Visible-origin temporary item is no longer actively visible \
                            and will return to normal cache classification: \
                            \(item.logString, privacy: .public)
                            """
                        )
                    }
                    // Visible-origin temp items that are no longer visible should
                    // be treated as normal off-screen/hidden items and shown in IceBar.
                }
            }

            if let (section, visibility) = sectionInfo {
                if visibility.isOffScreen {
                    context.cache.addOffScreenItem(item)
                } else {
                    context.cache[section].append(item)
                }
                continue
            }

            logger.warning(
                "\(LogPrefix.classification, privacy: .public) Couldn't find section for caching \(item.logString, privacy: .public)"
            )
            context.shouldClearCachedItemWindowIDs = true
        }

        for (item, destination) in context.temporarilyShownItems {
            context.cache.insert(item, at: destination)
        }

        if context.shouldClearCachedItemWindowIDs {
            logger.info("\(LogPrefix.snapshotRefresh, privacy: .public) Clearing cached menu bar item windowIDs")
            await cacheActor.clearCachedItemWindowIDs() // Ensure next cache isn't skipped.
        }

        let suppressedTempTags = temporaryExposureCoordinator.suppressedTags(
            for: .iceBar
        )
        scheduleImmediateRehideIfNeeded()

        let itemCacheAdapter = LegacyItemCacheAdapter(
            snapshot: nextObservedSnapshot,
            projector: presentationProjector,
            temporarilySuppressedTags: suppressedTempTags,
            temporaryInsertions: context.temporarilyShownItems
        )
        let nextItemCache = itemCacheAdapter.makeItemCache()
        let nextPresentationState = presentationStateBuilder.build(
            snapshot: nextObservedSnapshot,
            projector: presentationProjector,
            temporarilySuppressedTags: suppressedTempTags
        )

        if observedSnapshot != nextObservedSnapshot {
            observedSnapshot = nextObservedSnapshot
            logger.debug(
                """
                \(LogPrefix.snapshotRefresh, privacy: .public) Updated shadow \
                observed snapshot (items: \(nextObservedSnapshot.items.count, privacy: .public), \
                diagnostics: \(nextObservedSnapshot.diagnostics.hasIssues, privacy: .public))
                """
            )
        }
        if presentationState != nextPresentationState {
            presentationState = nextPresentationState
            logger.debug(
                "\(LogPrefix.projector, privacy: .public) Updated menu bar presentation state"
            )
        }

        guard itemCache != nextItemCache else {
            logSnapshotParityIfNeeded(
                legacyCache: context.cache,
                adapterCache: nextItemCache,
                snapshot: nextObservedSnapshot,
                adapter: itemCacheAdapter
            )
            logger.debug("\(LogPrefix.snapshotRefresh, privacy: .public) Not updating menu bar item cache, as items haven't changed")
            return
        }

        itemCache = nextItemCache
        logSnapshotParityIfNeeded(
            legacyCache: context.cache,
            adapterCache: nextItemCache,
            snapshot: nextObservedSnapshot,
            adapter: itemCacheAdapter
        )
        logger.debug("\(LogPrefix.snapshotRefresh, privacy: .public) Updated menu bar item cache")
    }

    /// Caches the current menu bar items, regardless of whether the
    /// items have changed since the previous cache.
    ///
    /// Before caching, this method ensures that the control items for
    /// the hidden and always-hidden sections are correctly ordered,
    /// arranging them into valid positions if needed.
    func cacheItemsRegardless(
        _ currentItemWindowIDs: [CGWindowID]? = nil,
        allowRecentMove: Bool = false
    ) async {
        await cacheActor.runCacheTask { [weak self] in
            guard let self else {
                return
            }

            guard allowRecentMove || !lastMoveOperationOccurred(within: .seconds(1)) else {
                logger.debug("\(LogPrefix.snapshotRefresh, privacy: .public) Skipping menu bar item cache due to recent item movement")
                return
            }
            if allowRecentMove {
                logger.debug("\(LogPrefix.snapshotRefresh, privacy: .public) Bypassing recent-move cache skip for forced refresh")
            }

            let liveCapture = await snapshotBuilder.captureActiveMenuBarInput(
                currentItemWindowIDs: currentItemWindowIDs
            )
            var items = liveCapture.rawItems
            let itemWindowIDs = liveCapture.rawWindowIDOrdering
            await cacheActor.updateCachedItemWindowIDs(itemWindowIDs)

            guard let controlItems = ControlItemPair(items: &items) else {
                // ???: Is clearing the cache the best thing to do here?
                logger.warning(
                    "\(LogPrefix.snapshotRefresh, privacy: .public) Missing control item for hidden section, clearing menu bar item cache"
                )
                observedSnapshot = nil
                presentationState = .empty
                itemCache = ItemCache(displayID: nil)
                return
            }

            await enforceControlItemOrder(controlItems: controlItems)
            await uncheckedCacheItems(
                items: items,
                controlItems: controlItems,
                screenContext: liveCapture.screenContext,
                rawWindowIDOrdering: itemWindowIDs
            )
        }
    }

    /// Caches the current menu bar items, if the items have changed
    /// since the previous cache.
    ///
    /// Before caching, this method ensures that the control items for
    /// the hidden and always-hidden sections are correctly ordered,
    /// arranging them into valid positions if needed.
    func cacheItemsIfNeeded() async {
        let itemWindowIDs = Bridging.getMenuBarWindowList(option: [.itemsOnly, .activeSpace])
        if !temporarilyShownItemContexts.isEmpty || temporaryExposureCoordinator.hasSessions {
            await cacheItemsRegardless(itemWindowIDs)
            return
        }
        if await cacheActor.cachedItemWindowIDs != itemWindowIDs {
            await cacheItemsRegardless(itemWindowIDs)
        }
    }

    /// Logs non-fatal parity mismatches between legacy cache and shadow snapshot.
    private func logSnapshotParityIfNeeded(
        legacyCache: ItemCache,
        adapterCache: ItemCache,
        snapshot: ObservedMenuBarSnapshot,
        adapter: LegacyItemCacheAdapter
    ) {
        #if DEBUG
        let adapterMismatches = snapshotParityComparator.compare(
            legacyCache: legacyCache,
            adapterCache: adapterCache,
            adapter: adapter
        )
        let snapshotMismatches: [MenuBarSnapshotParityComparator.Mismatch]
        if temporarilyShownItemContexts.isEmpty,
            temporaryExposureCoordinator.immediateRehideTags.isEmpty
        {
            snapshotMismatches = snapshotParityComparator.compare(
                legacyCache: legacyCache,
                snapshot: snapshot
            )
        } else {
            snapshotMismatches = []
        }
        let mismatches = adapterMismatches + snapshotMismatches
        guard !mismatches.isEmpty else { return }

        let mismatchDetails = mismatches.map { mismatch in
            "[\(mismatch.category)] \(mismatch.details)"
        }
        .joined(separator: " | ")
        logger.debug(
            """
            \(LogPrefix.projector, privacy: .public) Shadow snapshot parity \
            mismatch: \(mismatchDetails, privacy: .public)
            """
        )
        #endif
    }
}

// MARK: - Event Helpers

extension MenuBarItemManager {
    /// An error that can occur during menu bar item event operations.
    enum EventError: CustomStringConvertible, LocalizedError {
        case cannotComplete
        case invalidEventSource
        case missingMouseLocation
        case eventCreationFailure(MenuBarItem)
        case eventOperationTimeout(MenuBarItem)
        case itemNotMovable(MenuBarItem)
        case itemResponseTimeout(MenuBarItem)
        case missingItemBounds(MenuBarItem)

        var description: String {
            switch self {
            case .cannotComplete:
                "\(Self.self).cannotComplete"
            case .invalidEventSource:
                "\(Self.self).invalidEventSource"
            case .missingMouseLocation:
                "\(Self.self).missingMouseLocation"
            case .eventCreationFailure(let item):
                "\(Self.self).eventCreationFailure(item: \(item.tag))"
            case .eventOperationTimeout(let item):
                "\(Self.self).eventOperationTimeout(item: \(item.tag))"
            case .itemNotMovable(let item):
                "\(Self.self).itemNotMovable(item: \(item.tag))"
            case .itemResponseTimeout(let item):
                "\(Self.self).itemResponseTimeout(item: \(item.tag))"
            case .missingItemBounds(let item):
                "\(Self.self).missingItemBounds(item: \(item.tag))"
            }
        }

        var errorDescription: String? {
            switch self {
            case .cannotComplete:
                "Operation could not be completed"
            case .invalidEventSource:
                "Invalid event source"
            case .missingMouseLocation:
                "Missing mouse location"
            case .eventCreationFailure(let item):
                "Could not create event for \"\(item.displayName)\""
            case .eventOperationTimeout(let item):
                "Event operation timed out for \"\(item.displayName)\""
            case .itemNotMovable(let item):
                "\"\(item.displayName)\" is not movable"
            case .itemResponseTimeout(let item):
                "\"\(item.displayName)\" took too long to respond"
            case .missingItemBounds(let item):
                "Missing bounds rectangle for \"\(item.displayName)\""
            }
        }

        var recoverySuggestion: String? {
            if case .itemNotMovable = self {
                return nil
            }
            return "Please try again. If the error persists, please file a bug report."
        }
    }

    /// Returns whether the user has paused input for at least the duration.
    private nonisolated func hasUserPausedInput(for duration: Duration) -> Bool {
        NSEvent.modifierFlags.isEmpty &&
            !MouseHelpers.lastMovementOccurred(within: duration) &&
            !MouseHelpers.lastScrollWheelOccurred(within: duration) &&
            !MouseHelpers.isButtonPressed()
    }

    /// Waits for the given duration between event operations.
    ///
    /// Since most event operations must perform cleanup or otherwise run to
    /// completion, this method ignores task cancellation.
    private nonisolated func eventSleep(for duration: Duration = .milliseconds(25)) async {
        let task = Task {
            try? await Task.sleep(for: duration)
        }
        await task.value
    }
}

// MARK: - Moving Items

extension MenuBarItemManager {
    /// Destinations for menu bar item move operations.
    enum MoveDestination {
        case leftOfItem(MenuBarItem)
        case rightOfItem(MenuBarItem)

        var targetItem: MenuBarItem {
            switch self {
            case .leftOfItem(let item), .rightOfItem(let item):
                item
            }
        }

        var logString: String {
            switch self {
            case .leftOfItem(let item):
                "left of \(item.logString)"
            case .rightOfItem(let item):
                "right of \(item.logString)"
            }
        }

        /// Compatibility adapter for temporary-exposure reducer state.
        var temporaryExposureLegacyReturnDestination: TemporaryExposureLegacyReturnDestination {
            switch self {
            case .leftOfItem(let item):
                TemporaryExposureLegacyReturnDestination(
                    position: .leftOf,
                    targetTag: item.tag
                )
            case .rightOfItem(let item):
                TemporaryExposureLegacyReturnDestination(
                    position: .rightOf,
                    targetTag: item.tag
                )
            }
        }
    }

    /// Moves a menu bar item to the given destination.
    func move(item: MenuBarItem, to destination: MoveDestination) async throws {
        try await actionPerformer.move(item: item, to: destination)
    }
}

// MARK: - Clicking Items

extension MenuBarItemManager {
    /// Clicks a menu bar item with the given mouse button.
    func click(item: MenuBarItem, with mouseButton: CGMouseButton) async throws {
        try await actionPerformer.click(item: item, with: mouseButton)
    }
}

// MARK: - Temporarily Showing Items

extension MenuBarItemManager {
    /// Context for a temporarily shown menu bar item.
    private final class TemporarilyShownItemContext {
        /// The tag associated with the item.
        let tag: MenuBarItemTag

        /// The destination to return the item to.
        var returnDestination: MoveDestination

        /// Rich return placement metadata captured when the item was shown.
        var returnPlacementPlan: ReturnPlacementPlan

        /// The section where the item originated before temporary showing.
        var originSection: MenuBarSection.Name

        /// The window of the item's shown interface.
        var shownInterfaceWindow: WindowInfo?

        /// The number of attempts that have been made to rehide the item.
        var rehideAttempts = 0

        /// A Boolean value that indicates whether the menu bar item's
        /// interface is showing.
        var isShowingInterface: Bool {
            guard
                let window = shownInterfaceWindow,
                let current = WindowInfo(windowID: window.windowID)
            else {
                // Window no longer exists, so assume closed.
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

        init(
            tag: MenuBarItemTag,
            returnDestination: MoveDestination,
            returnPlacementPlan: ReturnPlacementPlan,
            originSection: MenuBarSection.Name
        ) {
            self.tag = tag
            self.returnDestination = returnDestination
            self.returnPlacementPlan = returnPlacementPlan
            self.originSection = originSection
        }
    }

    /// Returns the best available bounds for the given item.
    private func bestBounds(for item: MenuBarItem) -> CGRect {
        Bridging.getWindowBounds(for: item.windowID) ?? item.bounds
    }

    /// Converts a relative anchor into a move destination using current items.
    private func moveDestination(
        for anchor: RelativeAnchor,
        in items: [MenuBarItem]
    ) -> MoveDestination? {
        guard let targetItem = items.first(matching: anchor.targetTag) else {
            return nil
        }
        switch anchor {
        case .leftOf:
            return .leftOfItem(targetItem)
        case .rightOf:
            return .rightOfItem(targetItem)
        }
    }

    /// Converts legacy return destination metadata into a move destination.
    private func moveDestination(
        for legacyDestination: TemporaryExposureLegacyReturnDestination,
        in items: [MenuBarItem]
    ) -> MoveDestination? {
        guard let targetItem = items.first(matching: legacyDestination.targetTag) else {
            return nil
        }
        switch legacyDestination.position {
        case .leftOf:
            return .leftOfItem(targetItem)
        case .rightOf:
            return .rightOfItem(targetItem)
        }
    }

    /// Resolves the best available return destination from a captured plan.
    private func resolveReturnDestination(
        for plan: ReturnPlacementPlan,
        legacyFallback: MoveDestination,
        in items: [MenuBarItem]
    ) -> MoveDestination {
        if let anchor = returnPlacementVerifier.resolveReturnAnchor(for: plan, in: items),
            let destination = moveDestination(for: anchor, in: items)
        {
            return destination
        }
        if let fallbackLegacy = returnPlacementVerifier.resolveFallbackDestination(
            for: returnPlacementVerifier.fallbackAnchor(for: plan),
            in: items
        ), let destination = moveDestination(for: fallbackLegacy, in: items) {
            return destination
        }
        return legacyFallback
    }

    /// Verifies and corrects return placement using the captured return plan.
    private func verifyAndCorrectReturnPlacement(
        _ item: MenuBarItem,
        using plan: ReturnPlacementPlan
    ) async throws {
        guard plan.originSection != .visible else {
            return
        }

        var items = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        let verificationResult = returnPlacementVerifier.verifyPlacement(
            of: item.tag,
            expected: plan.originSection,
            in: items,
            bestBounds: { bestBounds(for: $0) }
        )

        switch verificationResult {
        case .correctSection:
            return

        case .itemMissing:
            throw EventError.cannotComplete

        case .couldNotClassify:
            logger.warning(
                """
                Could not verify section for temporarily shown item after rehide: \
                \(item.logString, privacy: .public)
                """
            )
            throw EventError.cannotComplete

        case .wrongSection(let expected, let actual):
            guard
                let currentItem = items.first(matching: item.tag),
                let fallbackLegacy = returnPlacementVerifier.resolveFallbackDestination(
                    for: returnPlacementVerifier.fallbackAnchor(for: plan),
                    in: items
                ),
                let fallback = moveDestination(for: fallbackLegacy, in: items)
            else {
                throw EventError.cannotComplete
            }

            logger.warning(
                """
                Correcting misplaced temporary item after rehide: \
                \(item.logString, privacy: .public), expected: \
                \(expected.logString, privacy: .public), actual: \
                \(actual.logString, privacy: .public)
                """
            )

            try await move(item: currentItem, to: fallback)

            items = await MenuBarItem.getMenuBarItems(option: .activeSpace)
            let correctedResult = returnPlacementVerifier.verifyPlacement(
                of: item.tag,
                expected: plan.originSection,
                in: items,
                bestBounds: { bestBounds(for: $0) }
            )
            guard correctedResult == .correctSection else {
                logger.error(
                    """
                    Failed to restore temporary item to origin section: \
                    \(item.logString, privacy: .public), expected: \
                    \(plan.originSection.logString, privacy: .public)
                    """
                )
                throw EventError.cannotComplete
            }
        }
    }

    /// Schedules a timer for the given interval that rehides the
    /// temporarily shown items when fired.
    private func runRehideTimer(for interval: TimeInterval? = nil) {
        guard let appState else {
            return
        }
        let interval = interval ?? appState.settings.advanced.tempShowInterval
        let scheduledTags = Set(temporarilyShownItemContexts.map(\.tag))
        if !scheduledTags.isEmpty {
            temporaryExposureCoordinator.send(
                .rehideTimerScheduled(tags: scheduledTags)
            )
        }
        logger.debug(
            "\(LogPrefix.rehide, privacy: .public) Running rehide timer for interval: \(interval, format: .fixed, privacy: .public)"
        )
        temporaryExposureScheduler.scheduleTimer(
            .rehide,
            after: .seconds(interval)
        ) { [weak self] in
            guard let self else {
                return
            }
            logger.debug("\(LogPrefix.rehide, privacy: .public) Rehide timer fired")
            await self.rehideTemporarilyShownItems()
        }
    }

    /// Temporarily shows the given item.
    ///
    /// The item is cached and returned to its original location after the
    /// time interval specified by ``AdvancedSettings/tempShowInterval``.
    ///
    /// - Parameters:
    ///   - item: The item to temporarily show.
    ///   - mouseButton: The mouse button to click the item with.
    func temporarilyShow(item: MenuBarItem, clickingWith mouseButton: CGMouseButton) async {
        guard let appState else {
            logger.error("Missing AppState, so not showing \(item.logString, privacy: .public)")
            return
        }
        guard let screen = NSScreen.screenWithActiveMenuBar else {
            logger.error("No active menu bar screen, so not showing \(item.logString, privacy: .public)")
            return
        }

        var items = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        let originSection = temporaryOriginSection(for: item.tag)
        guard let returnPlacementPlan = returnPlacementPlanBuilder.build(
            for: item,
            in: items,
            originSection: originSection
        ) else {
            logger.error("No return placement plan for \(item.logString, privacy: .public)")
            return
        }

        let destination: MoveDestination?
        if
            let anchor = returnPlacementVerifier.resolveReturnAnchor(
                for: returnPlacementPlan,
                in: items
            ),
            let resolvedDestination = moveDestination(for: anchor, in: items)
        {
            destination = resolvedDestination
        } else if
            let fallbackLegacy = returnPlacementVerifier.resolveFallbackDestination(
                for: returnPlacementVerifier.fallbackAnchor(for: returnPlacementPlan),
                in: items
            ),
            let resolvedDestination = moveDestination(for: fallbackLegacy, in: items)
        {
            destination = resolvedDestination
        } else {
            destination = nil
        }

        guard let destination else {
            logger.error("No return destination for \(item.logString, privacy: .public)")
            return
        }

        let temporaryShowScreenContext = MenuBarScreenContext(
            displayID: screen.displayID,
            screenFrame: screen.frame,
            frameOfNotch: screen.frameOfNotch,
            applicationMenuFrame: screen.getApplicationMenuFrame()
        )

        // Remove all items up to and including the hidden control item.
        if let index = items.firstIndex(matching: .hiddenControlItem) {
            items.removeSubrange(...index)
        }

        guard let temporaryShowPlan = temporaryShowPlanner.plan(
            for: item,
            among: items,
            screenContext: temporaryShowScreenContext,
            bestBounds: { bestBounds(for: $0) }
        ), let targetItem = items.first(matching: temporaryShowPlan.anchorTag) else {
            logger.warning("Not enough room to show \(item.logString, privacy: .public)")
            let alert = NSAlert()
            alert.messageText = "Not enough room to show \"\(item.displayName)\""
            alert.runModal()
            return
        }

        appState.hidEventManager.stopAll()
        defer {
            appState.hidEventManager.startAll()
        }

        logger.debug("\(LogPrefix.tempExposure, privacy: .public) Temporarily showing \(item.logString, privacy: .public)")

        do {
            switch temporaryShowPlan.placement {
            case .leftOf:
                try await move(item: item, to: .leftOfItem(targetItem))
            case .rightOf:
                try await move(item: item, to: .rightOfItem(targetItem))
            }
        } catch {
            logger.error("Error showing item: \(error, privacy: .public)")
            return
        }

        let context: TemporarilyShownItemContext
        let newContextToAppend: TemporarilyShownItemContext?
        if let existingContext = temporarilyShownItemContexts.first(where: { $0.tag == item.tag }) {
            context = existingContext
            context.returnDestination = destination
            context.returnPlacementPlan = returnPlacementPlan
            context.originSection = originSection
            newContextToAppend = nil
        } else {
            let newContext = TemporarilyShownItemContext(
                tag: item.tag,
                returnDestination: destination,
                returnPlacementPlan: returnPlacementPlan,
                originSection: originSection
            )
            context = newContext
            newContextToAppend = newContext
        }

        temporaryExposureCoordinator.send(
            .requestShow(
                tag: item.tag,
                originSection: originSection,
                returnDestination: destination.temporaryExposureLegacyReturnDestination
            )
        )
        temporaryExposureCoordinator.send(
            .didMoveToTemporaryPosition(tag: item.tag)
        )
        if let newContextToAppend {
            temporarilyShownItemContexts.append(newContextToAppend)
        }

        scheduleImmediateRehideIfNeeded()

        temporaryExposureScheduler.cancelTimer(.rehide)
        defer {
            runRehideTimer()
        }

        await eventSleep(for: .milliseconds(100))
        let idsBeforeClick = Set(Bridging.getWindowList(option: .onScreen))

        do {
            try await click(item: item, with: mouseButton)
        } catch {
            logger.error("Error clicking item: \(error, privacy: .public)")
            return
        }

        await eventSleep(for: .milliseconds(250))
        let windowsAfterClick = WindowInfo.createWindows(option: .onScreen)

        context.shownInterfaceWindow = windowsAfterClick.first { window in
            window.ownerPID == item.sourcePID && !idsBeforeClick.contains(window.windowID)
        }
        temporaryExposureCoordinator.send(
            .didClick(
                tag: item.tag,
                interfaceWindow: context.shownInterfaceWindow.map {
                    TemporaryExposureInterfaceWindowRef(
                        windowID: $0.windowID,
                        ownerPID: $0.ownerPID
                    )
                }
            )
        )
    }

    /// Rehides all temporarily shown items.
    ///
    /// If an item is currently showing its interface, this method waits
    /// for the interface to close before hiding the items.
    func rehideTemporarilyShownItems() async {
        await rehideTemporarilyShownItems(matching: nil, retryInterval: 3)
    }

    /// Rehides temporarily shown items, optionally targeting specific tags.
    ///
    /// - Parameters:
    ///   - matching: Optional set of tags to rehide. If `nil`, all
    ///     temporarily shown items are rehidden.
    ///   - retryInterval: Delay used before retrying failed rehide attempts.
    private func rehideTemporarilyShownItems(
        matching targetTags: Set<MenuBarItemTag>?,
        retryInterval: TimeInterval
    ) async {
        guard temporaryExposureScheduler.runRehideWorker({ [weak self] in
            await self?.rehideTemporarilyShownItemsWorker(
                matching: targetTags,
                retryInterval: retryInterval
            )
        }) else {
            return
        }
    }

    /// Rehide worker implementation serialized by ``TemporaryExposureScheduler``.
    private func rehideTemporarilyShownItemsWorker(
        matching targetTags: Set<MenuBarItemTag>?,
        retryInterval: TimeInterval
    ) async {
        guard let appState else {
            logger.error("Missing AppState, so not rehiding")
            return
        }

        guard !temporarilyShownItemContexts.isEmpty else {
            return
        }

        var contextsToRehide = [TemporarilyShownItemContext]()
        var remainingContexts = [TemporarilyShownItemContext]()
        var seenRehideTags = Set<MenuBarItemTag>()
        var seenRemainingTags = Set<MenuBarItemTag>()

        for context in temporarilyShownItemContexts {
            let shouldRehide = if let targetTags {
                targetTags.contains(context.tag)
            } else {
                true
            }

            if shouldRehide {
                if seenRehideTags.insert(context.tag).inserted {
                    contextsToRehide.append(context)
                } else {
                    logger.warning(
                        """
                        Dropping duplicate temporarily shown context while rehiding: \
                        \(context.tag, privacy: .public)
                        """
                    )
                }
            } else if seenRemainingTags.insert(context.tag).inserted {
                remainingContexts.append(context)
            } else {
                logger.warning(
                    """
                    Dropping duplicate temporarily shown context while filtering: \
                    \(context.tag, privacy: .public)
                    """
                )
            }
        }

        guard !contextsToRehide.isEmpty else {
            return
        }

        let rehidePriority = temporaryExposureRehidePriority(for: targetTags)
        for context in contextsToRehide {
            temporaryExposureCoordinator.send(
                .didObserveInterfacePresentation(
                    tag: context.tag,
                    isOpen: context.isShowingInterface
                )
            )
        }
        var shouldScheduleImmediateRehide = true
        defer {
            if shouldScheduleImmediateRehide {
                scheduleImmediateRehideIfNeeded()
            }
        }

        guard !contextsToRehide.contains(where: { $0.isShowingInterface }) else {
            temporaryExposureCoordinator.send(
                .rehideBlocked(
                    tags: Set(contextsToRehide.map(\.tag)),
                    blocker: .interfaceStillOpen,
                    priority: rehidePriority
                )
            )
            logger.debug("\(LogPrefix.rehide, privacy: .public) Menu bar item interface is shown, so waiting to rehide")
            if targetTags == nil {
                runRehideTimer(for: retryInterval)
            } else {
                scheduleImmediateRehideIfNeeded(after: .seconds(retryInterval))
            }
            shouldScheduleImmediateRehide = false
            return
        }
        guard hasUserPausedInput(for: .milliseconds(250)) else {
            temporaryExposureCoordinator.send(
                .rehideBlocked(
                    tags: Set(contextsToRehide.map(\.tag)),
                    blocker: .recentUserInput,
                    priority: rehidePriority
                )
            )
            logger.debug("\(LogPrefix.rehide, privacy: .public) Found recent user input, so waiting to rehide")
            if targetTags == nil {
                runRehideTimer(for: 1)
            } else {
                scheduleImmediateRehideIfNeeded(after: .seconds(retryInterval))
            }
            shouldScheduleImmediateRehide = false
            return
        }

        temporarilyShownItemContexts = remainingContexts

        var currentContexts = contextsToRehide
        let currentTags = Set(contextsToRehide.map(\.tag))
        temporaryExposureCoordinator.send(
            .rehideWorkerStarted(targets: currentTags, priority: rehidePriority)
        )

        let items = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        var failedContexts = [TemporarilyShownItemContext]()

        appState.hidEventManager.stopAll()
        defer {
            appState.hidEventManager.startAll()
        }

        await eventSleep(for: .milliseconds(250))

        logger.debug("\(LogPrefix.rehide, privacy: .public) Rehiding temporarily shown items")

        MouseHelpers.hideCursor()
        defer {
            MouseHelpers.showCursor()
        }

        while let context = currentContexts.popLast() {
            do {
                guard let item = items.first(matching: context.tag) else {
                    throw EventError.cannotComplete
                }
                let returnDestination = resolveReturnDestination(
                    for: context.returnPlacementPlan,
                    legacyFallback: context.returnDestination,
                    in: items
                )
                try await move(item: item, to: returnDestination)
                try await verifyAndCorrectReturnPlacement(
                    item,
                    using: context.returnPlacementPlan
                )
                temporaryExposureCoordinator.send(.didRehide(tag: context.tag))
                context.rehideAttempts = 0
            } catch {
                temporaryExposureCoordinator.send(
                    .didFailRehide(tag: context.tag, priority: rehidePriority)
                )
                context.rehideAttempts += 1
                logger.warning(
                    """
                    Attempt \(context.rehideAttempts, privacy: .public) to rehide \
                    \(context.tag, privacy: .public) failed with error: \
                    \(error, privacy: .public)
                    """
                )
                if context.rehideAttempts < 3 {
                    currentContexts.append(context) // Try again.
                } else {
                    // Failed contexts are ultimately added back to the array
                    // and rehidden after a longer delay, so reset the count.
                    context.rehideAttempts = 0
                    failedContexts.append(context)
                }
            }
        }

        if failedContexts.isEmpty {
            logger.debug("\(LogPrefix.rehide, privacy: .public) All items were successfully rehidden")
        } else {
            let failedTags = Set(failedContexts.map(\.tag))
            logger.error(
                """
                Some items failed to rehide: \
                \(failedContexts.map { $0.tag }, privacy: .public)
                """
            )
            temporarilyShownItemContexts.append(contentsOf: failedContexts.reversed())
            if targetTags == nil {
                runRehideTimer(for: retryInterval)
            } else {
                temporaryExposureCoordinator.send(
                    .rehideRetryScheduled(tags: failedTags, priority: .immediate)
                )
                scheduleImmediateRehideIfNeeded(after: .seconds(retryInterval))
            }
        }
    }

    /// Removes a temporarily shown item from the cache, ensuring that
    /// the item is _not_ returned to its original location.
    func removeTemporarilyShownItemFromCache(with tag: MenuBarItemTag) {
        temporaryExposureCoordinator.send(.removeSession(tag: tag))
        while let index = temporarilyShownItemContexts.firstIndex(where: { $0.tag == tag }) {
            logger.debug(
                """
                Removing temporarily shown item from cache: \
                \(tag, privacy: .public)
                """
            )
            temporarilyShownItemContexts.remove(at: index)
        }
        scheduleImmediateRehideIfNeeded()
    }
}

// MARK: - Control Item Order

extension MenuBarItemManager {
    /// Enforces the order of the given control items, ensuring that the
    /// control item for the always-hidden section is positioned to the
    /// left of control item for the hidden section.
    private func enforceControlItemOrder(controlItems: ControlItemPair) async {
        let hidden = controlItems.hidden

        guard
            let alwaysHidden = controlItems.alwaysHidden,
            hidden.bounds.maxX <= alwaysHidden.bounds.minX
        else {
            return
        }

        do {
            logger.debug("Control items have incorrect order")
            try await move(item: alwaysHidden, to: .leftOfItem(hidden))
        } catch {
            logger.error("Error enforcing control item order: \(error, privacy: .public)")
        }
    }
}

// MARK: - Logger Helpers

private extension Logger {
    /// Logger for the menu bar item manager.
    static let menuBarItemManager = Logger(category: "MenuBarItemManager")
}
