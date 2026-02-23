//
//  MenuBarItemManager.swift
//  Ice
//

import Cocoa
import Combine
import OSLog
import Semaphore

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

    /// Logger for the menu bar item manager.
    private nonisolated let logger = Logger.menuBarItemManager

    /// Semaphore to prevent overlapping event operations.
    private nonisolated let eventSemaphore = AsyncSemaphore(value: 1)

    /// Actor for managing menu bar item cache operations.
    private let cacheActor = CacheActor()

    /// Builder for normalized menu bar snapshots.
    private let snapshotBuilder = MenuBarSnapshotBuilder()

    /// Projector for surface-specific snapshot presentations.
    private let presentationProjector = MenuBarPresentationProjector()

    #if DEBUG
    /// Comparator for snapshot/legacy parity checks in debug builds.
    private let snapshotParityComparator = MenuBarSnapshotParityComparator()
    #endif

    /// Contexts for temporarily shown menu bar items.
    private var temporarilyShownItemContexts = [TemporarilyShownItemContext]() {
        didSet {
            syncTemporarilyShownItemTags()
        }
    }

    /// Tags currently being rehidden after temporary display.
    private var rehideInFlightTags = Set<MenuBarItemTag>() {
        didSet {
            syncTemporarilyShownItemTags()
        }
    }

    /// Tags for temporarily shown items that should currently be suppressed
    /// from IceBar because they are shown in the menu bar or waiting
    /// immediate rehide.
    private var activeTemporarilyShownTags = Set<MenuBarItemTag>() {
        didSet {
            syncTemporarilyShownItemTags()
        }
    }

    /// Tags queued for immediate rehide.
    private var immediateRehideTags = Set<MenuBarItemTag>()

    /// A Boolean value that indicates whether a temporary rehide operation
    /// is currently running.
    private var isRehidingTemporarilyShownItems = false

    /// Tags of items that are currently temporarily shown.
    @Published private(set) var temporarilyShownItemTags = Set<MenuBarItemTag>()

    /// A timer for rehiding temporarily shown menu bar items.
    private var rehideTimer: Timer?

    /// Pending task for retrying immediate rehide attempts.
    private var immediateRehideRetryTask: Task<Void, Never>?

    /// Pending task for post-show visibility refresh.
    private var temporaryVisibilityRefreshTask: Task<Void, Never>?

    /// Delay before forced post-show visibility refresh.
    private let temporaryVisibilityRefreshDelay: Duration = .milliseconds(200)

    /// Timestamp of the most recent menu bar item move operation.
    private var lastMoveOperationTimestamp: ContinuousClock.Instant?

    /// Cached timeouts for move operations.
    private var moveOperationTimeouts = [MenuBarItemTag: Duration]()

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()

    /// The shared app state.
    private(set) weak var appState: AppState?

    /// Sets up the manager.
    func performSetup(with appState: AppState) async {
        self.appState = appState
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
        guard let timestamp = lastMoveOperationTimestamp else {
            return false
        }
        return timestamp.duration(to: .now) <= duration
    }

    /// Synchronizes published temporary item tags.
    private func syncTemporarilyShownItemTags() {
        temporarilyShownItemTags = activeTemporarilyShownTags.union(rehideInFlightTags)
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

    /// Schedules immediate rehide processing for queued tags.
    private func scheduleImmediateRehideIfNeeded(after delay: Duration? = nil) {
        guard !immediateRehideTags.isEmpty else {
            immediateRehideRetryTask?.cancel()
            immediateRehideRetryTask = nil
            return
        }
        guard !isRehidingTemporarilyShownItems else {
            return
        }

        let tags = immediateRehideTags

        if let delay {
            immediateRehideRetryTask?.cancel()
            immediateRehideRetryTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard let self else {
                    return
                }
                await self.rehideTemporarilyShownItems(
                    matching: tags,
                    retryInterval: 1
                )
            }
            return
        }

        immediateRehideRetryTask?.cancel()
        immediateRehideRetryTask = nil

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

    /// Runs a coalesced forced cache refresh after temporary-show moves.
    private func scheduleTemporaryVisibilityRefresh() {
        temporaryVisibilityRefreshTask?.cancel()
        temporaryVisibilityRefreshTask = Task { [weak self] in
            do {
                guard let self else {
                    return
                }
                try await Task.sleep(for: self.temporaryVisibilityRefreshDelay)
                logger.debug("\(LogPrefix.snapshotRefresh, privacy: .public) Running forced post-show visibility refresh")
                await self.cacheItemsRegardless(allowRecentMove: true)
                logger.debug("\(LogPrefix.snapshotRefresh, privacy: .public) Finished forced post-show visibility refresh")
            } catch {
                self?.logger.debug("\(LogPrefix.snapshotRefresh, privacy: .public) Cancelled/coalesced forced post-show visibility refresh")
            }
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
        var suppressedTempTags = Set<MenuBarItemTag>()
        var activeVisibleTempTags = Set<MenuBarItemTag>()
        var queuedImmediateTags = Set<MenuBarItemTag>()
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
                        activeVisibleTempTags.insert(temp.tag)
                    } else {
                        // If a hidden-origin item gets pushed off-screen, rehide it
                        // immediately rather than showing it as far-left overflow.
                        let didQueue = queuedImmediateTags.insert(temp.tag).inserted
                        if didQueue, isNotchOccluded, let notchRange {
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
                    suppressedTempTags.insert(temp.tag)
                    continue

                case .visible:
                    if isActivelyVisible {
                        context.temporarilyShownItems.append((item, temp.returnDestination))
                        activeVisibleTempTags.insert(temp.tag)
                        suppressedTempTags.insert(temp.tag)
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
                        suppressedTempTags.insert(temp.tag)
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

        let contextTags = Set(temporarilyShownItemContexts.map(\.tag))
        immediateRehideTags.formUnion(queuedImmediateTags)
        immediateRehideTags.subtract(activeVisibleTempTags)
        immediateRehideTags.formIntersection(contextTags)

        suppressedTempTags.formUnion(immediateRehideTags)
        activeTemporarilyShownTags = suppressedTempTags
        scheduleImmediateRehideIfNeeded()

        let itemCacheAdapter = LegacyItemCacheAdapter(
            snapshot: nextObservedSnapshot,
            projector: presentationProjector,
            temporarilySuppressedTags: suppressedTempTags,
            temporaryInsertions: context.temporarilyShownItems
        )
        let nextItemCache = itemCacheAdapter.makeItemCache()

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
        if !temporarilyShownItemContexts.isEmpty || !immediateRehideTags.isEmpty {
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
        if temporarilyShownItemContexts.isEmpty, immediateRehideTags.isEmpty {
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
        /// A generic indication of a failure.
        case cannotComplete
        /// An event source cannot be created or is otherwise invalid.
        case invalidEventSource
        /// The location of the mouse cannot be found.
        case missingMouseLocation
        /// A failure during the creation of an event.
        case eventCreationFailure(MenuBarItem)
        /// A timeout during an event operation.
        case eventOperationTimeout(MenuBarItem)
        /// A menu bar item is not movable.
        case itemNotMovable(MenuBarItem)
        /// A timeout waiting for a menu bar item to respond to an event.
        case itemResponseTimeout(MenuBarItem)
        /// A menu bar item's bounds cannot be found.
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
            if case .itemNotMovable = self { return nil }
            return "Please try again. If the error persists, please file a bug report."
        }
    }

    /// Returns a Boolean value that indicates whether the user has
    /// paused input for at least the given duration.
    ///
    /// - Parameter duration: The duration that certain types of input
    ///   events must not have occured within in order to return `true`.
    private nonisolated func hasUserPausedInput(for duration: Duration) -> Bool {
        NSEvent.modifierFlags.isEmpty &&
        !MouseHelpers.lastMovementOccurred(within: duration) &&
        !MouseHelpers.lastScrollWheelOccurred(within: duration) &&
        !MouseHelpers.isButtonPressed()
    }

    /// Waits asynchronously for the user to pause input.
    private nonisolated func waitForUserToPauseInput() async throws {
        let waitTask = Task {
            while true {
                try Task.checkCancellation()
                if hasUserPausedInput(for: .milliseconds(50)) {
                    break
                }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        do {
            try await waitTask.value
        } catch {
            throw EventError.cannotComplete
        }
    }

    /// Waits between move operations for a dynamic amount of time,
    /// based on the timestamp of the last move operation.
    private nonisolated func waitForMoveOperationBuffer() async throws {
        if let timestamp = await lastMoveOperationTimestamp {
            let buffer = max(.milliseconds(25) - timestamp.duration(to: .now), .zero)
            logger.debug("Move operation buffer: \(buffer)")
            do {
                try await Task.sleep(for: buffer)
            } catch {
                throw EventError.cannotComplete
            }
        }
    }

    /// Waits for the given duration between event operations.
    ///
    /// Since most event operations must perform cleanup or otherwise
    /// run to completion, this method ignores task cancellation.
    private nonisolated func eventSleep(for duration: Duration = .milliseconds(25)) async {
        let task = Task {
            try? await Task.sleep(for: duration)
        }
        await task.value
    }

    /// Returns the current bounds for the given item.
    private nonisolated func getCurrentBounds(for item: MenuBarItem) async throws -> CGRect {
        let task = Task.detached(priority: .userInitiated) {
            guard let bounds = Bridging.getWindowBounds(for: item.windowID) else {
                throw EventError.missingItemBounds(item)
            }
            return bounds
        }
        return try await task.value
    }

    /// Returns the current mouse location.
    private nonisolated func getMouseLocation() throws -> CGPoint {
        guard let location = MouseHelpers.locationCoreGraphics else {
            throw EventError.missingMouseLocation
        }
        return location
    }

    /// Returns the process identifier that can be used to create
    /// and post a menu bar item event.
    private nonisolated func getEventPID(for item: MenuBarItem) -> pid_t {
        item.sourcePID ?? item.ownerPID
    }

    /// Returns an event source for a menu bar item event operation.
    private nonisolated func getEventSource(
        with stateID: CGEventSourceStateID = .hidSystemState
    ) throws -> CGEventSource {
        enum Context {
            static var cache = [CGEventSourceStateID: CGEventSource]()
        }
        if let source = Context.cache[stateID] {
            return source
        }
        guard let source = CGEventSource(stateID: stateID) else {
            throw EventError.invalidEventSource
        }
        Context.cache[stateID] = source
        return source
    }

    /// Prevents local events from being suppressed.
    private nonisolated func permitLocalEvents() throws {
        let source = try getEventSource(with: .combinedSessionState)
        let states: [CGEventSuppressionState] = [
            .eventSuppressionStateRemoteMouseDrag,
            .eventSuppressionStateSuppressionInterval,
        ]
        for state in states {
            source.setLocalEventsFilterDuringSuppressionState(.permitAllEvents, state: state)
        }
        source.localEventsSuppressionInterval = 0
    }

    /// Posts an event to the given menu bar item and waits until
    /// it is received before returning.
    ///
    /// - Parameters:
    ///   - event: The event to post.
    ///   - item: The menu bar item that the event targets.
    ///   - timeout: The base duration to wait before throwing an error.
    ///     The value of this parameter is multiplied by `count` to
    ///     produce the actual timeout duration.
    ///   - count: The number of times to repeat the operation. As it
    ///     is considerably more efficient, prefer increasing this value
    ///     over repeatedly calling `postEventWithBarrier`.
    private nonisolated func postEventWithBarrier(
        _ event: CGEvent,
        to item: MenuBarItem,
        timeout: Duration,
        repeating count: Int = 1
    ) async throws {
        MouseHelpers.hideCursor()
        defer {
            MouseHelpers.showCursor()
        }

        guard
            let entryEvent = CGEvent.uniqueNullEvent(),
            let exitEvent = CGEvent.uniqueNullEvent()
        else {
            throw EventError.eventCreationFailure(item)
        }

        let pid = getEventPID(for: item)
        event.setTargetPID(pid)

        let firstLocation = EventTap.Location.pid(pid)
        let secondLocation = EventTap.Location.sessionEventTap

        var count = count
        var eventTaps = [EventTap]()

        let timeoutTask = Task(timeout: timeout * count) {
            try await withCheckedThrowingContinuation { continuation in
                // Listen for the following events at the first location
                // and perform the following actions:
                //
                // - Entry event: Decrement the count and post the real
                //   event to the second location (handled in EventTap 2).
                // - Exit event: Resume the continuation.
                //
                // These events serve as start (or continue) and stop
                // signals, and are discarded.
                let eventTap1 = EventTap(
                    label: "EventTap 1",
                    type: .null,
                    location: firstLocation,
                    placement: .headInsertEventTap,
                    option: .defaultTap
                ) { tap, rEvent in
                    if rEvent.matches(entryEvent, byIntegerFields: [.eventSourceUserData]) {
                        count -= 1
                        event.post(to: secondLocation)
                        return nil
                    }
                    if rEvent.matches(exitEvent, byIntegerFields: [.eventSourceUserData]) {
                        tap.disable()
                        continuation.resume()
                        return nil
                    }
                    return rEvent
                }

                // Listen for the real event at the second location and,
                // depending on the count, post either the entry or exit
                // event to the first location (handled in EventTap 1).
                let eventTap2 = EventTap(
                    label: "EventTap 2",
                    type: event.type,
                    location: secondLocation,
                    placement: .tailAppendEventTap,
                    option: .listenOnly
                ) { tap, rEvent in
                    guard rEvent.matches(event, byIntegerFields: CGEventField.menuBarItemEventFields) else {
                        return rEvent
                    }
                    if count <= 0 {
                        tap.disable()
                        exitEvent.post(to: firstLocation)
                    } else {
                        entryEvent.post(to: firstLocation)
                    }
                    rEvent.setTargetPID(pid)
                    return rEvent
                }

                // Keep the taps alive.
                eventTaps.append(eventTap1)
                eventTaps.append(eventTap2)

                Task {
                    await withTaskCancellationHandler {
                        eventTap1.enable()
                        eventTap2.enable()
                        entryEvent.post(to: firstLocation)
                    } onCancel: {
                        eventTap1.disable()
                        eventTap2.disable()
                        continuation.resume(throwing: CancellationError())
                    }
                }
            }
        }
        do {
            try await timeoutTask.value
        } catch is TaskTimeoutError {
            throw EventError.eventOperationTimeout(item)
        } catch {
            throw EventError.cannotComplete
        }
    }

    /// Casts forbidden magic to make a menu bar item receive and
    /// respond to an event during a move operation.
    ///
    /// - Parameters:
    ///   - event: The event to post.
    ///   - item: The menu bar item that the event targets.
    ///   - timeout: The base duration to wait before throwing an error.
    ///     The value of this parameter is multiplied by `count` to
    ///     produce the actual timeout duration.
    ///   - count: The number of times to repeat the operation. As it
    ///     is considerably more efficient, prefer increasing this value
    ///     over repeatedly calling `scrombleEvent`.
    private nonisolated func scrombleEvent(
        _ event: CGEvent,
        item: MenuBarItem,
        timeout: Duration,
        repeating count: Int = 1
    ) async throws {
        MouseHelpers.hideCursor()
        defer {
            MouseHelpers.showCursor()
        }

        guard
            let entryEvent = CGEvent.uniqueNullEvent(),
            let exitEvent = CGEvent.uniqueNullEvent()
        else {
            throw EventError.eventCreationFailure(item)
        }

        let pid = getEventPID(for: item)
        event.setTargetPID(pid)

        let firstLocation = EventTap.Location.pid(pid)
        let secondLocation = EventTap.Location.sessionEventTap

        var count = count
        var eventTaps = [EventTap]()

        let timeoutTask = Task(timeout: timeout * count) {
            try await withCheckedThrowingContinuation { continuation in
                // Listen for the following events at the first location
                // and perform the following actions:
                //
                // - Entry event: Decrement the count and post the real
                //   event to the second location (handled in EventTap 2).
                // - Exit event: Resume the continuation.
                //
                // These events serve as start (or continue) and stop
                // signals, and are discarded.
                let eventTap1 = EventTap(
                    label: "EventTap 1",
                    type: .null,
                    location: firstLocation,
                    placement: .headInsertEventTap,
                    option: .defaultTap
                ) { tap, rEvent in
                    if rEvent.matches(entryEvent, byIntegerFields: [.eventSourceUserData]) {
                        count -= 1
                        event.post(to: secondLocation)
                        return nil
                    }
                    if rEvent.matches(exitEvent, byIntegerFields: [.eventSourceUserData]) {
                        tap.disable()
                        continuation.resume()
                        return nil
                    }
                    return rEvent
                }

                // Listen for the real event at the second location and
                // post the real event to the first location (handled in
                // EventTap 3).
                let eventTap2 = EventTap(
                    label: "EventTap 2",
                    type: event.type,
                    location: secondLocation,
                    placement: .tailAppendEventTap,
                    option: .listenOnly
                ) { tap, rEvent in
                    guard rEvent.matches(event, byIntegerFields: CGEventField.menuBarItemEventFields) else {
                        return rEvent
                    }
                    if count <= 0 {
                        tap.disable()
                    }
                    event.post(to: firstLocation)
                    rEvent.setTargetPID(pid)
                    return rEvent
                }

                // Listen for the real event at the first location and,
                // depending on the count, post either the entry or exit
                // event to the first location (handled in EventTap 1).
                let eventTap3 = EventTap(
                    label: "EventTap 3",
                    type: event.type,
                    location: firstLocation,
                    placement: .headInsertEventTap,
                    option: .listenOnly
                ) { tap, rEvent in
                    guard rEvent.matches(event, byIntegerFields: CGEventField.menuBarItemEventFields) else {
                        return rEvent
                    }
                    if count <= 0 {
                        tap.disable()
                        exitEvent.post(to: firstLocation)
                    } else {
                        entryEvent.post(to: firstLocation)
                    }
                    rEvent.setTargetPID(pid)
                    return rEvent
                }

                // Keep the taps alive.
                eventTaps.append(eventTap1)
                eventTaps.append(eventTap2)
                eventTaps.append(eventTap3)

                Task {
                    await withTaskCancellationHandler {
                        eventTap1.enable()
                        eventTap2.enable()
                        eventTap3.enable()
                        entryEvent.post(to: firstLocation)
                    } onCancel: {
                        eventTap1.disable()
                        eventTap2.disable()
                        eventTap3.disable()
                        continuation.resume(throwing: CancellationError())
                    }
                }
            }
        }
        do {
            try await timeoutTask.value
        } catch is TaskTimeoutError {
            throw EventError.eventOperationTimeout(item)
        } catch {
            throw EventError.cannotComplete
        }
    }
}

// MARK: - Moving Items

extension MenuBarItemManager {
    /// Destinations for menu bar item move operations.
    enum MoveDestination {
        /// The destination to the left of the given target item.
        case leftOfItem(MenuBarItem)
        /// The destination to the right of the given target item.
        case rightOfItem(MenuBarItem)

        /// The destination's target item.
        var targetItem: MenuBarItem {
            switch self {
            case .leftOfItem(let item), .rightOfItem(let item): item
            }
        }

        /// A string to use for logging purposes.
        var logString: String {
            switch self {
            case .leftOfItem(let item): "left of \(item.logString)"
            case .rightOfItem(let item): "right of \(item.logString)"
            }
        }
    }

    /// Returns the default timeout for move operations associated
    /// with the given item.
    private func getDefaultMoveOperationTimeout(for item: MenuBarItem) -> Duration {
        if item.isBentoBox {
            // Bento Boxes (i.e. Control Center groups) generally
            // take a little longer to respond.
            return .milliseconds(100)
        }
        return .milliseconds(50)
    }

    /// Returns the cached timeout for move operations associated
    /// with the given item.
    private func getMoveOperationTimeout(for item: MenuBarItem) -> Duration {
        if let timeout = moveOperationTimeouts[item.tag] {
            return timeout
        }
        return getDefaultMoveOperationTimeout(for: item)
    }

    /// Updates the cached timeout for move operations associated
    /// with the given item.
    private func updateMoveOperationTimeout(_ timeout: Duration, for item: MenuBarItem) {
        let current = getMoveOperationTimeout(for: item)
        let average = (timeout + current) / 2
        let clamped = average.clamped(min: .milliseconds(25), max: .milliseconds(150))
        moveOperationTimeouts[item.tag] = clamped
    }

    /// Returns the target points for creating the events needed to
    /// move a menu bar item to the given destination.
    private nonisolated func getTargetPoints(
        forMoving item: MenuBarItem,
        to destination: MoveDestination
    ) async throws -> (start: CGPoint, end: CGPoint) {
        let itemBounds = try await getCurrentBounds(for: item)
        let targetBounds = try await getCurrentBounds(for: destination.targetItem)
        switch destination {
        case .leftOfItem:
            var start = CGPoint(x: targetBounds.minX, y: targetBounds.minY)
            var end = start
            if itemBounds.maxX <= targetBounds.minX {
                // Direction of movement: ->
                end.x -= itemBounds.width
            } else {
                // Direction of movement: <-
                start.x -= 1
            }
            return (start, end)
        case .rightOfItem:
            var start = CGPoint(x: targetBounds.maxX, y: targetBounds.minY)
            var end = start
            if itemBounds.minX <= targetBounds.maxX {
                // Direction of movement: ->
                end.x -= itemBounds.width
            } else {
                // Direction of movement: <-
                start.x += 1
            }
            return (start, end)
        }
    }

    /// Returns a Boolean value that indicates whether the given menu bar
    /// item has the correct position, relative to the given destination.
    private nonisolated func itemHasCorrectPosition(
        item: MenuBarItem,
        for destination: MoveDestination
    ) async throws -> Bool {
        let itemBounds = try await getCurrentBounds(for: item)
        let targetBounds = try await getCurrentBounds(for: destination.targetItem)
        return switch destination {
        case .leftOfItem: itemBounds.maxX == targetBounds.minX
        case .rightOfItem: itemBounds.minX == targetBounds.maxX
        }
    }

    /// Waits for a menu bar item to respond to a series of previously
    /// posted move events.
    ///
    /// - Parameters:
    ///   - item: The item to check for a response.
    ///   - initialOrigin: The origin of the item before the events were posted.
    ///   - timeout: The duration to wait before throwing an error.
    private nonisolated func waitForMoveEventResponse(
        from item: MenuBarItem,
        initialOrigin: CGPoint,
        timeout: Duration
    ) async throws -> CGPoint {
        MouseHelpers.hideCursor()
        defer {
            MouseHelpers.showCursor()
        }
        let responseTask = Task.detached {
            while true {
                try Task.checkCancellation()
                let origin = try await self.getCurrentBounds(for: item).origin
                if origin != initialOrigin {
                    return origin
                }
            }
        }
        let timeoutTask = Task(timeout: timeout) {
            try await withTaskCancellationHandler {
                try await responseTask.value
            } onCancel: {
                responseTask.cancel()
            }
        }
        do {
            let origin = try await timeoutTask.value
            logger.debug(
                """
                Item responded to events with new origin: \
                \(String(describing: origin), privacy: .public)
                """
            )
            return origin
        } catch let error as EventError {
            throw error
        } catch is TaskTimeoutError {
            throw EventError.itemResponseTimeout(item)
        } catch {
            throw EventError.cannotComplete
        }
    }

    /// Creates and posts a series of events to move a menu bar item
    /// to the given destination.
    ///
    /// - Parameters:
    ///   - item: The menu bar item to move.
    ///   - destination: The destination to move the menu bar item.
    private func postMoveEvents(item: MenuBarItem, destination: MoveDestination) async throws {
        try await eventSemaphore.waitUnlessCancelled()
        defer {
            eventSemaphore.signal()
        }

        var itemOrigin = try await getCurrentBounds(for: item).origin
        let targetPoints = try await getTargetPoints(forMoving: item, to: destination)
        let mouseLocation = try getMouseLocation()
        let source = try getEventSource()

        try permitLocalEvents()

        guard
            let mouseDown = CGEvent.menuBarItemEvent(
                item: item,
                source: source,
                type: .move(.mouseDown),
                location: targetPoints.start
            ),
            let mouseUp = CGEvent.menuBarItemEvent(
                item: destination.targetItem,
                source: source,
                type: .move(.mouseUp),
                location: targetPoints.end
            )
        else {
            throw EventError.eventCreationFailure(item)
        }

        var timeout = getMoveOperationTimeout(for: item)
        logger.debug("Move operation timeout: \(timeout)")

        lastMoveOperationTimestamp = .now
        MouseHelpers.hideCursor()
        defer {
            MouseHelpers.warpCursor(to: mouseLocation)
            MouseHelpers.showCursor()
            lastMoveOperationTimestamp = .now
            updateMoveOperationTimeout(timeout, for: item)
        }

        do {
            try await scrombleEvent(
                mouseDown,
                item: item,
                timeout: timeout
            )
            itemOrigin = try await waitForMoveEventResponse(
                from: item,
                initialOrigin: itemOrigin,
                timeout: timeout
            )
            try await scrombleEvent(
                mouseUp,
                item: item,
                timeout: timeout,
                repeating: 2 // Double mouse up prevents invalid item state.
            )
            itemOrigin = try await waitForMoveEventResponse(
                from: item,
                initialOrigin: itemOrigin,
                timeout: timeout
            )
            timeout -= timeout / 4
        } catch {
            do {
                logger.warning("Move events failed, posting fallback")
                try await scrombleEvent(
                    mouseUp,
                    item: item,
                    timeout: .milliseconds(100), // Fixed timeout for fallback.
                    repeating: 2 // Double mouse up prevents invalid item state.
                )
            } catch {
                // Catch this for logging purposes only. We want to propagate
                // the original error.
                logger.error("Fallback failed with error: \(error, privacy: .public)")
            }
            timeout += timeout / 2
            throw error
        }
    }

    /// Moves a menu bar item to the given destination.
    ///
    /// - Parameters:
    ///   - item: The menu bar item to move.
    ///   - destination: The destination to move the item to.
    func move(item: MenuBarItem, to destination: MoveDestination) async throws {
        guard item.isMovable else {
            throw EventError.itemNotMovable(item)
        }
        guard let appState else {
            throw EventError.cannotComplete
        }

        try await waitForUserToPauseInput()

        appState.hidEventManager.stopAll()
        defer {
            appState.hidEventManager.startAll()
        }

        try await waitForMoveOperationBuffer()

        logger.log(
            """
            Moving \(item.logString, privacy: .public) to \
            \(destination.logString, privacy: .public)
            """
        )

        guard try await !itemHasCorrectPosition(item: item, for: destination) else {
            logger.debug("Item has correct position, cancelling move")
            return
        }

        MouseHelpers.hideCursor()
        defer {
            MouseHelpers.showCursor()
        }

        let maxAttempts = 8
        for n in 1...maxAttempts {
            guard !Task.isCancelled else {
                throw EventError.cannotComplete
            }
            do {
                if try await itemHasCorrectPosition(item: item, for: destination) {
                    logger.debug("Item has correct position, finished with move")
                    return
                }
                try await postMoveEvents(item: item, destination: destination)
                logger.debug("Attempt \(n, privacy: .public) succeeded, finished with move")
                return
            } catch {
                logger.debug("Attempt \(n, privacy: .public) failed: \(error, privacy: .public)")
                if n < maxAttempts {
                    try await waitForMoveOperationBuffer()
                    continue
                }
                if error is EventError {
                    throw error
                }
                throw EventError.cannotComplete
            }
        }
    }
}

// MARK: - Clicking Items

extension MenuBarItemManager {
    /// Returns the equivalent event subtypes for clicking a menu bar
    /// item with the given mouse button.
    private nonisolated func getClickSubtypes(
        for mouseButton: CGMouseButton
    ) -> (down: MenuBarItemEventType.ClickSubtype, up: MenuBarItemEventType.ClickSubtype) {
        switch mouseButton {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        default: (.otherMouseDown, .otherMouseUp)
        }
    }

    /// Creates and posts a series of events to click a menu bar item.
    ///
    /// - Parameters:
    ///   - item: The menu bar item to click.
    ///   - mouseButton: The mouse button to click the item with.
    private func postClickEvents(item: MenuBarItem, mouseButton: CGMouseButton) async throws {
        try await eventSemaphore.waitUnlessCancelled()
        defer {
            eventSemaphore.signal()
        }

        let clickPoint = try await getCurrentBounds(for: item).center
        let mouseLocation = try getMouseLocation()
        let source = try getEventSource()

        try permitLocalEvents()

        let clickTypes = getClickSubtypes(for: mouseButton)
        let timeout = Duration.milliseconds(250)

        guard
            let mouseDown = CGEvent.menuBarItemEvent(
                item: item,
                source: source,
                type: .click(clickTypes.down),
                location: clickPoint
            ),
            let mouseUp = CGEvent.menuBarItemEvent(
                item: item,
                source: source,
                type: .click(clickTypes.up),
                location: clickPoint
            )
        else {
            throw EventError.eventCreationFailure(item)
        }

        MouseHelpers.hideCursor()
        defer {
            MouseHelpers.warpCursor(to: mouseLocation)
            MouseHelpers.showCursor()
        }

        do {
            try await postEventWithBarrier(
                mouseDown,
                to: item,
                timeout: timeout
            )
            try await postEventWithBarrier(
                mouseUp,
                to: item,
                timeout: timeout,
                repeating: 2 // Double mouse up prevents invalid item state.
            )
        } catch {
            do {
                logger.warning("Click events failed, posting fallback")
                try await postEventWithBarrier(
                    mouseUp,
                    to: item,
                    timeout: timeout,
                    repeating: 2 // Double mouse up prevents invalid item state.
                )
            } catch {
                // Catch this for logging purposes only. We want to propagate
                // the original error.
                logger.error("Fallback failed with error: \(error, privacy: .public)")
            }
            throw error
        }
    }

    /// Clicks a menu bar item with the given mouse button.
    ///
    /// - Parameters:
    ///   - item: The menu bar item to click.
    ///   - mouseButton: The mouse button to click the item with.
    func click(item: MenuBarItem, with mouseButton: CGMouseButton) async throws {
        guard let appState else {
            throw EventError.cannotComplete
        }

        try await waitForUserToPauseInput()

        logger.log(
            """
            Clicking \(item.logString, privacy: .public) with \
            \(mouseButton.logString, privacy: .public)
            """
        )

        appState.hidEventManager.stopAll()
        defer {
            appState.hidEventManager.startAll()
        }

        let maxAttempts = 4
        for n in 1...maxAttempts {
            guard !Task.isCancelled else {
                throw EventError.cannotComplete
            }
            do {
                try await postClickEvents(item: item, mouseButton: mouseButton)
                logger.debug("Attempt \(n, privacy: .public) succeeded, finished with click")
                return
            } catch {
                logger.debug("Attempt \(n, privacy: .public) failed: \(error, privacy: .public)")
                if n < maxAttempts {
                    await eventSleep()
                    continue
                }
                if error is EventError {
                    throw error
                }
                throw EventError.cannotComplete
            }
        }
    }
}

// MARK: - Temporarily Showing Items

extension MenuBarItemManager {
    /// Context for a temporarily shown menu bar item.
    private final class TemporarilyShownItemContext {
        /// The tag associated with the item.
        let tag: MenuBarItemTag

        /// The destination to return the item to.
        let returnDestination: MoveDestination

        /// The section where the item originated before temporary showing.
        let originSection: MenuBarSection.Name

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
            originSection: MenuBarSection.Name
        ) {
            self.tag = tag
            self.returnDestination = returnDestination
            self.originSection = originSection
        }
    }

    /// Gets the destination to return the given item to after it is
    /// temporarily shown.
    private func getReturnDestination(for item: MenuBarItem, in items: [MenuBarItem]) -> MoveDestination? {
        guard let index = items.firstIndex(matching: item.tag) else {
            return nil
        }
        if items.indices.contains(index + 1) {
            return .leftOfItem(items[index + 1])
        }
        if items.indices.contains(index - 1) {
            return .rightOfItem(items[index - 1])
        }
        return nil
    }

    /// Returns the minimum allowed x-position for the left edge of a
    /// temporarily shown item.
    private func temporaryShowLeftBoundary(for screen: NSScreen) -> CGFloat {
        var boundary: CGFloat
        if let applicationMenuFrame = screen.getApplicationMenuFrame() {
            boundary = applicationMenuFrame.maxX
        } else {
            // Fallback: use 200pt from the left edge as a reasonable estimate
            // for where app menus might end.
            let displayBounds = CGDisplayBounds(screen.displayID)
            boundary = displayBounds.origin.x + 200
        }
        if let frameOfNotch = screen.frameOfNotch {
            boundary = max(boundary, frameOfNotch.maxX + 30)
        }
        return boundary + 8
    }

    /// Returns the target item to place a temporarily shown item to the left
    /// of, ensuring it should remain clear of app menu/notch boundaries.
    private func temporaryShowTargetItem(
        for item: MenuBarItem,
        in items: [MenuBarItem],
        on screen: NSScreen
    ) -> MenuBarItem? {
        let itemWidth = bestBounds(for: item).width
        let leftBoundary = temporaryShowLeftBoundary(for: screen)

        let candidates = items
            .compactMap { candidate -> (item: MenuBarItem, minX: CGFloat)? in
                guard
                    candidate.tag != item.tag,
                    candidate.isOnScreen,
                    candidate.canBeHidden
                else {
                    return nil
                }
                return (item: candidate, minX: bestBounds(for: candidate).minX)
            }
            .sorted { $0.minX < $1.minX }

        return candidates
            .first { candidate in
                let projectedMinX = candidate.minX - itemWidth
                return projectedMinX >= leftBoundary
            }?
            .item
    }

    /// Returns the best available bounds for the given item.
    private func bestBounds(for item: MenuBarItem) -> CGRect {
        Bridging.getWindowBounds(for: item.windowID) ?? item.bounds
    }

    /// Returns the current section of the given item in the current
    /// menu bar ordering.
    private func section(
        of item: MenuBarItem,
        in items: [MenuBarItem]
    ) -> MenuBarSection.Name? {
        guard let hiddenControlItem = items.first(matching: .hiddenControlItem) else {
            return nil
        }

        let itemBounds = bestBounds(for: item)
        let hiddenBounds = bestBounds(for: hiddenControlItem)

        if itemBounds.minX >= hiddenBounds.maxX {
            return .visible
        }

        if let alwaysHiddenControlItem = items.first(matching: .alwaysHiddenControlItem) {
            let alwaysHiddenBounds = bestBounds(for: alwaysHiddenControlItem)
            if itemBounds.maxX <= hiddenBounds.minX &&
                itemBounds.minX >= alwaysHiddenBounds.maxX
            {
                return .hidden
            }
            if itemBounds.maxX <= alwaysHiddenBounds.minX {
                return .alwaysHidden
            }
        } else if itemBounds.maxX <= hiddenBounds.minX {
            return .hidden
        }

        return nil
    }

    /// Returns a fallback destination that guarantees placement in the
    /// specified section, without relying on stale neighbor anchors.
    private func fallbackDestination(
        for section: MenuBarSection.Name,
        in items: [MenuBarItem]
    ) -> MoveDestination? {
        switch section {
        case .visible:
            guard let hiddenControlItem = items.first(matching: .hiddenControlItem) else {
                return nil
            }
            return .rightOfItem(hiddenControlItem)
        case .hidden:
            guard let hiddenControlItem = items.first(matching: .hiddenControlItem) else {
                return nil
            }
            return .leftOfItem(hiddenControlItem)
        case .alwaysHidden:
            if let alwaysHiddenControlItem = items.first(matching: .alwaysHiddenControlItem) {
                return .leftOfItem(alwaysHiddenControlItem)
            }
            guard let hiddenControlItem = items.first(matching: .hiddenControlItem) else {
                return nil
            }
            return .leftOfItem(hiddenControlItem)
        }
    }

    /// Ensures that an item that originated in a hidden section does not
    /// remain misplaced after temporary rehide operations.
    private func ensureItemInOriginSection(
        _ item: MenuBarItem,
        originSection: MenuBarSection.Name
    ) async throws {
        guard originSection != .visible else {
            return
        }

        var items = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        guard let currentItem = items.first(matching: item.tag) else {
            throw EventError.cannotComplete
        }
        guard let currentSection = section(of: currentItem, in: items) else {
            logger.warning(
                """
                Could not verify section for temporarily shown item after rehide: \
                \(item.logString, privacy: .public)
                """
            )
            throw EventError.cannotComplete
        }
        guard currentSection != originSection else {
            return
        }
        guard let fallback = fallbackDestination(for: originSection, in: items) else {
            throw EventError.cannotComplete
        }

        logger.warning(
            """
            Correcting misplaced temporary item after rehide: \
            \(item.logString, privacy: .public), expected: \
            \(originSection.logString, privacy: .public), actual: \
            \(currentSection.logString, privacy: .public)
            """
        )

        try await move(item: currentItem, to: fallback)

        items = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        guard
            let updatedItem = items.first(matching: item.tag),
            section(of: updatedItem, in: items) == originSection
        else {
            logger.error(
                """
                Failed to restore temporary item to origin section: \
                \(item.logString, privacy: .public), expected: \
                \(originSection.logString, privacy: .public)
                """
            )
            throw EventError.cannotComplete
        }
    }

    /// Schedules a timer for the given interval that rehides the
    /// temporarily shown items when fired.
    private func runRehideTimer(for interval: TimeInterval? = nil) {
        guard let appState else {
            return
        }
        let interval = interval ?? appState.settings.advanced.tempShowInterval
        logger.debug(
            "\(LogPrefix.rehide, privacy: .public) Running rehide timer for interval: \(interval, format: .fixed, privacy: .public)"
        )
        rehideTimer?.invalidate()
        rehideTimer = .scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            logger.debug("\(LogPrefix.rehide, privacy: .public) Rehide timer fired")
            Task {
                await self.rehideTemporarilyShownItems()
            }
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

        guard let destination = getReturnDestination(for: item, in: items) else {
            logger.error("No return destination for \(item.logString, privacy: .public)")
            return
        }

        let originSection = temporaryOriginSection(for: item.tag)

        // Remove all items up to and including the hidden control item.
        if let index = items.firstIndex(matching: .hiddenControlItem) {
            items.removeSubrange(...index)
        }

        guard let targetItem = temporaryShowTargetItem(for: item, in: items, on: screen) else {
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
            try await move(item: item, to: .leftOfItem(targetItem))
        } catch {
            logger.error("Error showing item: \(error, privacy: .public)")
            return
        }

        let context: TemporarilyShownItemContext
        if let existingContext = temporarilyShownItemContexts.first(where: { $0.tag == item.tag }) {
            context = existingContext
        } else {
            let newContext = TemporarilyShownItemContext(
                tag: item.tag,
                returnDestination: destination,
                originSection: originSection
            )
            temporarilyShownItemContexts.append(newContext)
            context = newContext
        }

        immediateRehideTags.remove(item.tag)
        activeTemporarilyShownTags.insert(item.tag)
        scheduleTemporaryVisibilityRefresh()

        rehideTimer?.invalidate()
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
        guard let appState else {
            logger.error("Missing AppState, so not rehiding")
            return
        }

        guard !isRehidingTemporarilyShownItems else {
            return
        }

        guard !temporarilyShownItemContexts.isEmpty else {
            if let targetTags {
                immediateRehideTags.subtract(targetTags)
                activeTemporarilyShownTags.subtract(targetTags)
            }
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
            if let targetTags {
                immediateRehideTags.subtract(targetTags)
                activeTemporarilyShownTags.subtract(targetTags)
            }
            return
        }

        var shouldScheduleImmediateRehide = true
        isRehidingTemporarilyShownItems = true
        defer {
            isRehidingTemporarilyShownItems = false
            if shouldScheduleImmediateRehide {
                scheduleImmediateRehideIfNeeded()
            }
        }

        guard !contextsToRehide.contains(where: { $0.isShowingInterface }) else {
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
        rehideInFlightTags.formUnion(currentTags)
        defer {
            rehideInFlightTags.subtract(currentTags)
        }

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
                try await move(item: item, to: context.returnDestination)
                try await ensureItemInOriginSection(
                    item,
                    originSection: context.originSection
                )
                context.rehideAttempts = 0
                rehideInFlightTags.remove(context.tag)
                immediateRehideTags.remove(context.tag)
                activeTemporarilyShownTags.remove(context.tag)
            } catch {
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
                immediateRehideTags.formUnion(failedTags)
                activeTemporarilyShownTags.formUnion(failedTags)
                scheduleImmediateRehideIfNeeded(after: .seconds(retryInterval))
            }
        }
    }

    /// Removes a temporarily shown item from the cache, ensuring that
    /// the item is _not_ returned to its original location.
    func removeTemporarilyShownItemFromCache(with tag: MenuBarItemTag) {
        while let index = temporarilyShownItemContexts.firstIndex(where: { $0.tag == tag }) {
            logger.debug(
                """
                Removing temporarily shown item from cache: \
                \(tag, privacy: .public)
                """
            )
            temporarilyShownItemContexts.remove(at: index)
        }
        immediateRehideTags.remove(tag)
        activeTemporarilyShownTags.remove(tag)
        rehideInFlightTags.remove(tag)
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

// MARK: - MenuBarItemEventType

/// Event types for menu bar item events.
private enum MenuBarItemEventType {
    /// The event type for moving a menu bar item.
    case move(MoveSubtype)
    /// The event type for clicking a menu bar item.
    case click(ClickSubtype)

    var cgEventType: CGEventType {
        switch self {
        case .move(let subtype): subtype.cgEventType
        case .click(let subtype): subtype.cgEventType
        }
    }

    var cgEventFlags: CGEventFlags {
        switch self {
        case .move(.mouseDown): .maskCommand
        case .move, .click: []
        }
    }

    var cgMouseButton: CGMouseButton {
        switch self {
        case .move: .left
        case .click(let subtype): subtype.cgMouseButton
        }
    }

    // MARK: Subtypes

    /// Subtype for menu bar item move events.
    enum MoveSubtype {
        case mouseDown
        case mouseUp

        var cgEventType: CGEventType {
            switch self {
            case .mouseDown: .leftMouseDown
            case .mouseUp: .leftMouseUp
            }
        }
    }

    /// Subtype for menu bar item click events.
    enum ClickSubtype {
        case leftMouseDown
        case leftMouseUp
        case rightMouseDown
        case rightMouseUp
        case otherMouseDown
        case otherMouseUp

        var cgEventType: CGEventType {
            switch self {
            case .leftMouseDown: .leftMouseDown
            case .leftMouseUp: .leftMouseUp
            case .rightMouseDown: .rightMouseDown
            case .rightMouseUp: .rightMouseUp
            case .otherMouseDown: .otherMouseDown
            case .otherMouseUp: .otherMouseUp
            }
        }

        var cgMouseButton: CGMouseButton {
            switch self {
            case .leftMouseDown, .leftMouseUp: .left
            case .rightMouseDown, .rightMouseUp: .right
            case .otherMouseDown, .otherMouseUp: .center
            }
        }

        var clickState: Int64 {
            switch self {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown: 1
            case .leftMouseUp, .rightMouseUp, .otherMouseUp: 0
            }
        }
    }
}

// MARK: - CGEventField Helpers

private extension CGEventField {
    /// Key to access a field that contains the event's window identifier.
    static let windowID = CGEventField(rawValue: 0x33)! // swiftlint:disable:this force_unwrapping

    /// Fields that can be used to compare menu bar item events.
    static let menuBarItemEventFields: [CGEventField] = [
        .eventSourceUserData,
        .mouseEventWindowUnderMousePointer,
        .mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
        .windowID,
    ]
}

// MARK: - CGEventFilterMask Helpers

private extension CGEventFilterMask {
    /// Specifies that all events should be permitted during event suppression states.
    static let permitAllEvents: CGEventFilterMask = [
        .permitLocalMouseEvents,
        .permitLocalKeyboardEvents,
        .permitSystemDefinedEvents,
    ]
}

// MARK: - CGEventType Helpers

private extension CGEventType {
    /// A string to use for logging purposes.
    var logString: String {
        switch self {
        case .null: "null event"
        case .leftMouseDown: "leftMouseDown event"
        case .leftMouseUp: "leftMouseUp event"
        case .rightMouseDown: "rightMouseDown event"
        case .rightMouseUp: "rightMouseUp event"
        case .mouseMoved: "mouseMoved event"
        case .leftMouseDragged: "leftMouseDragged event"
        case .rightMouseDragged: "rightMouseDragged event"
        case .keyDown: "keyDown event"
        case .keyUp: "keyUp event"
        case .flagsChanged: "flagsChanged event"
        case .scrollWheel: "scrollWheel event"
        case .tabletPointer: "tabletPointer event"
        case .tabletProximity: "tabletProximity event"
        case .otherMouseDown: "otherMouseDown event"
        case .otherMouseUp: "otherMouseUp event"
        case .otherMouseDragged: "otherMouseDragged event"
        case .tapDisabledByTimeout: "tapDisabledByTimeout event"
        case .tapDisabledByUserInput: "tapDisabledByUserInput event"
        @unknown default: "unknown event"
        }
    }
}

// MARK: - CGMouseButton Helpers

private extension CGMouseButton {
    /// A string to use for logging purposes.
    var logString: String {
        switch self {
        case .left: "left mouse button"
        case .right: "right mouse button"
        case .center: "center mouse button"
        @unknown default: "unknown mouse button"
        }
    }
}

// MARK: - CGEvent Helpers

private extension CGEvent {
    /// Returns an event that can be sent to a menu bar item.
    ///
    /// - Parameters:
    ///   - item: The event's target item.
    ///   - source: The event's source.
    ///   - type: The event's specialized type.
    ///   - location: The event's location. Does not need to be
    ///     within the bounds of the item.
    static func menuBarItemEvent(
        item: MenuBarItem,
        source: CGEventSource,
        type: MenuBarItemEventType,
        location: CGPoint
    ) -> CGEvent? {
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type.cgEventType,
            mouseCursorPosition: location,
            mouseButton: type.cgMouseButton
        ) else {
            return nil
        }
        event.setFlags(for: type)
        event.setUserData(ObjectIdentifier(event))
        event.setWindowID(item.windowID, for: type)
        event.setClickState(for: type)
        return event
    }

    /// Returns a null event with unique user data.
    static func uniqueNullEvent() -> CGEvent? {
        guard let event = CGEvent(source: nil) else {
            return nil
        }
        event.setUserData(ObjectIdentifier(event))
        return event
    }

    /// Posts the event to the given event tap location.
    ///
    /// - Parameter location: The event tap location to post the event to.
    func post(to location: EventTap.Location) {
        let type = self.type
        Logger.menuBarItemManager.debug(
            """
            Posting \(type.logString, privacy: .public) \
            to \(location.logString, privacy: .public)
            """
        )
        switch location {
        case .hidEventTap: post(tap: .cghidEventTap)
        case .sessionEventTap: post(tap: .cgSessionEventTap)
        case .annotatedSessionEventTap: post(tap: .cgAnnotatedSessionEventTap)
        case .pid(let pid): postToPid(pid)
        }
    }

    /// Returns a Boolean value that indicates whether the given integer
    /// fields from this event are equivalent to the same integer fields
    /// from the specified event.
    ///
    /// - Parameters:
    ///   - other: The event to compare with this event.
    ///   - fields: The integer fields to check.
    func matches(_ other: CGEvent, byIntegerFields fields: [CGEventField]) -> Bool {
        fields.allSatisfy { field in
            getIntegerValueField(field) == other.getIntegerValueField(field)
        }
    }

    func setTargetPID(_ pid: pid_t) {
        let targetPID = Int64(pid)
        setIntegerValueField(.eventTargetUnixProcessID, value: targetPID)
    }

    private func setFlags(for type: MenuBarItemEventType) {
        flags = type.cgEventFlags
    }

    private func setUserData(_ bitPattern: ObjectIdentifier) {
        let userData = Int64(Int(bitPattern: bitPattern))
        setIntegerValueField(.eventSourceUserData, value: userData)
    }

    private func setWindowID(_ windowID: CGWindowID, for type: MenuBarItemEventType) {
        let windowID = Int64(windowID)

        setIntegerValueField(.mouseEventWindowUnderMousePointer, value: windowID)
        setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: windowID)

        if case .move = type {
            setIntegerValueField(.windowID, value: windowID)
        }
    }

    private func setClickState(for type: MenuBarItemEventType) {
        if case .click(let subtype) = type {
            setIntegerValueField(.mouseEventClickState, value: subtype.clickState)
        }
    }
}

// MARK: - Logger Helpers

private extension Logger {
    /// Logger for the menu bar item manager.
    static let menuBarItemManager = Logger(category: "MenuBarItemManager")
}
