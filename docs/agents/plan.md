# Refactoring Plan: Off-Screen Items & Temporary-Show System

## Goals

1. Unify off-screen item detection into a single, well-isolated component
2. Replace the 5-container temporary-show state with a per-item state
   machine
3. Extract the temporary-show subsystem from `MenuBarItemManager`
4. Consolidate all tuning constants
5. Preserve every behavioral fix from the branch
6. Keep the public API surface compatible with existing consumers

---

## Part 1: Component Architecture

### Current Structure (Monolithic)

```
MenuBarItemManager (2542 lines)
├── ItemCache (struct, nested)
│   ├── section storage
│   └── off-screen storage
├── CacheContext (struct, nested)
│   ├── notch detection
│   └── off-screen classification
├── CacheActor (actor, nested)
├── Item caching logic
├── Event helpers (postEventWithBarrier, scrombleEvent)
├── Moving items (move, postMoveEvents)
├── Clicking items (click, postClickEvents)
├── Temporarily showing items (~550 lines)
│   ├── TemporarilyShownItemContext
│   ├── 5 state containers + 3 tasks
│   ├── Placement planning
│   ├── Immediate rehide scheduling
│   ├── Post-rehide correction
│   └── Origin tracking
├── Control item ordering
└── CGEvent helpers (~150 lines)
```

### Proposed Structure

```
MenuBarItemManager (~1400 lines, down from 2542)
├── ItemCache (struct, nested — slimmed)
├── CacheActor (actor, nested — unchanged)
├── Item caching logic (uses ScreenGeometry + TemporaryShowCoordinator)
├── Event helpers (unchanged)
├── Moving items (unchanged)
├── Clicking items (unchanged)
├── Control item ordering (unchanged)
└── CGEvent helpers (unchanged)

ScreenGeometry (new, ~120 lines)
├── NotchGeometry (nested struct)
├── Off-screen classification
├── Placement boundary computation
└── All tuning constants

TemporaryShowCoordinator (new, ~500 lines)
├── TemporaryItemState (enum state machine)
├── TemporaryItemRecord (replaces TemporarilyShownItemContext)
├── Per-item state tracking
├── Rehide scheduling (timer + immediate)
├── Published suppression tags
└── Post-rehide section correction
```

**Rationale:** The three extracted concepts each have a clear single
responsibility:

- **ScreenGeometry** — pure geometry: "given a screen and notch frame,
  classify items and compute boundaries." No side effects, no state. Easy
  to unit test.
- **TemporaryShowCoordinator** — lifecycle management: "track items being
  temporarily shown, decide when to suppress/rehide, manage retries." Owns
  all temporary-show mutable state.
- **MenuBarItemManager** — orchestrator: "cache items, wire up observers,
  delegate to coordinator and geometry." Remains the `ObservableObject`
  that consumers observe.

---

## Part 2: ScreenGeometry — Pure Geometry Component

### Design

```swift
/// Pure geometry calculations for menu bar item classification.
/// No mutable state, no side effects, no system calls.
/// All methods are deterministic given the same inputs.
struct ScreenGeometry {
    /// Tuning constants for notch overlap detection.
    /// Documented with the hardware context they target.
    enum Constants {
        // -- Notch Detection --

        /// Horizontal expansion applied to each side of the notch
        /// frame before overlap testing. Accounts for sub-pixel
        /// rendering and antialiasing near the notch boundary.
        /// Tuned for 14"/16" MacBook Pro notch (2021-2024).
        static let notchHorizontalTolerance: CGFloat = 6

        /// Minimum absolute overlap width (pt) required before an
        /// item is classified as notch-occluded. Prevents edge-
        /// touching items from triggering false positives.
        static let notchMinimumOverlapWidth: CGFloat = 8

        /// Minimum fraction of an item's width that must overlap
        /// the notch range. Works in tandem with the absolute
        /// minimum — whichever is larger wins.
        static let notchMinimumOverlapFraction: CGFloat = 0.55

        // -- Temporary-Show Placement --

        /// Padding between the notch's trailing edge and the
        /// leftmost allowed position for a temporarily shown item.
        static let notchTrailingPadding: CGFloat = 30

        /// Final padding added to the computed left boundary.
        static let placementEdgePadding: CGFloat = 8

        /// Fallback width estimate for the app menu area when
        /// AX queries fail (e.g., no accessibility permission).
        /// Measured from the left edge of the display.
        static let appMenuFallbackWidth: CGFloat = 200
    }

    /// Notch geometry for a specific screen.
    struct NotchGeometry {
        let frame: CGRect

        /// Notch horizontal range expanded by tolerance.
        var tolerantRange: ClosedRange<CGFloat> {
            let minX = frame.minX - Constants.notchHorizontalTolerance
            let maxX = frame.maxX + Constants.notchHorizontalTolerance
            return minX...maxX
        }

        /// Horizontal overlap width between an item and the
        /// tolerant notch range.
        func overlapWidth(for itemBounds: CGRect) -> CGFloat {
            max(
                0,
                min(itemBounds.maxX, tolerantRange.upperBound) -
                    max(itemBounds.minX, tolerantRange.lowerBound)
            )
        }

        /// Whether the item is meaningfully occluded by the notch.
        /// Requires both minimum overlap AND center-under-notch.
        func occludes(_ itemBounds: CGRect) -> Bool {
            let overlap = overlapWidth(for: itemBounds)
            guard overlap > 0 else { return false }
            let required = max(
                Constants.notchMinimumOverlapWidth,
                itemBounds.width * Constants.notchMinimumOverlapFraction
            )
            let centerBehind = itemBounds.midX > tolerantRange.lowerBound
                && itemBounds.midX < tolerantRange.upperBound
            return overlap >= required && centerBehind
        }
    }

    let notch: NotchGeometry?

    /// Direct init for testing and callers that already have geometry.
    init(notch: NotchGeometry?) {
        self.notch = notch
    }

    /// Convenience init from a screen (used in production).
    init(screen: NSScreen) {
        self.notch = screen.frameOfNotch.map(NotchGeometry.init)
    }

    /// Classifies whether a visible-section item is off-screen.
    ///
    /// Takes primitive parameters (not `MenuBarItem`) so the method
    /// is fully unit-testable without constructing system objects.
    func isOffScreen(
        isOnScreen: Bool,
        itemBounds: CGRect
    ) -> Bool {
        if !isOnScreen { return true }
        if let notch, notch.occludes(itemBounds) { return true }
        return false
    }

    /// Computes the minimum X position for a temporarily shown
    /// item's left edge, given a screen.
    func temporaryShowLeftBoundary(
        for screen: NSScreen
    ) -> CGFloat {
        var boundary: CGFloat
        if let appMenuFrame = screen.getApplicationMenuFrame() {
            boundary = appMenuFrame.maxX
        } else {
            let displayBounds = CGDisplayBounds(screen.displayID)
            boundary = displayBounds.origin.x
                + Constants.appMenuFallbackWidth
        }
        if let notch {
            boundary = max(
                boundary,
                notch.frame.maxX + Constants.notchTrailingPadding
            )
        }
        return boundary + Constants.placementEdgePadding
    }
}
```

### Why a Struct, Not an Enum Namespace

Unlike the `Bridging` pattern (which is a stateless function namespace),
`ScreenGeometry` benefits from being a struct initialized with a screen
because:

1. The notch geometry is computed once per screen and reused across
   multiple calls during a single cache pass.
2. It naturally scopes the notch presence to the specific screen —
   no need to thread `frameOfNotch` as a parameter everywhere.
3. It's still value-type semantics — no mutable state, no reference
   cycles.

### Tradeoff: Extracting vs. Keeping Inline

**Option A (chosen): Separate `ScreenGeometry` struct.**
Pro: unit-testable, clear boundary, constants in one place.
Con: one more type to navigate.

**Option B: Keep as `CacheContext` nested struct.**
Pro: fewer files. Con: stays coupled to caching, can't test without
`CacheContext`, constants remain scattered.

**Option C: Free functions.**
Pro: simplest. Con: no natural grouping for constants, no encapsulation
of notch geometry.

---

## Part 3: TemporaryShowCoordinator — State Machine Design

### The Core Problem

The current code tracks temporary-show state across 5 containers:

```
temporarilyShownItemContexts  — [Context]      (source of truth)
activeTemporarilyShownTags    — Set<Tag>        (IceBar suppression)
immediateRehideTags           — Set<Tag>        (queued for rehide)
rehideInFlightTags            — Set<Tag>        (currently moving back)
isRehidingTemporarilyShownItems — Bool          (reentrancy guard)
```

Plus 3 async tasks:
```
rehideTimer                   — Timer?
immediateRehideRetryTask      — Task?
temporaryVisibilityRefreshTask — Task?
```

The relationships between these containers define an implicit state
machine. Each item can be in one of several states, but the code
expresses this as membership in different sets rather than as an
explicit per-item state.

### Per-Item State Machine

Replace the 5 containers with a single dictionary mapping each
temporarily shown item to its current lifecycle state:

```swift
/// Lifecycle states for a temporarily shown menu bar item.
enum TemporaryItemState: Equatable {
    /// Item has been moved to the visible area and is actively shown
    /// in the menu bar. It should be suppressed from IceBar.
    case active

    /// Item was active but got pushed off-screen (e.g., by a
    /// subsequent temporary-show or notch occlusion). Queued for
    /// immediate rehide. Suppressed from IceBar.
    case awaitingRehide

    /// Item is currently being moved back to its origin section.
    /// Suppressed from IceBar to prevent flash.
    case rehiding

    /// Item originated from the visible section and is no longer
    /// actively visible. It should appear in IceBar as off-screen
    /// content (not suppressed).
    case releasedToOffScreen
}
```

**State transitions:**

```
                ┌─────────────────────────────────────────┐
                │         temporarilyShow(item)           │
                │                                         ▼
                │                                    ┌─────────┐
                │    ┌──── pushed off-screen ────────│  active  │
                │    │    (hidden origin)             └────┬────┘
                │    ▼                                    │
         ┌──────────────┐                                 │
         │awaitingRehide│◄── retry after failure ─┐       │
         └──────┬───────┘                         │  rehideTimer
                │                                 │  fires or
                │ rehide starts                   │  immediate
                ▼                                 │  rehide runs
           ┌──────────┐                           │       │
           │ rehiding  │── move fails ────────────┘       │
           └─────┬────┘                                   │
                 │                                        │
                 │ move succeeds                          │
                 ▼                                        ▼
            (removed)                                (removed)

    For visible-origin items pushed off-screen:
    active ──── no longer visible ────► releasedToOffScreen
                                              │
                                              ▼
                                         (removed)
                                   (item appears as normal
                                    off-screen in cache)
```

### TemporaryItemRecord

```swift
/// Record for a temporarily shown menu bar item.
/// Replaces TemporarilyShownItemContext.
struct TemporaryItemRecord {
    let tag: MenuBarItemTag
    let returnDestination: MoveDestination
    let originSection: MenuBarSection.Name
    var state: TemporaryItemState
    var shownInterfaceWindow: WindowInfo?
    var rehideAttempts: Int = 0

    /// Whether the item's shown interface (popup/menu) is still
    /// visible on screen.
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
```

**Why struct, not class:** The current `TemporarilyShownItemContext` is a
class because it's mutated in-place inside arrays. With the dictionary
approach (`[MenuBarItemTag: TemporaryItemRecord]`), we can use value
types and mutate through subscript. This eliminates the reference-type
mutation concerns.

### TemporaryShowCoordinator

```swift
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
    /// Published so IceBar can observe reactively.
    @Published private(set) var suppressedTags = Set<MenuBarItemTag>()

    /// Scheduling infrastructure.
    private var rehideTimer: Timer?
    private var immediateRehideTask: Task<Void, Never>?
    private var visibilityRefreshTask: Task<Void, Never>?

    /// Serialization flag — prevents overlapping rehide operations.
    private var isRehiding = false

    /// Logger.
    private nonisolated let logger = Logger(
        category: "TemporaryShowCoordinator"
    )

    /// Timing constants.
    enum Timing {
        /// Delay before forced post-show visibility refresh.
        static let visibilityRefreshDelay: Duration = .milliseconds(200)

        /// Retry interval for immediate rehide after failure.
        static let immediateRehideRetry: Duration = .seconds(1)

        /// Retry interval for scheduled rehide after failure.
        static let scheduledRehideRetry: TimeInterval = 3

        /// Max rehide attempts before escalating to retry.
        static let maxRehideAttempts = 3
    }

    private weak var appState: AppState?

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

    /// All tags with records (for cache-if-needed bypass).
    var trackedTags: Set<MenuBarItemTag> {
        Set(records.keys)
    }

    /// Tags currently awaiting immediate rehide.
    var tagsAwaitingRehide: Set<MenuBarItemTag> {
        Set(records.filter { $0.value.state == .awaitingRehide }.keys)
    }

    // MARK: - State Mutations

    /// Registers a new temporarily shown item or updates an
    /// existing one to active state.
    func registerShow(
        tag: MenuBarItemTag,
        returnDestination: MoveDestination,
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

    /// Transitions an active item to awaitingRehide
    /// (hidden-origin pushed off-screen).
    func markForImmediateRehide(_ tag: MenuBarItemTag) {
        guard records[tag]?.state == .active else { return }
        records[tag]?.state = .awaitingRehide
        syncSuppressedTags()
        scheduleImmediateRehideIfNeeded()
    }

    /// Transitions a visible-origin item to released state.
    func releaseToOffScreen(_ tag: MenuBarItemTag) {
        guard records[tag] != nil else { return }
        records[tag]?.state = .releasedToOffScreen
        syncSuppressedTags()
    }

    /// Removes a record entirely (successful rehide or manual
    /// removal via layout drag).
    func removeRecord(for tag: MenuBarItemTag) {
        records.removeValue(forKey: tag)
        syncSuppressedTags()
        scheduleImmediateRehideIfNeeded()
    }

    /// Whether a specific tag is in active suppression.
    func isSuppressed(_ tag: MenuBarItemTag) -> Bool {
        suppressedTags.contains(tag)
    }

    // MARK: - Cache Integration

    /// Called during each cache pass for items that have a
    /// temporary-show record. Returns the cache disposition.
    enum CacheDisposition {
        /// Keep the item in its temporary position and insert
        /// it at its return destination in the cache.
        case keepInTemporaryPosition

        /// Suppress the item from cache entirely (will be
        /// rehidden soon).
        case suppress

        /// Release: let the item fall through to normal cache
        /// classification (it will appear as off-screen).
        case releaseToNormalClassification
    }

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
                // Transition back to active if previously queued.
                if record.state == .awaitingRehide {
                    records[tag]?.state = .active
                    syncSuppressedTags()
                }
                return .keepInTemporaryPosition
            }
            // Hidden-origin item pushed off-screen — queue rehide.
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
                // Visible-origin: release to appear as off-screen.
                if record.state != .releasedToOffScreen {
                    records[tag]?.state = .releasedToOffScreen
                    syncSuppressedTags()
                }
                return .releaseToNormalClassification
            }
            // Unknown visibility — stay suppressed to avoid dupes.
            return .suppress
        }
    }

    // MARK: - Rehide Scheduling

    /// Runs the rehide timer for scheduled (non-immediate) rehide.
    func scheduleRehide(
        interval: TimeInterval? = nil,
        using appState: AppState
    ) {
        let resolvedInterval = interval
            ?? appState.settings.advanced.tempShowInterval
        rehideTimer?.invalidate()
        rehideTimer = .scheduledTimer(
            withTimeInterval: resolvedInterval,
            repeats: false
        ) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            Task { await self.performRehide(using: appState) }
        }
    }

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
                guard let self, let appState else { return }
                await self.performRehide(
                    targeting: tags,
                    retryInterval: Timing.immediateRehideRetry,
                    using: appState
                )
            }
            return
        }

        immediateRehideTask?.cancel()
        immediateRehideTask = nil

        guard let appState else { return }
        Task { [weak self] in
            await self?.performRehide(
                targeting: tags,
                retryInterval: Timing.immediateRehideRetry,
                using: appState
            )
        }
    }

    /// Coalesced forced cache refresh after temporary-show moves.
    func scheduleVisibilityRefresh(using itemManager: MenuBarItemManager) {
        visibilityRefreshTask?.cancel()
        visibilityRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Timing.visibilityRefreshDelay)
                await itemManager.cacheItemsRegardless(
                    allowRecentMove: true
                )
            } catch {
                // Cancelled/coalesced — expected.
            }
        }
    }

    // MARK: - Rehide Execution

    // performRehide(targeting:retryInterval:using:) and
    // performRehide(using:) delegate to the shared
    // rehideItems(_:retryInterval:using:) below.

    func performRehide(using appState: AppState) async {
        let allTags = Set(records.keys)
        await rehideItems(
            allTags,
            retryInterval: Timing.scheduledRehideRetry,
            using: appState
        )
    }

    func performRehide(
        targeting tags: Set<MenuBarItemTag>,
        retryInterval: Duration,
        using appState: AppState
    ) async {
        await rehideItems(
            tags,
            retryInterval: TimeInterval(
                retryInterval.components.seconds
            ),
            using: appState
        )
    }

    /// Core rehide logic. Moves items back to their return
    /// destinations, verifies section placement, handles retries.
    private func rehideItems(
        _ targetTags: Set<MenuBarItemTag>,
        retryInterval: TimeInterval,
        using appState: AppState
    ) async {
        guard !isRehiding else { return }

        // Partition records into to-rehide and remaining.
        let toRehide = records.filter { targetTags.contains($0.key) }

        guard !toRehide.isEmpty else {
            for tag in targetTags { removeRecord(for: tag) }
            return
        }

        // Check if any are showing their interface.
        guard !toRehide.values.contains(where: \.isShowingInterface) else {
            if targetTags == Set(records.keys) {
                scheduleRehide(
                    interval: retryInterval,
                    using: appState
                )
            } else {
                scheduleImmediateRehideIfNeeded(
                    after: .seconds(retryInterval)
                )
            }
            return
        }

        isRehiding = true
        defer {
            isRehiding = false
            scheduleImmediateRehideIfNeeded()
        }

        // Transition all target records to .rehiding.
        for tag in toRehide.keys {
            records[tag]?.state = .rehiding
        }
        syncSuppressedTags()

        let items = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        var failedTags = Set<MenuBarItemTag>()
        let itemManager = appState.itemManager

        appState.hidEventManager.stopAll()
        defer { appState.hidEventManager.startAll() }

        for (tag, record) in toRehide {
            do {
                guard let item = items.first(matching: tag) else {
                    throw MenuBarItemManager.EventError.cannotComplete
                }
                try await itemManager.move(
                    item: item,
                    to: record.returnDestination
                )
                try await itemManager.ensureItemInOriginSection(
                    item,
                    originSection: record.originSection
                )
                removeRecord(for: tag)
            } catch {
                records[tag]?.rehideAttempts += 1
                let attempts = records[tag]?.rehideAttempts ?? 0
                if attempts >= Timing.maxRehideAttempts {
                    records[tag]?.rehideAttempts = 0
                    records[tag]?.state = .awaitingRehide
                    failedTags.insert(tag)
                } else {
                    records[tag]?.state = .awaitingRehide
                }
            }
        }

        if !failedTags.isEmpty {
            if targetTags == Set(records.keys) {
                scheduleRehide(
                    interval: retryInterval,
                    using: appState
                )
            } else {
                scheduleImmediateRehideIfNeeded(
                    after: .seconds(retryInterval)
                )
            }
        }

        syncSuppressedTags()
    }
}
```

### Why This Design

**Per-item enum vs. per-set tracking:**

| Aspect | Current (sets) | Proposed (enum) |
|--------|---------------|-----------------|
| "What state is item X in?" | Check 5 containers | `records[tag]?.state` |
| State transitions | Add/remove from multiple sets | Single assignment |
| Invariant enforcement | Manual sync via `didSet` | Enum cases are exhaustive |
| Reasoning about behavior | Trace through multiple methods | Match on state enum |
| Published output | Union of 2 sets via sync method | Filter records by state |

The enum approach makes impossible states unrepresentable. For example,
an item can't simultaneously be in `active` and `awaitingRehide` — the
enum enforces mutual exclusivity that the set-based approach requires
manual discipline to maintain.

**Coordinator as separate class vs. nested in MenuBarItemManager:**

A separate `@MainActor` class that follows the standard `performSetup`
pattern integrates naturally with the existing architecture. It can be
owned by `MenuBarItemManager` and exposed as needed. The coordinator
doesn't need to be an `ObservableObject` itself — its `suppressedTags`
can be published through `MenuBarItemManager` (see integration below).

Actually, making it `ObservableObject` with `@Published suppressedTags`
is cleaner — IceBar can observe it directly or via the item manager.

**Tradeoff: Coordinator holds `move` logic vs. delegates back:**

The coordinator should NOT own the `move(item:to:)` logic. Moving items
is a general-purpose capability of `MenuBarItemManager` unrelated to
temporary showing. The coordinator calls `itemManager.move()` and
`itemManager.ensureItemInOriginSection()` during rehide, but those are
public methods on the manager.

This means `ensureItemInOriginSection` and related helpers (`section(of:in:)`,
`fallbackDestination(for:in:)`) should stay on `MenuBarItemManager` since
they're about menu bar item positioning generally. The coordinator calls
them.

---

## Part 4: ItemCache Refinement

### Current Issues

1. `offScreenStorage` is a flat array with no section association. Items
   are always from the visible section, but nothing in the type enforces
   that.
2. `hiddenItemsIncludingOffScreen()` merges visible-section overflow into
   hidden-section display — surprising semantics.
3. `CacheAddress` enum distinguishes section vs. off-screen, but the
   off-screen items are always visible-section items.
4. The `managedItems(for:)` TODO.

### Proposed Changes

**Keep `offScreenStorage` as-is, but add documentation:**

```swift
/// Storage for menu bar items that macOS has hidden from the visible
/// section — either pushed behind the notch or overflowed by the app
/// menu. These items are surfaced in IceBar's hidden-section view
/// (not the visible-section view) because users expect to find
/// "items they can't see" through Ice's hidden-section UI.
private var offScreenStorage = [MenuBarItem]()
```

**Rename consumer-facing methods for clarity:**

```swift
/// Items to display in IceBar for the given section.
///
/// For the hidden section, this includes off-screen overflow items
/// (originally from the visible section) prepended to the hidden-
/// section items. This is because users access IceBar to find items
/// they can't see — off-screen visible items fit that expectation.
func iceBarItems(for section: MenuBarSection.Name) -> [MenuBarItem] {
    switch section {
    case .hidden:
        return offScreenStorage + self[.hidden]
    default:
        return self[section]
    }
}

/// Items to display in the layout settings for the given section.
///
/// For the visible section, this includes off-screen overflow items
/// prepended to show users the complete picture of what's in the
/// visible area.
func layoutItems(for section: MenuBarSection.Name) -> [MenuBarItem] {
    switch section {
    case .visible:
        return offScreenStorage + self[.visible]
    default:
        return self[section]
    }
}

/// All items across all sections, including off-screen overflow.
/// Used for search and global item lookup.
var allItems: [MenuBarItem] {
    offScreenStorage + MenuBarSection.Name.allCases.flatMap {
        self[$0]
    }
}

/// Whether the cache has any items that can be displayed in UI.
var hasDisplayableItems: Bool {
    !offScreenStorage.isEmpty
        || MenuBarSection.Name.allCases.contains {
            !self[$0].isEmpty
        }
}
```

**Remove `managedItems(for:)` wrapper** — callers use `cache[section]`
directly (it's already a public subscript).

**Remove `managedItems` computed property** — replace with `allItems`
or explicit section iteration at call sites.

### Tradeoff: Rename vs. Keep Current Names

**Option A (chosen): Rename to intent-based names** (`iceBarItems`,
`layoutItems`, `allItems`).
Pro: Each method documents which UI surface it serves. No confusion
about what "hidden items including off-screen" means.
Con: If a new UI surface appears, it needs a new method name.

**Option B: Keep current names** (`hiddenItemsIncludingOffScreen`, etc.).
Pro: Generic, reusable.
Con: The name `hiddenItemsIncludingOffScreen` is technically inaccurate
— the off-screen items aren't hidden-section items.

**Option C: Single method with display context parameter.**
Pro: One entry point. Con: Adds a parameter enum, more indirection.

Going with A because there are exactly 3 consumer contexts (IceBar,
Layout, Search) and each has slightly different needs. Being explicit
about the consumer prevents accidental misuse.

---

## Part 5: Integration — How Components Wire Together

### MenuBarItemManager Changes

```swift
@MainActor
final class MenuBarItemManager: ObservableObject {
    @Published private(set) var itemCache = ItemCache(displayID: nil)

    /// Coordinator for temporary-show lifecycle.
    let temporaryShowCoordinator = TemporaryShowCoordinator()

    // Remove:
    //   temporarilyShownItemContexts
    //   rehideInFlightTags
    //   activeTemporarilyShownTags
    //   immediateRehideTags
    //   isRehidingTemporarilyShownItems
    //   immediateRehideRetryTask
    //   temporaryVisibilityRefreshTask
    //   rehideTimer

    // Keep:
    //   @Published temporarilyShownItemTags — forwarded from coordinator

    // ...existing event/move/click infrastructure unchanged...

    func performSetup(with appState: AppState) async {
        self.appState = appState
        temporaryShowCoordinator.performSetup(with: appState)
        await cacheItemsRegardless()
        configureCancellables(with: appState)
    }

    private func configureCancellables(with appState: AppState) {
        var c = Set<AnyCancellable>()

        // ... existing observers ...

        // Forward coordinator's suppressed tags.
        temporaryShowCoordinator.$suppressedTags
            .sink { [weak self] tags in
                self?.temporarilyShownItemTags = tags
            }
            .store(in: &c)

        cancellables = c
    }
}
```

### uncheckedCacheItems Changes

The cache loop for temporary items simplifies dramatically:

```swift
// Current: ~100 lines of nested if/else with 5 set mutations
// Proposed:
if let record = temporaryShowCoordinator.record(for: item.tag) {
    let disposition = temporaryShowCoordinator.cacheDisposition(
        for: item.tag,
        isActivelyVisible: isActivelyVisible,
        isConfirmedNotVisible: isConfirmedNotVisible,
        isNotchOccluded: isNotchOccluded
    )
    switch disposition {
    case .keepInTemporaryPosition:
        context.temporarilyShownItems.append(
            (item, record.returnDestination)
        )
        continue
    case .suppress:
        continue
    case .releaseToNormalClassification:
        break // Fall through to normal classification
    }
}
```

The disposition method encapsulates all the origin-section logic,
visibility checks, and state transitions. The cache loop just acts on
the result.

### CacheContext Changes

`CacheContext` becomes lighter — it delegates geometry to
`ScreenGeometry`:

```swift
private struct CacheContext {
    let controlItems: ControlItemPair
    let geometry: ScreenGeometry
    var cache: ItemCache
    var temporarilyShownItems = [(MenuBarItem, MoveDestination)]()
    var shouldClearCachedItemWindowIDs = false

    // ... bestBounds, isValidForCaching stay ...

    // findSection delegates isOffScreen to geometry:
    func isOffScreen(
        _ item: MenuBarItem,
        itemBounds: CGRect
    ) -> Bool {
        geometry.isOffScreen(
            isOnScreen: item.isOnScreen,
            itemBounds: itemBounds
        )
    }
}
```

### Consumer Changes

**IceBar:**
```swift
// Before:
let result = itemManager.itemCache.hiddenItemsIncludingOffScreen()
let tempShownTags = itemManager.temporarilyShownItemTags
return result.filter { !tempShownTags.contains($0.tag) }

// After:
let result = itemManager.itemCache.iceBarItems(for: section)
let suppressed = itemManager.temporaryShowCoordinator.suppressedTags
return result.filter { !suppressed.contains($0.tag) }
```

Or if we keep forwarding through `temporarilyShownItemTags`:
```swift
let suppressed = itemManager.temporarilyShownItemTags
```

**LayoutBarContainer:**
```swift
// Before:
cache.visibleItemsIncludingOffScreen()

// After:
cache.layoutItems(for: .visible)
```

**Search:**
```swift
// Before:
itemManager.itemCache.visibleItemsIncludingOffScreen()
itemManager.itemCache.allItemsIncludingOffScreen

// After:
itemManager.itemCache.layoutItems(for: .visible)  // or allItems
itemManager.itemCache.allItems
```

**Image cache:**
```swift
// Before:
itemCache.hiddenItemsIncludingOffScreen()

// After:
itemCache.iceBarItems(for: .hidden)
```

---

## Part 6: File Organization

### New Files

```
Ice/MenuBar/MenuBarItems/
├── MenuBarItemManager.swift        (~1400 lines, down from 2542)
├── MenuBarItemImageCache.swift     (minor changes)
├── ScreenGeometry.swift            (~120 lines, new)
└── TemporaryShowCoordinator.swift  (~500 lines, new)
```

### What Moves Where

| Code | From | To |
|------|------|----|
| `NotchGeometry` + constants | `CacheContext` nested struct | `ScreenGeometry.NotchGeometry` |
| `isOffScreen()` | `CacheContext` method | `ScreenGeometry.isOffScreen()` |
| `temporaryShowLeftBoundary()` | `MenuBarItemManager` | `ScreenGeometry` |
| `overlapsNotchHorizontally()` | `CacheContext` method | `NotchGeometry.occludes()` |
| `TemporarilyShownItemContext` | `MenuBarItemManager` nested class | `TemporaryItemRecord` struct in coordinator |
| 5 state containers + sync | `MenuBarItemManager` properties | `TemporaryShowCoordinator.records` |
| `scheduleImmediateRehideIfNeeded` | `MenuBarItemManager` | `TemporaryShowCoordinator` |
| `rehideTemporarilyShownItems` | `MenuBarItemManager` | `TemporaryShowCoordinator.performRehide` |
| `scheduleTemporaryVisibilityRefresh` | `MenuBarItemManager` | `TemporaryShowCoordinator` |
| `temporaryOriginSection(for:)` | `MenuBarItemManager` | Used at registration time, stored in record |
| `temporaryShowTargetItem()` | `MenuBarItemManager` | Stays (it uses live item list + geometry) |
| `ensureItemInOriginSection()` | `MenuBarItemManager` | Stays (general positioning logic) |
| `section(of:in:)` | `MenuBarItemManager` | Stays |
| `fallbackDestination(for:in:)` | `MenuBarItemManager` | Stays |
| `removeTemporarilyShownItemFromCache` | `MenuBarItemManager` | Thin wrapper calling coordinator |
| `temporarilyShow(item:clickingWith:)` | `MenuBarItemManager` | Stays (orchestrates move + click + coordinator) |

### What Stays in MenuBarItemManager

- `ItemCache` (struct) — it's the manager's core published state
- `CacheActor` — cache serialization
- `CacheContext` — slimmed, delegates geometry
- `uncheckedCacheItems` — orchestrates caching using coordinator + geometry
- `cacheItemsRegardless` / `cacheItemsIfNeeded` — cache entry points
- All event infrastructure (`postEventWithBarrier`, `scrombleEvent`)
- All move infrastructure (`move`, `postMoveEvents`, etc.)
- All click infrastructure
- `temporarilyShow` — the high-level orchestration method
- `ensureItemInOriginSection` + helpers
- Control item ordering

---

## Part 7: Refactoring Strategy

### Phase 1: Extract ScreenGeometry (Low Risk)

1. Create `ScreenGeometry.swift` with the struct, `NotchGeometry`,
   `Constants`, and methods.
2. Update `CacheContext` to store a `ScreenGeometry` instead of raw
   `frameOfNotch`. Delegate `isOffScreen` and notch checks.
3. Update `temporaryShowLeftBoundary` to use `ScreenGeometry`.
4. Move constants from `CacheContext` static properties to
   `ScreenGeometry.Constants`.
5. **Test:** All off-screen detection and placement should behave
   identically. Manual test: notch occlusion, app menu overflow,
   temporary-show placement on notched and non-notched displays.

### Phase 2: Extract TemporaryShowCoordinator (Medium Risk)

1. Create `TemporaryShowCoordinator.swift` with the class,
   `TemporaryItemState` enum, `TemporaryItemRecord` struct.
2. Add `performSetup(with:)` and wire into `MenuBarItemManager.performSetup`.
3. Migrate state:
   - Replace `temporarilyShownItemContexts` array with
     `coordinator.records` dictionary.
   - Replace `activeTemporarilyShownTags`, `immediateRehideTags`,
     `rehideInFlightTags` with enum states.
   - Replace `isRehidingTemporarilyShownItems` with coordinator's
     `isRehiding`.
   - Move `rehideTimer`, `immediateRehideRetryTask`,
     `temporaryVisibilityRefreshTask` into coordinator.
4. Update `uncheckedCacheItems` to use `cacheDisposition()`.
5. Update `temporarilyShow` to call `coordinator.registerShow()`.
6. Update `rehideTemporarilyShownItems` to delegate to coordinator.
7. Forward `coordinator.$suppressedTags` -> `temporarilyShownItemTags`.
8. **Test:** Temporary show, rehide, immediate rehide for notch-pushed
   hidden-origin items, visible-origin release. Rapid successive shows.
   Interface-open detection and delayed rehide.

### Phase 3: Refine ItemCache API (Low Risk)

1. Rename helper methods to intent-based names.
2. Remove `managedItems` and `managedItems(for:)`.
3. Update all consumers to use new names.
4. Add documentation comments explaining the off-screen-in-hidden-section
   design decision.
5. **Test:** IceBar, LayoutBar, Search, image cache all display correct
   items.

### Phase 4: Cleanup

1. Remove dead code paths.
2. Verify all logging still works with new structure.
3. Check SwiftLint compliance.
4. Update AGENTS.md discoveries section.

---

## Part 8: Risks & Mitigations

### Risk: Coordinator Lifecycle Timing

The coordinator needs `appState` for rehide operations, but `appState`
is set during `performSetup`. If a cache pass triggers before setup
completes, the coordinator has no `appState`.

**Mitigation:** Same pattern as all other managers — guard on `appState`
being non-nil. `performSetup` runs `cacheItemsRegardless` first, so
the coordinator is wired before any cache pass could reference it.

### Risk: Published Property Chain

`coordinator.$suppressedTags` -> `itemManager.temporarilyShownItemTags`
adds a Combine hop. IceBar observes `itemManager`, so it will see updates
one run loop later.

**Mitigation:** Both are `@MainActor`, so the Combine sink fires
synchronously on the main actor. No observable delay. Alternatively,
IceBar could observe the coordinator directly, but that creates a wider
coupling surface.

### Risk: Rehide Calls Across Boundary

The coordinator needs to call `itemManager.move()` and
`itemManager.ensureItemInOriginSection()` during rehide. This creates
a bidirectional dependency: manager owns coordinator, coordinator calls
back to manager.

**Mitigation:** The coordinator receives `appState` (which holds the
manager), matching the existing pattern where managers cross-reference
through `appState`. Alternatively, the rehide execution could stay in
`MenuBarItemManager` with the coordinator only managing state/scheduling
and calling back to the manager for execution. This is the cleaner
option:

```swift
// In MenuBarItemManager:
func rehideItems(tags: Set<MenuBarItemTag>) async {
    // Get records from coordinator
    // Execute moves
    // Report success/failure back to coordinator
}
```

This keeps the coordinator as pure state + scheduling, and the manager
as the executor. No bidirectional dependency.

### Risk: State Machine Correctness

The enum state machine must handle all edge cases the current code
handles. The key transitions to verify:

1. `active` -> `awaitingRehide` (pushed off-screen, hidden-origin)
2. `active` -> `releasedToOffScreen` (confirmed not visible, visible-origin)
3. `awaitingRehide` -> `active` (item becomes visible again)
4. `awaitingRehide` -> `rehiding` (rehide starts)
5. `rehiding` -> `awaitingRehide` (rehide fails, retry)
6. `rehiding` -> removed (rehide succeeds)
7. Any state -> removed (manual removal via layout drag)
8. Re-show while `awaitingRehide` or `rehiding` (user shows again)

**Mitigation:** Transition 8 is the trickiest. The current code handles
it by checking for existing context. The coordinator handles it via
`registerShow` which sets state back to `.active` regardless of current
state. This is correct — a new show overrides any pending rehide.

---

## Part 9: Testing Strategy

### Testability Principles

The refactoring is designed so that each extracted component has a pure
logic core that can be unit tested without system dependencies (no
`NSScreen`, no window server, no running apps). This is achieved by:

1. **Primitive parameters over domain objects.** `ScreenGeometry.isOffScreen`
   takes `(isOnScreen: Bool, itemBounds: CGRect)` instead of
   `MenuBarItem`. `NotchGeometry` methods take `CGRect`. This
   eliminates the need to construct `MenuBarItem` (which requires
   `WindowInfo` from the window server) for geometry tests.

2. **State machine isolation.** `TemporaryShowCoordinator` state
   mutation methods (`registerShow`, `markForImmediateRehide`,
   `releaseToOffScreen`, `removeRecord`) and query methods
   (`cacheDisposition`, `syncSuppressedTags`, `isSuppressed`) operate
   on `MenuBarItemTag` + enums. `MenuBarItemTag` has a public init, so
   tests can construct tags freely. The `MoveDestination` stored in
   records is opaque to state logic — it's only read during rehide
   execution (which is not unit-tested).

3. **Intent-based ItemCache methods.** `iceBarItems(for:)`,
   `layoutItems(for:)`, `allItems`, `hasDisplayableItems` can be tested
   by constructing an `ItemCache` and populating it via the internal
   subscript setter and `addOffScreenItem(_:)` (accessible via
   `@testable import`). These tests need `MenuBarItem` instances, which
   can be constructed via `@testable` access to the private
   `init(uncheckedItemWindow:)` + a `WindowInfo` built from Codable
   (since `WindowInfo: Codable`).

### What Gets Tested

| Component | Testable Surface | Requires System? |
|-----------|-----------------|------------------|
| `NotchGeometry.tolerantRange` | Pure CGFloat math | No |
| `NotchGeometry.overlapWidth(for:)` | Pure CGRect overlap | No |
| `NotchGeometry.occludes(_:)` | Multi-criteria check | No |
| `ScreenGeometry.isOffScreen` | Bool + CGRect -> Bool | No |
| `TemporaryItemState` transitions | Enum assignment | No |
| `TemporaryShowCoordinator` state | Tag -> state mapping | No |
| `TemporaryShowCoordinator.syncSuppressedTags` | State -> tag set | No |
| `TemporaryShowCoordinator.cacheDisposition` | State + bools -> enum | No |
| `ItemCache.iceBarItems(for:)` | Section + offscreen merge | Test helper |
| `ItemCache.layoutItems(for:)` | Section + offscreen merge | Test helper |
| `ItemCache.allItems` | Full merge | Test helper |
| `ItemCache.hasDisplayableItems` | Emptiness check | Test helper |
| `ScreenGeometry.temporaryShowLeftBoundary` | Needs NSScreen | **Not tested** |
| `TemporaryItemRecord.isShowingInterface` | Needs WindowInfo | **Not tested** |
| Rehide execution | Needs AppState + moves | **Not tested** |

### Test File Organization

```
IceTests/
├── TestHelpers.swift              (~40 lines)
│   └── MenuBarItem + WindowInfo factories for test data
├── ScreenGeometryTests.swift      (~200 lines)
│   ├── NotchGeometry tests
│   └── isOffScreen tests
├── TemporaryShowCoordinatorTests.swift (~300 lines)
│   ├── State transition tests
│   ├── Suppression tag tests
│   └── Cache disposition tests
└── ItemCacheTests.swift           (~150 lines)
    ├── iceBarItems tests
    ├── layoutItems tests
    ├── allItems tests
    └── hasDisplayableItems tests
```

### Test Target Setup

The project currently has no test target. A new `IceTests` target will
be added to `Ice.xcodeproj` using Swift Testing (`import Testing`, not
XCTest). This is a unit test bundle target that links the `Ice` app
target with `@testable import Ice`.

**Why Swift Testing over XCTest:** Swift Testing uses `@Test` functions
and `#expect` macros, supports parameterized tests natively (ideal for
geometry boundary tests), and is the modern Apple-recommended framework.
Tests run in the same process as XCTest but with cleaner syntax.

---

## Task List

### Phase 0: Test Infrastructure Setup

- [x] **0.1 Add `IceTests` unit test target to Xcode project**
  Add a unit test bundle target `IceTests` to `Ice.xcodeproj`:
  - Target type: Unit Testing Bundle
  - Framework: Swift Testing (`import Testing`)
  - Host application: Ice
  - Deployment target: macOS 14.0 (match app target)
  - Add `@testable import Ice` support
  - Verify `xcodebuild -project Ice.xcodeproj -scheme Ice test`
    launches the test runner (even with 0 tests)

- [x] **0.2 Create test helpers for `MenuBarItem` construction**
  Create `IceTests/TestHelpers.swift` with:
  - `makeTag(namespace:title:)` -> `MenuBarItemTag` — convenience
    wrapper around the public init
  - `makeItem(namespace:title:windowID:bounds:isOnScreen:)` ->
    `MenuBarItem` — constructs a `WindowInfo` via `Codable`
    (`JSONDecoder`) with the required `kCGWindow*` keys, then calls
    the private `MenuBarItem.init(uncheckedItemWindow:)` via
    `@testable import`
  - Verify a test using `makeItem()` compiles and runs

### Phase 1: Extract ScreenGeometry (Low Risk)

- [x] **1.1 Create `ScreenGeometry.swift` file**
  Create `Ice/MenuBar/MenuBarItems/ScreenGeometry.swift` with the
  standard Ice file header. Add the `ScreenGeometry` struct with:
  - `Constants` enum containing all 6 tuning constants (moved from
    `CacheContext` statics + `temporaryShowLeftBoundary` literals)
  - `NotchGeometry` nested struct with `frame`, `tolerantRange`,
    `overlapWidth(for:)`, and `occludes(_:)` methods
  - Stored property `let notch: NotchGeometry?`
  - `init(notch: NotchGeometry?)` for direct construction (used by
    tests and by the `init(screen:)` convenience)
  - `init(screen: NSScreen)` that computes notch from
    `screen.frameOfNotch`
  - `isOffScreen(isOnScreen:itemBounds:)` method combining
    `!isOnScreen` and `notch.occludes()`
  - `temporaryShowLeftBoundary(for:)` method with app menu + notch +
    padding logic

- [x] **1.2 Wire `ScreenGeometry` into `CacheContext`**
  In `MenuBarItemManager.swift`:
  - Replace `CacheContext.frameOfNotch: CGRect?` with
    `geometry: ScreenGeometry`
  - Remove `CacheContext.notchHorizontalTolerance`,
    `notchMinimumOverlapWidth`, `notchMinimumOverlapFraction` statics
  - Remove `CacheContext.notchHorizontalRangeWithTolerance()`,
    `notchOverlapWidth(itemBounds:)`, `overlapsNotchHorizontally(itemBounds:)`
  - Update `CacheContext.isOffScreen(_:itemBounds:)` to delegate to
    `geometry.isOffScreen(isOnScreen: item.isOnScreen, itemBounds:)`
  - Update `CacheContext.init` to accept `ScreenGeometry` instead of
    `frameOfNotch: CGRect?`

- [x] **1.3 Update `CacheContext.findSection` callers**
  The `findSection` method internally calls `isOffScreen`, which now
  delegates to `ScreenGeometry`. Verify all call sites in
  `uncheckedCacheItems` still pass correct context. Update
  `overlapsNotchHorizontally` references in the temporary-item cache
  logic to use `geometry.notch?.occludes()`.

- [x] **1.4 Update `cacheItemsRegardless` to create `ScreenGeometry`**
  Replace the `frameOfNotch` local computation block with:
  ```swift
  let geometry = ScreenGeometry(screen: screen)
  ```
  Where `screen` is the `NSScreen` looked up from `displayID`. Pass
  `geometry` to `CacheContext.init` and to `uncheckedCacheItems` (or
  indirectly via context).

- [x] **1.5 Update `temporaryShowLeftBoundary` to use `ScreenGeometry`**
  In `MenuBarItemManager.temporaryShowTargetItem(for:in:on:)`:
  - Create a `ScreenGeometry(screen: screen)` (or accept it as param)
  - Replace inline `temporaryShowLeftBoundary(for:)` call with
    `geometry.temporaryShowLeftBoundary(for: screen)`
  - Remove the private `temporaryShowLeftBoundary(for:)` method from
    `MenuBarItemManager`

- [x] **1.6 Update notch occlusion logging in `uncheckedCacheItems`**
  The temporary-item cache logic logs notch ranges and item bounds.
  Update these log calls to use `geometry.notch?.tolerantRange` and
  `geometry.notch?.overlapWidth(for:)` instead of the removed
  `CacheContext` methods. Keep the same log content/format.

- [x] **1.7 Verify build compiles**
  Run `xcodebuild -project Ice.xcodeproj -scheme Ice -configuration
  Debug` to ensure no compilation errors.

- [x] **1.8 Run SwiftLint**
  Run `swiftlint` and fix any violations in the new/modified files.

- [x] **1.9 Write `NotchGeometry` unit tests**
  Create `IceTests/ScreenGeometryTests.swift`. Test `NotchGeometry`:
  - `tolerantRange`: verify frame `(100, 0, 200, 32)` produces range
    `94...306` (6pt tolerance each side)
  - `overlapWidth(for:)`:
    - Item fully inside notch range -> full item width
    - Item partially overlapping left edge -> correct partial width
    - Item partially overlapping right edge -> correct partial width
    - Item completely outside -> 0
    - Item exactly touching edge (zero-width overlap) -> 0
  - `occludes(_:)`:
    - Item with center inside notch + overlap > 8pt + overlap > 55%
      width -> `true`
    - Item with center inside notch but overlap < 8pt -> `false`
    - Item with center inside notch but overlap < 55% width -> `false`
    - Item with sufficient overlap but center outside notch -> `false`
    - Narrow item (< 15pt) fully under notch -> `true`
    - Wide item (> 200pt) barely clipping notch -> `false`
    - Item at exact boundary thresholds (parameterized tests)

- [x] **1.10 Write `ScreenGeometry.isOffScreen` unit tests**
  Add to `ScreenGeometryTests.swift`:
  - `isOnScreen: false`, no notch -> `true`
  - `isOnScreen: true`, no notch -> `false`
  - `isOnScreen: true`, notch present, item not occluded -> `false`
  - `isOnScreen: true`, notch present, item occluded -> `true`
  - `isOnScreen: false`, notch present, item occluded -> `true`
    (both conditions true)

- [x] **1.11 Verify all Phase 1 tests pass**
  Run `xcodebuild -project Ice.xcodeproj -scheme Ice test` and confirm
  all `ScreenGeometryTests` pass.

### Phase 2: Extract TemporaryShowCoordinator (Medium Risk)

- [x] **2.1 Create `TemporaryShowCoordinator.swift` with types**
  Create `Ice/MenuBar/MenuBarItems/TemporaryShowCoordinator.swift`
  with standard header. Add:
  - `TemporaryItemState` enum (`.active`, `.awaitingRehide`,
    `.rehiding`, `.releasedToOffScreen`)
  - `TemporaryItemRecord` struct (tag, returnDestination,
    originSection, state, shownInterfaceWindow, rehideAttempts,
    isShowingInterface computed property)
  - `TemporaryShowCoordinator` class shell with `@MainActor`,
    `ObservableObject`, `@Published suppressedTags`, logger
  - `Timing` enum with all timing constants
  - `performSetup(with:)` method

- [x] **2.2 Implement coordinator state query methods**
  Add to `TemporaryShowCoordinator`:
  - `records` dictionary property
  - `hasActiveRecords` computed property
  - `record(for:)` method
  - `trackedTags` computed property
  - `tagsAwaitingRehide` computed property
  - `syncSuppressedTags()` private method

- [x] **2.3 Implement coordinator state mutation methods**
  Add to `TemporaryShowCoordinator`:
  - `registerShow(tag:returnDestination:originSection:)`
  - `setInterfaceWindow(_:for:)`
  - `markForImmediateRehide(_:)`
  - `releaseToOffScreen(_:)`
  - `removeRecord(for:)`
  - `isSuppressed(_:)`

- [x] **2.4 Implement `CacheDisposition` and `cacheDisposition(for:...)`**
  Add the `CacheDisposition` enum and the `cacheDisposition` method
  that encapsulates origin-section-dependent logic. This replaces the
  ~100-line if/else block in `uncheckedCacheItems`.

- [x] **2.5 Implement rehide scheduling**
  Add to `TemporaryShowCoordinator`:
  - `scheduleRehide(interval:using:)` — timer-based scheduled rehide
  - `cancelRehideTimer()`
  - `scheduleImmediateRehideIfNeeded(after:)` — task-based immediate
    rehide for hidden-origin items pushed off-screen
  - `scheduleVisibilityRefresh(using:)` — coalesced post-show cache
    refresh

- [x] **2.6 Implement rehide execution**
  Add to `TemporaryShowCoordinator`:
  - `performRehide(using:)` — rehide all tracked items
  - `performRehide(targeting:retryInterval:using:)` — rehide specific
    tags
  - `rehideItems(_:retryInterval:using:)` — core rehide logic with
    state transitions to `.rehiding`, move execution via
    `appState.itemManager.move()`, post-rehide section verification
    via `appState.itemManager.ensureItemInOriginSection()`, retry
    handling, and failure escalation

- [x] **2.7 Wire coordinator into `MenuBarItemManager`**
  In `MenuBarItemManager`:
  - Add `let temporaryShowCoordinator = TemporaryShowCoordinator()`
  - Add `temporaryShowCoordinator.performSetup(with: appState)` in
    `performSetup`
  - Add Combine subscription forwarding
    `coordinator.$suppressedTags` -> `temporarilyShownItemTags`
  - Keep `@Published temporarilyShownItemTags` for backward compat

- [x] **2.8 Migrate `temporarilyShow(item:clickingWith:)` to use coordinator**
  Update the method to:
  - Call `coordinator.registerShow()` instead of creating/appending
    `TemporarilyShownItemContext`
  - Call `coordinator.setInterfaceWindow()` after the click
  - Call `coordinator.scheduleVisibilityRefresh()` after the move
  - Remove `immediateRehideTags.remove()` /
    `activeTemporarilyShownTags.insert()` — coordinator handles this
  - Call `coordinator.scheduleRehide()` instead of `runRehideTimer()`

- [x] **2.9 Migrate `uncheckedCacheItems` temporary-item logic**
  Replace the ~100-line temporary item handling block with:
  - Look up record via `coordinator.record(for: item.tag)`
  - Compute `isActivelyVisible`, `isConfirmedNotVisible`,
    `isNotchOccluded` using existing `CacheContext`/`ScreenGeometry`
  - Call `coordinator.cacheDisposition(for:...)` and switch on result
  - Remove local variables `suppressedTempTags`,
    `activeVisibleTempTags`, `queuedImmediateTags`
  - Remove the post-loop set operations on `immediateRehideTags`,
    `activeTemporarilyShownTags`
  - Call `coordinator.scheduleImmediateRehideIfNeeded()` after loop

- [x] **2.10 Migrate `rehideTemporarilyShownItems` to delegate**
  Replace both overloads:
  - `rehideTemporarilyShownItems()` ->
    `coordinator.performRehide(using: appState)`
  - Keep as thin wrappers on `MenuBarItemManager` if external callers
    exist (check `runRehideTimer` callback), or inline
  - Remove `isRehidingTemporarilyShownItems`, `rehideInFlightTags`,
    `activeTemporarilyShownTags`, `immediateRehideTags` properties

- [x] **2.11 Migrate `removeTemporarilyShownItemFromCache`**
  Replace with thin wrapper: `coordinator.removeRecord(for: tag)`.

- [x] **2.12 Migrate `cacheItemsIfNeeded` bypass check**
  Replace `!temporarilyShownItemContexts.isEmpty ||
  !immediateRehideTags.isEmpty` with
  `coordinator.hasActiveRecords ||
  !coordinator.tagsAwaitingRehide.isEmpty`.

- [x] **2.13 Remove old state properties and types**
  Delete from `MenuBarItemManager`:
  - `temporarilyShownItemContexts` property + `didSet`
  - `rehideInFlightTags` property + `didSet`
  - `activeTemporarilyShownTags` property + `didSet`
  - `immediateRehideTags` property
  - `isRehidingTemporarilyShownItems` property
  - `immediateRehideRetryTask` property
  - `temporaryVisibilityRefreshTask` property
  - `rehideTimer` property
  - `syncTemporarilyShownItemTags()` method
  - `scheduleImmediateRehideIfNeeded()` method
  - `scheduleTemporaryVisibilityRefresh()` method
  - `runRehideTimer()` method
  - `temporaryOriginSection(for:)` method (origin stored in record)
  - `TemporarilyShownItemContext` class

- [x] **2.14 Verify build compiles**
  Run `xcodebuild -project Ice.xcodeproj -scheme Ice -configuration
  Debug`.

- [x] **2.15 Run SwiftLint**
  Run `swiftlint` and fix any violations.

- [x] **2.16 Write coordinator state transition unit tests**
  Create `IceTests/TemporaryShowCoordinatorTests.swift`. Test:
  - `registerShow` creates record in `.active` state
  - `registerShow` for existing tag resets state to `.active`
  - `registerShow` for tag in `.awaitingRehide` state -> `.active`
  - `registerShow` for tag in `.rehiding` state -> `.active`
  - `markForImmediateRehide` transitions `.active` -> `.awaitingRehide`
  - `markForImmediateRehide` is no-op for non-`.active` states
  - `releaseToOffScreen` transitions any state -> `.releasedToOffScreen`
  - `removeRecord` removes record entirely
  - `removeRecord` for non-existent tag is no-op
  - Multiple items tracked simultaneously with independent states

- [x] **2.17 Write coordinator suppressed tags unit tests**
  Add to `TemporaryShowCoordinatorTests.swift`:
  - `.active` items appear in `suppressedTags`
  - `.awaitingRehide` items appear in `suppressedTags`
  - `.rehiding` items appear in `suppressedTags`
  - `.releasedToOffScreen` items do NOT appear in `suppressedTags`
  - Mixed states: only non-released items in `suppressedTags`
  - `removeRecord` updates `suppressedTags` immediately
  - `registerShow` updates `suppressedTags` immediately
  - Empty records -> empty `suppressedTags`

- [x] **2.18 Write coordinator cache disposition unit tests**
  Add to `TemporaryShowCoordinatorTests.swift`:
  - **Hidden-origin item, actively visible** -> `.keepInTemporaryPosition`
  - **Hidden-origin item, not visible** -> `.suppress` (and state
    becomes `.awaitingRehide`)
  - **Hidden-origin item in `.awaitingRehide`, becomes visible again**
    -> `.keepInTemporaryPosition` (and state reverts to `.active`)
  - **Visible-origin item, actively visible** -> `.keepInTemporaryPosition`
  - **Visible-origin item, confirmed not visible** ->
    `.releaseToNormalClassification` (and state becomes
    `.releasedToOffScreen`)
  - **Visible-origin item, unknown visibility (not confirmed)** ->
    `.suppress` (stay suppressed to avoid dupes)
  - **Unknown tag (no record)** -> `.releaseToNormalClassification`
  - **Notch-occluded hidden-origin item** -> `.suppress`
  - Verify state transitions are applied as side effects of
    `cacheDisposition` calls (not just return values)

- [x] **2.19 Write coordinator query method unit tests**
  Add to `TemporaryShowCoordinatorTests.swift`:
  - `hasActiveRecords` is `false` when empty, `true` when populated
  - `record(for:)` returns correct record or `nil`
  - `trackedTags` returns all registered tags
  - `tagsAwaitingRehide` returns only `.awaitingRehide` tags
  - `isSuppressed(_:)` matches `suppressedTags` membership

- [x] **2.20 Verify all Phase 2 tests pass**
  Run `xcodebuild -project Ice.xcodeproj -scheme Ice test` and confirm
  all `TemporaryShowCoordinatorTests` pass alongside Phase 1 tests.

### Phase 3: Refine ItemCache API (Low Risk)

- [x] **3.1 Add intent-based methods to `ItemCache`**
  Add to `ItemCache`:
  - `iceBarItems(for:)` — returns off-screen + hidden for `.hidden`,
    section items for others
  - `layoutItems(for:)` — returns off-screen + visible for `.visible`,
    section items for others
  - `allItems` computed property — all sections + off-screen
  - Document each with the off-screen-in-hidden-section design
    rationale

- [x] **3.2 Update IceBar consumers**
  In `IceBar.swift`:
  - `IceBarContentView.items`: replace
    `itemManager.itemCache.hiddenItemsIncludingOffScreen()` with
    `itemManager.itemCache.iceBarItems(for: section)`
  - `IceBarContentView.hasCachedItems`: already uses
    `hasDisplayableItems` — verify no change needed

- [x] **3.3 Update LayoutBarContainer consumer**
  In `LayoutBarContainer.swift`:
  - Replace `cache.visibleItemsIncludingOffScreen()` with
    `cache.layoutItems(for: .visible)`

- [x] **3.4 Update MenuBarSearchPanel consumers**
  In `MenuBarSearchPanel.swift`:
  - Replace `itemManager.itemCache.visibleItemsIncludingOffScreen()`
    with `itemManager.itemCache.layoutItems(for: .visible)`
  - Replace `itemManager.itemCache.allItemsIncludingOffScreen` with
    `itemManager.itemCache.allItems`

- [x] **3.5 Update MenuBarItemImageCache consumers**
  In `MenuBarItemImageCache.swift`:
  - Replace `itemCache.hiddenItemsIncludingOffScreen()` with
    `itemCache.iceBarItems(for: .hidden)` in `cachedItemsForCapture`
  - Replace `itemCache?.hiddenItemsIncludingOffScreen()` with
    `itemCache?.iceBarItems(for: .hidden)` in `cacheFailed`

- [x] **3.6 Remove old `ItemCache` methods**
  Remove from `ItemCache`:
  - `hiddenItemsIncludingOffScreen()`
  - `visibleItemsIncludingOffScreen()`
  - `allItemsIncludingOffScreen` computed property
  - `managedItems(for:)` (resolve the TODO)
  - `managedItems` computed property (replace call sites with
    `allItems` or explicit section iteration)

- [x] **3.7 Update internal `ItemCache` usage in `MenuBarItemManager`**
  Search for any remaining references to the removed methods within
  `MenuBarItemManager` itself (e.g., in `temporaryOriginSection`,
  which should now be gone, or in `cacheItemsIfNeeded`).

- [x] **3.8 Add documentation to `offScreenStorage`**
  Add the doc comment explaining that off-screen items are visible-
  section items surfaced in hidden-section UI because users look in
  IceBar for items they can't see.

- [x] **3.9 Verify build compiles**
  Run `xcodebuild -project Ice.xcodeproj -scheme Ice -configuration
  Debug`.

- [x] **3.10 Run SwiftLint**
  Run `swiftlint` and fix any violations.

- [x] **3.11 Write `ItemCache` intent-based method unit tests**
  Create `IceTests/ItemCacheTests.swift`. Use `makeItem()` from test
  helpers to populate caches. Test:
  - `iceBarItems(for: .hidden)` returns offScreen + hidden items
  - `iceBarItems(for: .hidden)` with no offscreen items returns just
    hidden items
  - `iceBarItems(for: .visible)` returns only visible items (no
    offscreen prepended)
  - `iceBarItems(for: .alwaysHidden)` returns only alwaysHidden items
  - `layoutItems(for: .visible)` returns offScreen + visible items
  - `layoutItems(for: .visible)` with no offscreen items returns just
    visible items
  - `layoutItems(for: .hidden)` returns only hidden items (no
    offscreen prepended)
  - `allItems` returns offScreen + visible + hidden + alwaysHidden
  - `allItems` with empty cache returns empty array
  - `hasDisplayableItems` is `false` for empty cache
  - `hasDisplayableItems` is `true` with only offscreen items
  - `hasDisplayableItems` is `true` with only section items
  - `hasDisplayableItems` is `true` with both
  - Item ordering: offScreen items come before section items in
    merged results

- [x] **3.12 Verify all Phase 3 tests pass**
  Run `xcodebuild -project Ice.xcodeproj -scheme Ice test` and confirm
  all `ItemCacheTests` pass alongside earlier tests.

### Phase 4: Cleanup & Documentation

- [x] **4.1 Remove dead code**
  Search for any orphaned methods, unused imports, or unreachable
  code paths introduced during migration. Check for commented-out
  code left during the refactor.

- [x] **4.2 Verify logging**
  Ensure all `logger.debug` / `logger.warning` / `logger.error` calls
  in the coordinator and geometry still compile and produce the same
  structured output (item tags, bounds, notch ranges). Check that
  log categories are set correctly.

- [x] **4.3 Run SwiftLint strict mode**
  Run `swiftlint --strict` to match CI requirements. Fix all
  violations.

- [x] **4.4 Run full Release build**
  Run `xcodebuild -project Ice.xcodeproj -scheme Ice -configuration
  Release` to catch warnings that only appear in Release.

- [x] **4.5 Update AGENTS.md**
  Update the discoveries section in `AGENTS.md` with:
  - Note about `ScreenGeometry` being the single source of truth for
    notch/off-screen detection
  - Note about `TemporaryShowCoordinator` owning per-item state
    machine
  - Update any stale references to old types/methods

- [x] **4.6 Run full test suite**
  Run `xcodebuild -project Ice.xcodeproj -scheme Ice test` and confirm
  all unit tests pass: `ScreenGeometryTests`,
  `TemporaryShowCoordinatorTests`, `ItemCacheTests`. Verify no test
  regressions from cleanup changes.

- [ ] **4.7 Manual testing matrix** *(requires running app on real hardware)*
  Test the following scenarios:
  - Non-notched display: items hidden by Ice appear in IceBar
  - Non-notched display: overflow items (many apps open) appear in
    IceBar
  - Notched display: items behind notch appear in IceBar
  - Notched display: temporary-show places item to the right of notch
  - Temporary-show with click: item appears, popup shows, rehide
    waits for popup close
  - Rapid successive temporary-shows: items don't duplicate in IceBar
  - Hidden-origin item pushed off-screen by subsequent temp-show:
    rehides immediately, doesn't appear as overflow
  - Visible-origin item pushed behind notch: appears as off-screen in
    IceBar (released state)
  - Layout settings: all sections show correct items including
    off-screen overflow
  - Search: all items searchable including off-screen overflow
  - Placeholder rendering: items with failed image capture show
    rounded rectangle placeholder
  - Rehide after timer: all temporarily shown items return to origin
  - Stale return destination: corrective move restores item to origin
    section

---

## Summary of Design Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Off-screen detection | Separate `ScreenGeometry` struct | Pure logic, testable, consolidates constants |
| Temporary-show state | Per-item enum state machine | Eliminates impossible states, single source of truth |
| State ownership | `TemporaryShowCoordinator` class | Single responsibility, isolates complexity |
| Rehide execution | Manager executes, coordinator schedules | Avoids bidirectional dependency |
| ItemCache API | Intent-based method names | Documents which UI surface each method serves |
| Coordinator observation | Forward `$suppressedTags` through manager | Maintains existing `@ObservedObject` patterns |
| File structure | 2 new files (~620 lines total) | Proportional to complexity being extracted |
| `TemporaryItemRecord` | Struct (value type) | Dictionary subscript mutation, no reference concerns |
| Notch geometry | Nested struct in `ScreenGeometry` | Computed once per screen, reused across cache pass |
| Constants | Enum namespace in `ScreenGeometry` | Single location, documented with hardware context |
| `isOffScreen` signature | Primitive params `(isOnScreen:itemBounds:)` | Fully testable without constructing system objects |
| Test framework | Swift Testing (`@Test`, `#expect`) | Modern Apple-recommended, parameterized test support |
| Test scope | Pure logic only, no system-dependent paths | Reliable CI-friendly tests, no flaky system state |
