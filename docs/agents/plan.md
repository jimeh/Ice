# Refactor Plan: Off-Screen Menu Bar Items + Temporary Show Architecture

## Purpose

Design a wholesale refactor for the branch behavior added on top of `macos-26`,
with these goals:

- Preserve the feature/fix coverage achieved in the current branch
- Unify behavior across all cache consumers (IceBar, LayoutBar, Search, image
  capture, settings loading state)
- Simplify state management (especially temporary-show / rehide lifecycle)
- Extract concepts into isolated components with clear responsibilities
- Make the system easier to reason about, test, and evolve

This plan is based on a re-read of `research-codex.md` and the current codebase
shape (manager-centric, `@MainActor`, `AppState` orchestration).

## Scope and Constraints

## In Scope

- Off-screen item detection and representation (notch + app-menu overflow)
- Unified presentation of off-screen items across all UI/capture consumers
- Temporary show / click / rehide lifecycle and visibility reconciliation
- Image capture behavior and partial-failure semantics
- Refactoring `MenuBarItemManager` into smaller components while preserving
  current external behavior

## Out of Scope (for this refactor)

- Rewriting the low-level CGEvent/event tap implementation logic from scratch
  (it is battle-tested and high-risk)
- Redesigning unrelated menu bar appearance/layout systems
- Changing user-facing feature semantics unless explicitly noted

## Non-Negotiable Behavioral Requirements (from Current Branch)

The refactor must retain all of these:

1. Off-screen visible items (notch/app-menu overflow) become accessible in IceBar
2. Overflow-only setups do not get stuck in loading states
3. Search and LayoutBar see the same off-screen items consistently
4. Partial image capture does not make items vanish
5. Temporarily shown items do not duplicate incorrectly in IceBar
6. Hidden-origin temporary items pushed off-screen are rehidden quickly
7. Visible-origin temporary items that become off-screen can reappear in IceBar
8. Temporary rehide placement is verified/corrected when anchors go stale

## Architectural Diagnosis (Current Branch)

The current branch solves the right problems, but with one major architectural
cost: too much behavior is encoded inside `MenuBarItemManager` as intertwined
state + cache mutation + projection logic.

Current pain points:

- Truth and presentation are mixed:
  - Cache reconstruction inserts temporarily shown items into original locations
  - Cache consumers then apply additional filtering/projection rules
- Off-screen handling is represented as special storage (`offScreenStorage`)
  instead of a normalized attribute of visible items
- Temporary-show lifecycle is encoded across multiple mutable sets:
  - `temporarilyShownItemContexts`
  - `rehideInFlightTags`
  - `activeTemporarilyShownTags`
  - `immediateRehideTags`
- Visibility classification, temporary state transitions, rehide scheduling, and
  UI suppression policy are spread across methods

The branch needed these changes to ship reliability fixes. A refactor should
keep the behavior but change the shape.

## Design Principles for the Refactor

1. Single source of truth
   - Observed menu bar state should represent reality only
   - UI-specific behavior should be applied as projections/overlays

2. Normalize data first, project later
   - Off-screen should be a visibility attribute, not separate ad hoc storage

3. Explicit state machine for temporary exposure
   - Replace "state by set membership" with named states and transitions

4. Separate pure logic from side effects
   - Geometry/classification/reducer logic should be pure and unit-testable
   - CGEvent posting / moving / clicking stays behind effect executors

5. Preserve manager facade
   - `MenuBarItemManager` remains the `AppState`-facing API surface initially
   - Internals get decomposed behind it

6. Incremental migration with compatibility shims
   - Avoid a flag day rewrite of all consumers and behavior

## Proposed Architecture (From Scratch, Adapted to Current Codebase)

### High-Level Overview

`MenuBarItemManager` becomes a thin orchestrator/facade that composes five
subsystems:

1. `MenuBarSnapshotRefreshController`
   - Refresh scheduling, coalescing, fingerprint checks, recent-move skip logic

2. `MenuBarSnapshotBuilder`
   - Builds a normalized snapshot of the actual menu bar state
   - Classifies section and visibility (including off-screen reasons)

3. `TemporaryExposureCoordinator`
   - Owns temporary-show state machine and rehide scheduling
   - Produces a presentation overlay (suppression + virtual return intent)

4. `MenuBarPresentationProjector`
   - Produces surface-specific item lists (IceBar, LayoutBar, Search, capture)
   - Combines observed snapshot + temporary exposure overlay

5. `MenuBarItemActionPerformer`
   - Move/click/event side effects (extracted from manager)

### Component Diagram

```mermaid
flowchart LR
    A["MenuBarItemManager (Facade)"] --> B["SnapshotRefreshController"]
    A --> C["SnapshotBuilder"]
    A --> D["TemporaryExposureCoordinator"]
    A --> E["PresentationProjector"]
    A --> F["ActionPerformer"]
    B --> C
    C --> G["ObservedMenuBarSnapshot"]
    G --> E
    D --> H["TemporaryExposureOverlay"]
    H --> E
    E --> I["IceBar / LayoutBar / Search"]
    E --> J["ImageCapture"]
    D --> F
    A --> K["Published Compatibility API"]
```

## Core Data Model Redesign

The key simplification is this:

- `ObservedMenuBarSnapshot` stores reality
- `TemporaryExposureOverlay` stores temporary-show state/policies
- `PresentationProjector` decides what each surface sees

No more "cache lies" where a snapshot is mutated to pretend temporary items are
back in their origin positions.

### 1. Observed Snapshot (Truth Model)

```swift
struct ObservedMenuBarSnapshot: Equatable {
    let displayID: CGDirectDisplayID?
    let capturedAt: ContinuousClock.Instant
    let fingerprint: [CGWindowID]
    let screenContext: MenuBarScreenContext
    let controls: MenuBarControlItems
    let items: [ObservedMenuBarItem]
    let diagnostics: SnapshotDiagnostics
}

struct MenuBarScreenContext: Equatable {
    let frameOfNotch: CGRect?
    let applicationMenuFrame: CGRect?
}

struct MenuBarControlItems: Equatable {
    let hidden: MenuBarItem
    let alwaysHidden: MenuBarItem?
}

struct ObservedMenuBarItem: Equatable {
    let item: MenuBarItem
    let section: MenuBarSection.Name
    let visibility: MenuBarItemVisibility
}

enum MenuBarItemVisibility: Equatable {
    case onScreen
    case offScreen(OffScreenReason)
}

enum OffScreenReason: Equatable {
    case systemReportedNotOnScreen
    case notchOccluded(NotchOcclusionEvidence)
}
```

Reasoning:

- Off-screen belongs to visibility, not storage topology
- Keeps "visible but off-screen" representable without a special array
- Enables consumer projections without duplicating items in the base snapshot

Tradeoff:

- Requires projection code to express more rules explicitly
- This is good complexity (localized and named) vs implicit cache conventions

### 2. Snapshot Diagnostics (Optional but Valuable)

```swift
struct SnapshotDiagnostics: Equatable {
    var droppedItems: [DroppedItemRecord]
    var warnings: [SnapshotWarning]
}
```

Examples:

- missing `sourcePID`
- section classification failure
- missing control item
- notch-overlap evidence for debug builds

Reasoning:

- Current code logs a lot (good), but logs are hard to compare/test
- Diagnostics enable debug assertions and shadow-mode diffing during migration

Tradeoff:

- Slightly larger snapshot object
- Can gate verbose evidence behind debug builds if needed

### 3. Temporary Exposure Overlay (Presentation/Control State)

```swift
struct TemporaryExposureOverlay: Equatable {
    var sessionsByTag: [MenuBarItemTag: TemporaryExposureSession]
    var suppressedTagsForIceBar: Set<MenuBarItemTag>
    var suppressedTagsForSearch: Set<MenuBarItemTag>
}
```

This overlay is derived from the temporary exposure state machine and current
observed visibility, not stored in `ObservedMenuBarSnapshot`.

Reasoning:

- Temporary-show is not "truth" about the menu bar layout
- It is UI/control workflow state layered on top of observed state

Tradeoff:

- Requires projector to compose snapshot + overlay
- In return, snapshot building becomes much simpler and less fragile

## Visibility Classification Subsystem

The current branch's notch logic is good but lives inside `CacheContext`.
Refactor it into a dedicated classifier.

### Proposed Components

1. `MenuBarSectionClassifier`
   - Determines `.visible` / `.hidden` / `.alwaysHidden` from control item
     bounds and item bounds

2. `OffScreenVisibilityClassifier`
   - Determines `.onScreen` vs `.offScreen(reason)`
   - Uses:
     - `item.isOnScreen`
     - notch overlap heuristics

3. `MenuBarItemClassifier`
   - Combines both into `ObservedMenuBarItem`

### Notch Heuristics Configuration

Move hard-coded heuristics into a named configuration:

```swift
struct NotchOcclusionHeuristics: Equatable {
    var horizontalTolerance: CGFloat = 6
    var minimumOverlapWidth: CGFloat = 8
    var minimumOverlapFraction: CGFloat = 0.55
}
```

Reasoning:

- Makes tuning explicit and testable
- Allows future per-display adjustments if macOS behavior changes

Tradeoff:

- One more type to carry around
- Worth it because these are branch-critical heuristics

### Classification API (Pure)

```swift
struct MenuBarItemClassifier {
    let heuristics: NotchOcclusionHeuristics

    func classify(
        item: MenuBarItem,
        controls: MenuBarControlItems,
        screenContext: MenuBarScreenContext
    ) -> ObservedMenuBarItem?
}
```

Reasoning:

- Pure API can be unit-tested with synthetic bounds
- Current `findSection` + `isOffScreen` behavior becomes isolated and reusable

## Unified Presentation Projection Layer

This is the highest-value simplification after the temp state machine.

Instead of consumers manually mixing:

- `managedItems(for:)`
- `hiddenItemsIncludingOffScreen()`
- `visibleItemsIncludingOffScreen()`
- `temporarilyShownItemTags` filtering

...all surfaces request projections from a single service.

### Surface-Centric API

```swift
enum MenuBarPresentationSurface: Equatable {
    case iceBar(section: MenuBarSection.Name)
    case layoutBar(section: MenuBarSection.Name)
    case search(section: MenuBarSection.Name)
    case imageCapture(section: MenuBarSection.Name)
}

struct MenuBarPresentationProjector {
    func items(
        for surface: MenuBarPresentationSurface,
        snapshot: ObservedMenuBarSnapshot,
        overlay: TemporaryExposureOverlay
    ) -> [MenuBarItem]
}
```

### Policy Table (Explicit Behavior)

Each surface gets explicit policies instead of hidden helper naming:

| Surface | Include visible off-screen items | Suppress temp items | Notes |
| --- | --- | --- | --- |
| IceBar hidden | Yes (prepend) | Yes | Main user-facing accessibility fix |
| IceBar visible | No | Yes | Avoid duplicates while temporarily shown |
| IceBar alwaysHidden | No | Yes | Same duplicate avoidance principle |
| LayoutBar visible | Yes (prepend) | No (default) | Structural editing view |
| LayoutBar hidden | No | No | Mirror actual section contents |
| Search visible | Yes | Yes (recommended) | Avoid duplicate activation during temp show |
| Search hidden | No | Yes (recommended) | Consistency with IceBar |
| Search alwaysHidden | No | Yes (recommended) | Consistency with IceBar |
| ImageCapture hidden | Yes (prepend) | N/A | Capture what hidden IceBar will render |
| ImageCapture visible/alwaysHidden | No | N/A | Capture those sections directly |

Reasoning:

- Makes all current branch "helper method" behavior explicit and auditable
- Prevents future regressions when adding another consumer

Tradeoff:

- Introduces a projector abstraction and policy table
- Worth it because consumer inconsistency was a recurring issue in the branch

### Optional `MenuBarPresentationState` (Derived Aggregate)

To reduce repeated projector calls and centralize secondary indexes, the manager
may publish a derived aggregate:

```swift
struct MenuBarPresentationState: Equatable {
    let hasDisplayableItems: Bool
    let iceBarItemsBySection: [MenuBarSection.Name: [MenuBarItem]]
    let layoutItemsBySection: [MenuBarSection.Name: [MenuBarItem]]
    let searchItemsBySection: [MenuBarSection.Name: [MenuBarItem]]
    let searchIndexByTag: [MenuBarItemTag: MenuBarItem]
}
```

Reasoning:

- Eliminates repeated projection recomputation in UI layers
- Replaces helper-footgun usage (`managedItems` vs off-screen-aware helpers)
- Makes "has items" semantics identical across IceBar/Search/Settings

Tradeoff:

- Slightly more memory and invalidation work
- Likely acceptable given menu bar item counts

### Compatibility Adapter for Existing `itemCache`

To migrate incrementally, keep `MenuBarItemManager.itemCache` for a while, but
back it with the new snapshot/projector:

```swift
struct LegacyItemCacheAdapter {
    let snapshot: ObservedMenuBarSnapshot
    let overlay: TemporaryExposureOverlay
    let projector: MenuBarPresentationProjector

    // Existing API preserved temporarily:
    func managedItems(for section: MenuBarSection.Name) -> [MenuBarItem]
    func hiddenItemsIncludingOffScreen() -> [MenuBarItem]
    func visibleItemsIncludingOffScreen() -> [MenuBarItem]
    var hasDisplayableItems: Bool { ... }
}
```

Reasoning:

- Allows UI/capture consumers to migrate gradually
- Shrinks risk of a flag-day refactor

Tradeoff:

- Temporary duplication and adapter complexity
- Acceptable during transition; remove after consumer migration

## Temporary Exposure Refactor (State Machine + Coordinator)

This is the centerpiece of the refactor.

The current branch proves the behavior needs an explicit model. The right design
is a dedicated coordinator with:

- explicit state machine
- reducer-style transitions (pure)
- side effects executed by coordinator/executors
- separate scheduling state

## State Machine Design: Use Orthogonal Enum Substates (Chosen)

A single monolithic enum for every temporary-exposure condition is possible, but
it becomes unwieldy fast because it combines:

- show flow state
- observed visibility state
- interface-open state
- rehide queue/worker state
- retry/backoff state

### Rejected: Single Monolithic Enum

Example (not chosen):

```swift
enum TemporaryExposureState {
    case requested
    case movingToTemporaryPosition
    case shownAwaitingClick
    case shownVisible
    case shownOffScreenVisibleOrigin
    case shownOffScreenHiddenOriginQueuedImmediateRehide
    case blockedByInterface(priority: RehidePriority)
    case blockedByUserInput(priority: RehidePriority)
    case rehiding(attempt: Int)
    case correctingPlacement(attempt: Int)
    case retryScheduled(at: ContinuousClock.Instant, attempt: Int)
    case completed
}
```

Problem:

- State explosion and duplication
- Hard to add a new blocker/reason without multiplying variants

### Chosen: Reducer + Orthogonal Enum Substates

Model each session as a composition of explicit sub-states:

```swift
struct TemporaryExposureSession: Equatable {
    let tag: MenuBarItemTag
    let origin: TemporaryExposureOrigin
    let showRequest: TemporaryShowRequest
    let returnPlan: ReturnPlacementPlan
    var phase: SessionPhase
    var observedVisibility: ObservedTemporaryVisibility
    var interfaceState: InterfacePresentationState
    var rehideState: RehideState
    var diagnostics: TemporaryExposureDiagnostics
}

enum SessionPhase: Equatable {
    case pendingShow
    case movingToTemporaryPosition
    case exposed
    case removingWithoutReturn
    case completed
}

enum ObservedTemporaryVisibility: Equatable {
    case unknown
    case activelyVisibleInMenuBar
    case notActivelyVisibleVisibleOrigin
    case notActivelyVisibleHiddenOrigin
    case offScreen(reason: OffScreenReason)
    case missingFromSnapshot
}

enum InterfacePresentationState: Equatable {
    case unknown
    case noInterfaceDetected
    case interfaceOpen(WindowInfo)
    case interfaceClosed
}

enum RehideState: Equatable {
    case none
    case timerScheduled(deadline: ContinuousClock.Instant)
    case immediateQueued
    case blocked(RehideBlocker, priority: RehidePriority)
    case inFlight(attempt: Int, priority: RehidePriority)
    case correctionInFlight(attempt: Int)
    case retryScheduled(
        deadline: ContinuousClock.Instant,
        priority: RehidePriority,
        attempt: Int
    )
}

enum RehideBlocker: Equatable {
    case interfaceStillOpen
    case recentUserInput
}

enum RehidePriority: Equatable {
    case normalTimer
    case immediate
}
```

Reasoning:

- Still explicit (enum states, named transitions)
- Avoids combinatorial explosion
- Easier to test and inspect
- Easier to derive suppression and scheduling decisions

Tradeoff:

- Requires reducer logic that interprets multiple dimensions
- But reducer is still cleaner than current "set algebra across properties"

### State Invariants (Critical)

These invariants should be encoded as reducer assertions (debug builds) and
covered by tests.

1. No completed session may remain suppressed
2. Hidden-origin session remains suppressed until successful rehide or explicit
   remove-without-return
3. Visible-origin session may become projectable again once no longer actively
   visible
4. At most one `RehideState.inFlight` operation per session
5. Rehide worker must not start while another rehide worker is active
6. `phase == .completed` implies `rehideState == .none`
7. `phase == .pendingShow` must not have `interfaceState == .interfaceOpen`
8. `phase == .removingWithoutReturn` implies no future rehide effects

Reasoning:

- The branch regressions were mostly invariant violations expressed implicitly
- Making them explicit is the main reliability payoff of the state machine

### Top-Level Session Transition Model (Conceptual)

The session is absent when idle. During its lifecycle, the top-level flow should
look like this:

```mermaid
stateDiagram-v2
    [*] --> PendingShow
    PendingShow --> MovingToTemp: "show requested"
    MovingToTemp --> Exposed: "move succeeded"
    MovingToTemp --> Completed: "move failed / aborted"
    Exposed --> Exposed: "snapshot updates / visibility changes"
    Exposed --> RehideQueued: "timer or immediate rehide requested"
    RehideQueued --> RehideBlocked: "interface open or user input"
    RehideQueued --> Rehiding: "worker starts"
    RehideBlocked --> RehideQueued: "blocker cleared"
    Rehiding --> Correction: "moved, needs section fix"
    Rehiding --> Completed: "rehide success"
    Rehiding --> RetryScheduled: "rehide failed"
    Correction --> Completed: "correction success"
    Correction --> RetryScheduled: "correction failed"
    RetryScheduled --> RehideQueued: "retry deadline"
    Exposed --> RemovingWithoutReturn: "explicit remove"
    RemovingWithoutReturn --> Completed: "cleanup"
    Completed --> [*]
```

Note:

- `RehideQueued`, `RehideBlocked`, `Rehiding`, `Correction`, and
  `RetryScheduled` are represented by `rehideState` + `phase == .exposed` (or
  `phase == .removingWithoutReturn` for explicit removal).
- The diagram shows conceptual flow, not literal enum cases.

### Key Transition Rules (Reducer Semantics)

These are the branch-critical behaviors and should be codified first.

#### Rule A: Hidden-Origin Session Pushed Off-Screen During Temp Show

Input:

- session `origin` is `.hidden` or `.alwaysHidden`
- snapshot says item is no longer actively visible in menu bar

Reducer result:

- keep session suppressed for IceBar/Search
- set `rehideState` to `.immediateQueued`
- emit `performRehide(priority: .immediate)` (or schedule if worker busy)

Why:

- Prevents the "disappears from menu bar and IceBar" failure mode

#### Rule B: Visible-Origin Session No Longer Actively Visible

Input:

- session `origin` is `.visible`
- snapshot says item is off-screen or otherwise not actively visible

Reducer result:

- mark `observedVisibility` accordingly
- do not force suppression solely because session exists
- projector may show item again according to snapshot visibility

Why:

- Preserves branch behavior where visible-origin temp items can reappear in
  IceBar as off-screen items

#### Rule C: Rehide In Flight Must Continue Suppression

Input:

- session `rehideState == .inFlight(...)`

Reducer/projector policy:

- keep item suppressed until success/failure event resolves state

Why:

- Prevents duplicate flicker while move-back is actively happening

#### Rule D: Explicit Remove Means "Do Not Return"

Input:

- `removeSession(tag:)` (compat path for layout drag/move)

Reducer result:

- move session to `.removingWithoutReturn`
- cancel timers/retries for that tag
- clear suppression after cleanup
- never enqueue rehide for that tag afterward

Why:

- Matches current `removeTemporarilyShownItemFromCache(with:)` semantics

## Temporary Exposure Reducer (Pure Transition Logic)

### Reducer Event Types

```swift
enum TemporaryExposureEvent {
    case requestShow(
        tag: MenuBarItemTag,
        origin: TemporaryExposureOrigin,
        returnPlan: ReturnPlacementPlan,
        request: TemporaryShowRequest
    )
    case didMoveToTemporaryPosition(tag: MenuBarItemTag)
    case didFailShowMove(tag: MenuBarItemTag, error: Error)
    case didClick(tag: MenuBarItemTag, interfaceWindow: WindowInfo?)
    case didFailClick(tag: MenuBarItemTag, error: Error)
    case observedSnapshot(ObservedMenuBarSnapshot)
    case rehideTimerFired
    case requestImmediateRehide(tag: MenuBarItemTag, reason: ImmediateRehideReason)
    case rehideWorkerStarted(targets: Set<MenuBarItemTag>)
    case didRehide(tag: MenuBarItemTag)
    case didFailRehide(tag: MenuBarItemTag, error: Error)
    case didVerifyReturnPlacement(tag: MenuBarItemTag, result: ReturnVerificationResult)
    case removeSession(tag: MenuBarItemTag)
}
```

The reducer returns:

- new `TemporaryExposureCoordinatorState`
- effect list (`TemporaryExposureEffect`)

### Effect Types (Executed by Coordinator)

```swift
enum TemporaryExposureEffect {
    case scheduleTimer(id: TimerID, deadline: ContinuousClock.Instant)
    case cancelTimer(id: TimerID)
    case performRehide(targets: Set<MenuBarItemTag>, priority: RehidePriority)
    case requestForcedSnapshotRefresh(after: Duration)
    case publishOverlay
    case log(TemporaryExposureLogEvent)
}
```

Reasoning:

- Reducer becomes deterministic and unit-testable
- Side effects (move, click, timer, refresh) are centralized and easier to
  inspect/cancel

Tradeoff:

- More scaffolding than direct imperative methods
- Worth it for this specific subsystem because branch complexity already demands
  it

### Coordinator Internals (How Reducer, Scheduler, and Effects Fit Together)

`TemporaryExposureCoordinator` should act like a small store:

```swift
@MainActor
final class TemporaryExposureCoordinator {
    private var state: TemporaryExposureCoordinatorState
    private let reducer: TemporaryExposureReducer
    private let scheduler: TemporaryExposureScheduler
    private let actionPerformer: MenuBarItemActionPerformer
    private let refreshRequester: SnapshotRefreshRequesting

    func send(_ event: TemporaryExposureEvent)
}
```

`send(_:)` flow:

1. Run reducer with current state + event
2. Replace state
3. Publish derived overlay/suppression compatibility values
4. Execute effects (possibly async)
5. Async effect results re-enter via `send(_:)`

Reasoning:

- Centralizes temp-show logic into one event loop
- Avoids interleaving imperative mutations across multiple methods

Tradeoff:

- Slightly more "architecture" than typical app code
- This subsystem now justifies it

## Suppression Policy as a Derived Function (No More Tag Sets)

Current branch stores multiple tag sets and unions them into
`temporarilyShownItemTags`.

Refactor approach:

- Store session state only
- Derive per-surface suppression sets from session states

### Derived Suppression Rules (Core)

For each session:

- Hidden/alwaysHidden origin:
  - suppress in IceBar while item is exposed, queued for immediate rehide,
    blocked, or rehiding
  - continue suppression until successful rehide (prevents duplicates/disappear)

- Visible origin:
  - suppress only while item is actively visible in menu bar
  - once not actively visible (including off-screen), allow projection to show
    it again according to snapshot visibility

- Rehide in-flight:
  - remain suppressed until operation completes/fails and reducer decides
    otherwise

This reproduces the branch's intent while eliminating "set bookkeeping" as a
primary storage model.

### Published Compatibility API

`MenuBarItemManager.temporarilyShownItemTags` stays published, but is now:

- a derived compatibility property from overlay/session state
- not a state store in itself

Reasoning:

- Preserves current UI usage (`IceBar` filtering) during migration
- Prevents synchronization bugs between multiple mutable sets

### Suppression Derivation API (Explicit, Testable)

Instead of directly publishing sets, expose a derivation helper:

```swift
struct TemporaryExposureSuppressionPolicy {
    func suppressedTags(
        for surface: MenuBarPresentationSurface,
        sessions: [MenuBarItemTag: TemporaryExposureSession]
    ) -> Set<MenuBarItemTag>
}
```

Reasoning:

- Suppression is a policy decision, not storage
- Lets tests verify branch-critical "hidden-origin vs visible-origin" behavior

## Temporary Show Planning and Return Placement (Extracted)

The current branch improved placement a lot. The refactor should keep those
ideas but move them into named planners.

### 1. Temporary Show Placement Planner

Components:

- `TemporaryShowBoundaryCalculator`
  - Computes left boundary from app menu frame and notch frame
  - Includes fallback when app menu frame is unavailable

- `TemporaryShowAnchorSelector`
  - Evaluates candidate items and projected placement
  - Picks first valid anchor in sorted order

Proposed API:

```swift
struct TemporaryShowPlanner {
    func plan(
        for item: MenuBarItem,
        among currentItems: [MenuBarItem],
        on screen: NSScreen,
        boundsProvider: (MenuBarItem) -> CGRect
    ) -> TemporaryShowPlan?
}

struct TemporaryShowPlan: Equatable {
    let moveDestination: MenuBarItemManager.MoveDestination
    let leftBoundary: CGFloat
    let chosenAnchorTag: MenuBarItemTag
}
```

Reasoning:

- Current behavior is already good, but hidden in `MenuBarItemManager`
- Planner extraction makes it testable and reusable

Tradeoff:

- More types/files
- Strongly worth it because placement correctness drives downstream stability

### 2. Return Placement Plan (Upgrade from Single `returnDestination`)

Current code stores one `returnDestination`, then falls back to section repair if
it goes stale. From scratch, we should capture richer origin information.

Proposed type:

```swift
struct ReturnPlacementPlan: Equatable {
    let originSection: MenuBarSection.Name
    let primaryAnchor: RelativeAnchor?
    let secondaryAnchors: [RelativeAnchor]
    let sectionFallback: SectionFallbackAnchor
    let originNeighborhood: OriginNeighborhood
}

enum RelativeAnchor: Equatable {
    case leftOf(MenuBarItemTag)
    case rightOf(MenuBarItemTag)
}

struct OriginNeighborhood: Equatable {
    let leftNeighbor: MenuBarItemTag?
    let rightNeighbor: MenuBarItemTag?
    let ordinalInSection: Int?
}
```

Rehide algorithm:

1. Try `primaryAnchor` if target still exists
2. Try `secondaryAnchors` in order
3. Apply `sectionFallback`
4. Verify final section
5. Optionally verify neighborhood/ordinal (best effort)

Reasoning:

- Stronger than current single-anchor + post-fix strategy
- Reduces ordering drift and rehide correction churn

Tradeoff:

- More data captured at temporary-show start
- Minimal runtime cost, significant reliability upside

### Return Verification Result (Make Correction Decisions Explicit)

```swift
enum ReturnVerificationResult: Equatable {
    case correctSection
    case wrongSection(expected: MenuBarSection.Name, actual: MenuBarSection.Name)
    case itemMissing
    case couldNotClassify
}
```

Reasoning:

- Current code logs and throws generic errors in multiple paths
- Explicit verification results make reducer retries/corrections testable

## Rehide Scheduling and Worker Execution

Current code mixes:

- `Timer`
- `Task.sleep`
- immediate retry task
- in-flight guard

Refactor target:

- one scheduler abstraction
- one serialized rehide worker
- explicit scheduling reasons

### Proposed `TemporaryExposureScheduler`

```swift
@MainActor
final class TemporaryExposureScheduler {
    private let clock: any Clock<Duration>
    private var pendingTimerTask: Task<Void, Never>?
    private var rehideWorkerTask: Task<Void, Never>?
}
```

Key behaviors:

- Coalesced timer scheduling (replaces `Timer` + retry tasks split)
- Serialized worker execution
- Retry backoff scheduling via same mechanism
- Cancellation-safe cleanup

Reasoning:

- Current logic already behaves like a scheduler
- A single scheduler reduces mental overhead and race risk

Tradeoff:

- Replacing `Timer` with `Task` requires careful testing on main actor
- Worth it for unified cancellation and testability (injectable clock)

### Worker Responsibilities (Single Responsibility)

Rehide worker should do only:

1. Select target sessions to process (already decided by reducer)
2. Check blockers (interface open, user input)
3. Execute move back via `ActionPerformer`
4. Verify/correct placement via `ReturnPlacementVerifier`
5. Report results back to reducer as events

It should not:

- directly mutate UI suppression sets
- rebuild snapshots
- decide projection behavior

### Global Coordinator State (Separate from Per-Session State)

In addition to per-session state, the coordinator needs explicit global state.

```swift
struct TemporaryExposureCoordinatorState: Equatable {
    var sessions: [MenuBarItemTag: TemporaryExposureSession]
    var worker: RehideWorkerState
    var timers: [TimerID: ContinuousClock.Instant]
}

enum RehideWorkerState: Equatable {
    case idle
    case running(targets: Set<MenuBarItemTag>, priority: RehidePriority)
}
```

Reasoning:

- Current code uses `isRehidingTemporarilyShownItems` + ad hoc tasks
- A named global worker state is clearer and easier to assert

## Snapshot Refresh Orchestration Refactor

Current `cacheActor` + recent-move skip + forced refresh behavior is reasonable,
but spread across `MenuBarItemManager`.

Refactor into `MenuBarSnapshotRefreshController`.

### Responsibilities

- Maintain last fingerprint (`[CGWindowID]`)
- Coalesce/cancel overlapping refresh tasks
- Apply recent-move skip policy
- Support forced refresh bypass after temporary-show move
- Trigger control-item order repair when needed

### Proposed API

```swift
actor MenuBarSnapshotRefreshController {
    func refreshIfNeeded(reason: RefreshReason) async -> RefreshResult
    func refreshRegardless(reason: RefreshReason) async -> RefreshResult
    func invalidateFingerprint()
}

enum RefreshReason: Equatable {
    case startup
    case polling
    case settingsOpened
    case temporaryShowForcedFollowUp
    case temporaryExposureStateActive
    case screenOrSpaceChanged
}
```

Reasoning:

- Makes cache refresh decisions explicit and observable
- Improves debuggability around "why was refresh skipped/run?"

Tradeoff:

- Adds another coordinator type
- Reduces hidden behavior inside `MenuBarItemManager`

## Control Item Order Repair as a Validation/Repair Step

Current code repairs control item ordering before caching.

Keep the behavior, but split it into:

- `ControlItemOrderValidator` (pure)
- `ControlItemOrderRepairer` (side effect using `ActionPerformer`)

Proposed refresh flow:

1. Scan raw items
2. Extract control items
3. Validate order
4. If invalid:
   - request repair
   - rescan
5. Build snapshot

Reasoning:

- Separates "detect invalid topology" from "mutate system to repair"
- Easier to test and log

Tradeoff:

- Potential extra scan after repair
- Acceptable and clearer

## `MenuBarItemActionPerformer` Extraction (Move/Click/Event Side Effects)

The event/move/click code is large, specialized, and risky. It should be
extracted, not redesigned.

### Responsibilities

- `move(item:to:)`
- `click(item:with:)`
- low-level event posting / barriers / scromble behavior
- move timing and timeout adaptation

### What stays in manager/coordinator instead

- deciding *when* to move/click
- temporary-show lifecycle transitions
- rehide scheduling

Reasoning:

- High-value SRP improvement with low semantic risk
- Keeps battle-tested event code intact while shrinking manager size

Tradeoff:

- Some methods currently depend on manager fields (timeouts, timestamps)
- Solve by moving those fields into performer and exposing status hooks

### Performer Status Hooks

`MenuBarItemActionPerformer` should expose:

- `lastMoveOperationTimestamp`
- `lastMoveOccurred(within:)`

So the refresh controller and image cache can preserve recent-move skip behavior.

## Image Capture Refactor (Unify Selection + Coverage Semantics)

The branch fixed important edge cases. The refactor should make that behavior
explicit and reusable.

## 1. Selection Delegates to Presentation Projector

Instead of `MenuBarItemImageCache` manually re-encoding section quirks
(`hidden` includes off-screen visible), image capture asks the projector:

```swift
let items = projector.items(
    for: .imageCapture(section: section),
    snapshot: snapshot,
    overlay: overlay
)
```

Reasoning:

- One source of truth for what each surface should render/capture
- Prevents future drift between UI and image capture target selection

## 2. Replace Boolean `cacheFailed(for:)` with Coverage (Keep Adapter)

Current boolean is ambiguous. From scratch:

```swift
enum CaptureCoverage: Equatable {
    case noneExpected
    case complete
    case partial(missingTags: Set<MenuBarItemTag>)
    case failedAll(expectedTags: Set<MenuBarItemTag>)
}
```

`MenuBarItemImageCache` publishes coverage per section.

UI behavior:

- `complete`: render images
- `partial`: render available images + placeholders
- `failedAll`: show failure UI for section (if needed)

Compatibility:

- Keep `cacheFailed(for:)` temporarily as:
  - `true` only for `failedAll`
  - `false` otherwise

Reasoning:

- Encodes the branch's "section-level success with partial captures" explicitly

Tradeoff:

- API churn in image cache consumers
- Worth it for correctness and debuggability

## 3. Shared Placeholder Contract (Conceptual, Not Shared View Type)

IceBar (SwiftUI) and LayoutBar (`NSView`) use different UI frameworks, so do not
force a shared rendering implementation.

Do define a shared contract:

- Placeholder means "identity present, image unavailable"
- Placeholder must remain actionable/clickable where applicable
- Placeholder style should be subtle and non-error-seeming

Reasoning:

- Preserves the branch's UX improvement without over-abstracting UI code

## Public API Shape of `MenuBarItemManager` After Refactor (Facade)

### Keep (or preserve behavior)

- `@Published private(set) var itemCache` (compatibility adapter during
  migration)
- `@Published private(set) var temporarilyShownItemTags` (derived compatibility)
- `click(item:with:)`
- `move(item:to:)`
- `temporarilyShow(item:clickingWith:)`
- `rehideTemporarilyShownItems()`
- `removeTemporarilyShownItemFromCache(with:)`
- `cacheItemsRegardless(...)`
- `cacheItemsIfNeeded()`

### Add (new internal/public models)

- `@Published private(set) var observedSnapshot`
- `@Published private(set) var temporaryExposureOverlay`
- `@Published private(set) var presentationState` (optional)

### Migration strategy for callers

Phase-based:

1. Keep existing API stable
2. Migrate consumers to `presentationProjector` / `presentationState`
3. Remove legacy `itemCache` helpers after all consumers switch

Reasoning:

- Minimizes refactor blast radius
- Preserves current app behavior during transition

## Current-to-Target Responsibility Mapping (Execution Guide)

This maps the current branch implementation shape to the proposed architecture.
The goal is to make it obvious where code moves during refactor phases.

### Current `MenuBarItemManager` Fields -> Target Owner

- `itemCache`
  - Target: `ObservedMenuBarSnapshot` + `MenuBarPresentationProjector`
  - Transitional owner: `LegacyItemCacheAdapter`

- `cacheActor` (`cacheTask`, cached fingerprints)
  - Target: `MenuBarSnapshotRefreshController`

- `temporarilyShownItemContexts`
  - Target: `TemporaryExposureCoordinatorState.sessions`

- `rehideInFlightTags`
  - Target: derived from session `rehideState == .inFlight(...)`

- `activeTemporarilyShownTags`
  - Target: derived from `TemporaryExposureSuppressionPolicy`

- `immediateRehideTags`
  - Target: derived from session `rehideState == .immediateQueued`

- `isRehidingTemporarilyShownItems`
  - Target: `RehideWorkerState`

- `rehideTimer`, `immediateRehideRetryTask`
  - Target: `TemporaryExposureScheduler`

- `temporaryVisibilityRefreshTask`
  - Target: temp coordinator effect -> refresh controller

- `lastMoveOperationTimestamp`, `moveOperationTimeouts`
  - Target: `MenuBarItemActionPerformer`

### Current `MenuBarItemManager` Methods -> Target Component

- `uncheckedCacheItems(...)`
  - Split into:
    - `MenuBarSnapshotBuilder`
    - `MenuBarItemClassifier`
    - `MenuBarPresentationProjector` (temp overlay composition, not cache insert)

- `cacheItemsRegardless(...)`, `cacheItemsIfNeeded()`
  - Orchestrated by `MenuBarSnapshotRefreshController`
  - Manager remains facade entrypoint

- `temporaryOriginSection(for:)`
  - Replaced by `TemporaryExposureOrigin` captured from projector/snapshot at
    show request time

- `scheduleImmediateRehideIfNeeded(...)`
  - Replaced by reducer effects + `TemporaryExposureScheduler`

- `scheduleTemporaryVisibilityRefresh()`
  - Replaced by reducer effect (`requestForcedSnapshotRefresh`)

- `temporaryShowLeftBoundary(...)`
- `temporaryShowTargetItem(...)`
  - Move into `TemporaryShowPlanner`

- `fallbackDestination(...)`
- `ensureItemInOriginSection(...)`
  - Move into `ReturnPlacementPlan` + `ReturnPlacementVerifier`

- `temporarilyShow(...)`
  - Manager facade delegates to temp coordinator
  - Coordinator uses planner + action performer + reducer

- `rehideTemporarilyShownItems(...)`
  - Manager facade delegates to temp coordinator
  - Worker + reducer handle state transitions

- `removeTemporarilyShownItemFromCache(...)`
  - Manager facade delegates `removeSession(tag:)`
  - Semantics preserved via explicit `.removingWithoutReturn` flow

- `move(...)`, `click(...)`, event helper methods
  - Move into `MenuBarItemActionPerformer`

### Current Consumer Helper Usage -> Target API

- `hiddenItemsIncludingOffScreen()`
  - `projector.items(for: .iceBar(section: .hidden), ...)`
  - `projector.items(for: .imageCapture(section: .hidden), ...)`

- `visibleItemsIncludingOffScreen()`
  - `projector.items(for: .layoutBar(section: .visible), ...)`
  - `projector.items(for: .search(section: .visible), ...)`

- `allItemsIncludingOffScreen`
  - `presentationState.searchIndex` (preferred)
  - or projector aggregate helper during transition

- `hasDisplayableItems`
  - `presentationState.hasDisplayableItems`
  - derived once, reused by IceBar/Search/Settings

Reasoning:

- Makes refactor work mechanical instead of interpretive
- Prevents "where should this logic live?" churn during implementation

## Refactor Plan for the Current Codebase (Incremental)

This section describes how to get from the current branch to the target design
without a risky rewrite.

### Phase 0: Characterization and Safety Rails (Before Refactor)

Goals:

- Freeze expected behavior before moving code around
- Add test seams where possible

Work:

1. Add debug logging tags/reasons for:
   - off-screen classification reason
   - temp suppression reason
   - rehide scheduling reason
2. Add pure unit-test target if feasible (even if project has no tests today)
3. Add unit tests for extracted logic candidates first:
   - notch overlap geometry
   - section classification from bounds
   - cache/projection ordering of off-screen items
4. Preserve and copy the manual test matrix from `research-codex.md`

Reasoning:

- Refactors fail when behavior is implicit and unmeasured

Tradeoff:

- Upfront work before feature-visible changes
- Necessary for a safe multi-phase refactor

### Phase 1: Extract Pure Classification Types (No Behavior Change)

Goals:

- Move geometry and classification out of `MenuBarItemManager`
- Keep existing `ItemCache` and temp logic intact

Work:

1. Introduce:
   - `NotchOcclusionHeuristics`
   - `OffScreenVisibilityClassifier`
   - `MenuBarSectionClassifier`
   - `MenuBarItemClassifier`
2. Replace inlined `CacheContext` methods with calls to these components
3. Add unit tests for classifiers

Expected outcome:

- Same runtime behavior, smaller `CacheContext`

### Phase 2: Introduce `ObservedMenuBarSnapshot` in Parallel (Shadow Mode)

Goals:

- Build normalized truth model without changing consumers yet

Work:

1. Implement `MenuBarSnapshotBuilder`
2. Build `ObservedMenuBarSnapshot` in parallel with current `ItemCache`
3. Add debug-only comparator:
   - compare legacy helper outputs against projections derived from snapshot
4. Log divergences with enough context to diagnose

Reasoning:

- Shadow mode de-risks the hardest conceptual shift (truth vs projection)

Tradeoff:

- Temporary duplicate computation
- Worth it for confidence

### Phase 3: Add `MenuBarPresentationProjector` + Legacy Adapter

Goals:

- Centralize consumer behavior while preserving current call sites

Work:

1. Implement `MenuBarPresentationProjector`
2. Implement `LegacyItemCacheAdapter` backed by snapshot + projector
3. Rewire `itemCache` publication to adapter-generated values
4. Validate no consumer behavior change in manual tests

Expected outcome:

- Off-screen behavior now unified in one projection layer
- Current UI/capture code still compiles with minimal changes

### Phase 4: Extract `MenuBarItemActionPerformer`

Goals:

- Remove low-level move/click/event code from manager

Work:

1. Move move/click/event helper methods and related state into performer
2. Preserve public `MenuBarItemManager` methods as thin delegates
3. Expose recent-move status hooks needed by refresh/image cache
4. Run manual tests focused on moving/clicking reliability

Expected outcome:

- `MenuBarItemManager` shrinks significantly
- No user-visible behavior changes

### Phase 5: Introduce `TemporaryExposureCoordinator` (Adapter Mode)

Goals:

- Replace multi-set temp state storage with a coordinator while preserving
  current external behavior

Work:

1. Introduce session models + reducer skeleton
2. Mirror current states into derived compatibility outputs:
   - `temporarilyShownItemTags`
3. Keep existing temp-show public methods, but route decisions through
   coordinator
4. Initially preserve current rehide timing values and behavior
5. Add focused tests for reducer transitions (pure)

Expected outcome:

- Explicit state model exists
- Most temp-state set algebra removed

### Phase 6: Migrate Temporary Show / Rehide to Planner + Scheduler

Goals:

- Complete the state machine refactor
- Remove ad hoc `Timer` + retry task split

Work:

1. Extract `TemporaryShowPlanner`
2. Upgrade return metadata to `ReturnPlacementPlan`
3. Introduce `TemporaryExposureScheduler`
4. Replace imperative rehide loops with coordinator worker + reducer events
5. Keep forced post-show refresh behavior via effect
6. Validate hidden-origin/visible-origin edge cases with manual matrix

Expected outcome:

- Temp-show behavior preserved, internals simplified and named

### Phase 7: Migrate Consumers to Projector/Presentation APIs (Delete Helpers)

Goals:

- Remove consumer reliance on legacy `itemCache` helper semantics

Work:

1. Update IceBar to use projector/presentation state directly
2. Update Search to use projector/presentation state directly
3. Update LayoutBar to use projector/presentation state directly
4. Update image capture target selection to projector
5. Keep compatibility adapter only for any remaining callers

Expected outcome:

- Consumer behavior is now centrally defined
- `managedItems` footgun disappears for migrated code

### Phase 8: Image Coverage API + Cleanup

Goals:

- Make partial capture semantics explicit and remove legacy ambiguity

Work:

1. Add `CaptureCoverage` and section coverage publication
2. Update callers to use coverage instead of `cacheFailed(for:)`
3. Keep temporary compatibility adapter if needed
4. Remove now-redundant helper methods and state

Expected outcome:

- Cleaner capture semantics aligned with branch behavior

### Phase 9: Final Cleanup and Simplification

Goals:

- Delete compatibility shims and dead code
- Lock in architecture

Work:

1. Remove legacy `ItemCache` helper methods no longer used
2. Replace `itemCache` with a clearly named presentation model if desired
3. Tighten access control (`private` / `internal`)
4. Update docs (`AGENTS.md` / architecture notes) with new concepts/gotchas
5. Run full manual validation matrix + lint/build

## Testing and Validation Strategy (Required for This Refactor)

The project currently relies on manual testing, but this refactor should add
tests where logic is now isolated.

### Unit Tests (New, High Value)

1. `OffScreenVisibilityClassifierTests`
   - notch overlap threshold edge cases
   - tolerance boundary cases
   - `isOnScreen == false` cases

2. `MenuBarSectionClassifierTests`
   - visible/hidden/alwaysHidden classification
   - missing always-hidden control item

3. `MenuBarPresentationProjectorTests`
   - IceBar hidden prepends visible off-screen items
   - LayoutBar visible includes visible off-screen items
   - Search lookup/projection consistency
   - temp suppression policies by surface

4. `TemporaryExposureReducerTests`
   - hidden-origin pushed off-screen queues immediate rehide
   - visible-origin off-screen becomes projectable again
   - rehide blocker transitions (interface/user input)
   - in-flight suppression remains until completion
   - duplicate session requests coalesce/update correctly

5. `ReturnPlacementPlanTests`
   - anchor selection order
   - fallback behavior when neighbors disappear

### Integration/Characterization Tests (If Feasible)

- Snapshot builder + projector parity tests using canned fixture snapshots
- Legacy adapter parity tests against current helper semantics

### Manual Test Matrix (Carry Over and Expand)

Carry over the matrix from `research-codex.md`, plus:

1. Rapid repeated temp-show on same item
2. Temp-show while Search panel is open
3. Temp-show while Layout settings are open
4. Screen configuration changes during active temp session
5. Permission edge case (screen recording unavailable) with placeholders/failure

### Automated Checks

- `swiftlint --strict`
- `xcodebuild -project Ice.xcodeproj -scheme Ice -configuration Debug`
- `xcodebuild -project Ice.xcodeproj -scheme Ice -configuration Release`

## Detailed Design Choices and Tradeoffs Considered

### Choice A: Keep Off-Screen Separate Storage vs Normalize Visibility

Option 1 (current branch style):

- Separate `offScreenStorage`
- Helper methods per consumer

Option 2 (chosen):

- All items in one normalized snapshot
- `visibility: .onScreen / .offScreen(reason)`
- Projector decides per-surface inclusion

Why choose Option 2:

- Better single source of truth
- Fewer helper-method conventions to remember
- Easier to reason about and extend

Main tradeoff:

- Requires a projector abstraction

### Choice B: Monolithic State Enum vs Orthogonal Substates

Option 1:

- One giant `TemporaryExposureState` enum

Option 2 (chosen):

- `SessionPhase`
- `ObservedTemporaryVisibility`
- `InterfacePresentationState`
- `RehideState`
- Reducer combines them

Why choose Option 2:

- Explicit without state explosion
- Easier to test partial transitions
- Easier to extend with new blockers/reasons

Main tradeoff:

- Reducer logic slightly more complex than a single switch

### Choice C: Keep Temp Logic Inside Manager vs Dedicated Coordinator

Option 1:

- Continue improving `MenuBarItemManager`

Option 2 (chosen):

- `TemporaryExposureCoordinator`

Why choose Option 2:

- Temp-show/rehide is now a subsystem, not a helper
- Branch history shows repeated fixes in this area
- Dedicated coordinator enables a reducer and scheduler cleanly

Main tradeoff:

- More files/types
- Big win in maintainability

### Choice D: Generic Query Engine vs Surface-Specific Projector API

Option 1:

- Highly generic filters/selectors on snapshot

Option 2 (chosen):

- Explicit `MenuBarPresentationSurface` enum

Why choose Option 2:

- Easier to audit behavior
- Prevents ambiguous consumer calls
- Encodes policy in names instead of conventions

Main tradeoff:

- Adding a new surface requires updating the enum and projector logic
- That is desirable because it forces explicit policy decisions

### Choice E: Keep `Timer` + Tasks vs Unified Task Scheduler

Option 1:

- Keep current mixed scheduling approach

Option 2 (chosen):

- Unified `Task`-based scheduler with injected clock

Why choose Option 2:

- Single cancellation model
- Easier testing
- Fewer moving parts (`Timer`, retry task, refresh task split can be unified by
  subsystem)

Main tradeoff:

- Requires careful main-actor testing

## Proposed File/Type Layout (Target State)

Illustrative (not mandatory exact names):

- `Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift`
  - thin facade + setup + published state

- `Ice/MenuBar/MenuBarItems/Snapshot/MenuBarSnapshotBuilder.swift`
- `Ice/MenuBar/MenuBarItems/Snapshot/MenuBarItemClassifier.swift`
- `Ice/MenuBar/MenuBarItems/Snapshot/MenuBarSectionClassifier.swift`
- `Ice/MenuBar/MenuBarItems/Snapshot/OffScreenVisibilityClassifier.swift`
- `Ice/MenuBar/MenuBarItems/Snapshot/NotchOcclusionHeuristics.swift`
- `Ice/MenuBar/MenuBarItems/Snapshot/ObservedMenuBarSnapshot.swift`

- `Ice/MenuBar/MenuBarItems/Presentation/MenuBarPresentationProjector.swift`
- `Ice/MenuBar/MenuBarItems/Presentation/MenuBarPresentationSurface.swift`
- `Ice/MenuBar/MenuBarItems/Presentation/LegacyItemCacheAdapter.swift`

- `Ice/MenuBar/MenuBarItems/TemporaryExposure/TemporaryExposureCoordinator.swift`
- `Ice/MenuBar/MenuBarItems/TemporaryExposure/TemporaryExposureReducer.swift`
- `Ice/MenuBar/MenuBarItems/TemporaryExposure/TemporaryExposureSession.swift`
- `Ice/MenuBar/MenuBarItems/TemporaryExposure/TemporaryExposureScheduler.swift`
- `Ice/MenuBar/MenuBarItems/TemporaryExposure/TemporaryShowPlanner.swift`
- `Ice/MenuBar/MenuBarItems/TemporaryExposure/ReturnPlacementPlan.swift`

- `Ice/MenuBar/MenuBarItems/Actions/MenuBarItemActionPerformer.swift`

- `Ice/MenuBar/MenuBarItems/MenuBarItemImageCache.swift`
  - retained, but simplified to projector-driven target selection + coverage

Reasoning:

- Group by responsibility, not by "everything in manager"
- Matches existing manager-centric architecture while reducing file bloat

## Migration Risks and Mitigations

### Risk 1: Behavior drift in consumer projections

Mitigation:

- Shadow-mode projector parity checks before switching callers
- Surface-specific projector unit tests
- Manual tests for IceBar/Search/Layout consistency

### Risk 2: Temp-show regressions during state machine migration

Mitigation:

- Introduce reducer in adapter mode first
- Keep current timing constants initially
- Add reducer tests from branch-specific edge cases
- Preserve logging visibility during migration

### Risk 3: Hidden performance regressions from extra abstractions

Mitigation:

- Keep snapshot/projector value types lightweight
- Profile rapid temp-show sequences and cache refresh frequency
- Coalesce refreshes/scheduler timers

### Risk 4: Team confusion during transition (old + new models coexisting)

Mitigation:

- Temporary naming clarity:
  - `ObservedMenuBarSnapshot` (truth)
  - `LegacyItemCacheAdapter` (compat shim)
  - `PresentationProjector` (surface behavior)
- Document lifecycle in `AGENTS.md` after architecture lands

## What "Done" Looks Like

The refactor is complete when:

1. `MenuBarItemManager` is mostly orchestration and setup, not business logic
2. Off-screen behavior is defined in one projector, not scattered helper usage
3. Temporary-show lifecycle is represented by explicit session states + reducer
4. `temporarilyShownItemTags` is derived compatibility state (or retired)
5. Image capture target selection uses the same projection logic as UI
6. Branch manual edge cases still pass
7. Lint/build pass cleanly

## Recommended Implementation Order (Pragmatic)

If doing this in real code now, this is the order with the best risk/reward:

1. Extract classifiers (low risk, high clarity)
2. Add normalized snapshot in shadow mode
3. Add projector + legacy adapter
4. Extract action performer
5. Introduce temp coordinator/reducer in adapter mode
6. Migrate temp scheduler/planner/return plan
7. Migrate UI/capture consumers to projector APIs
8. Add capture coverage semantics
9. Remove compatibility shims

This sequence keeps the app functional at each step and minimizes the chance of
breaking the most fragile runtime behavior (move/click/temp rehide) while the
architecture is still in flux.

## Detailed TODO Checklist (Execution Backlog)

This section converts the phased refactor into an implementation checklist.
It is intentionally detailed and ordered for execution, but does not require a
single flag-day rewrite.

Status convention:

- `[ ]` not started
- `[~]` in progress
- `[x]` done

### Cross-Phase Rules (Apply Throughout)

- [ ] Do not change user-facing semantics unless a task explicitly calls for it
- [ ] Keep `MenuBarItemManager` public API behavior stable until compatibility
  shims are in place
- [ ] Preserve branch-critical behaviors listed in "Non-Negotiable Behavioral
  Requirements"
- [ ] Keep logging quality high while moving code (avoid removing useful logs
  before replacement logs exist)
- [ ] Run `swiftlint --strict` after each phase-level mergeable milestone
- [ ] Run targeted manual tests for changed behavior before moving to next phase
- [ ] Update `AGENTS.md` discoveries if refactor uncovers new non-obvious
  constraints/gotchas

### Phase 0 TODO: Characterization and Safety Rails

Goal: lock in current behavior and create safe test seams before structural
changes.

- [x] Create a refactor tracking checklist/issues list (phase-by-phase)
- [x] Copy/refine manual test matrix from `docs/agents/research.md` into a
  working QA checklist for refactor validation
- [x] Identify branch-critical behaviors to log/assert during migration:
  - off-screen classification reason
  - temp suppression reason
  - rehide scheduling reason
  - rehide success/failure + correction reason
- [x] Add/standardize debug log categories or message prefixes for:
  - snapshot refresh
  - classification
  - temporary exposure reducer/coordinator
  - rehide worker
  - projector
- [x] Add a unit test target for pure logic (if none exists and project setup
  allows)
- [x] Add test support fixtures/helpers for synthetic menu bar bounds and notch
  geometry
- [x] Add baseline unit tests for extracted-soon logic candidates (even if
  implemented inline temporarily):
  - notch overlap threshold behavior
  - section classification from bounds
  - off-screen-aware ordering/projection expectations
- [x] Add a short "refactor validation protocol" note in `docs/agents/plan.md`
  or a sibling doc (how to run manual matrix + what to compare)
- [x] Confirm baseline branch passes:
  - `swiftlint --strict`
  - debug build
  - release build (if practical before starting)

Baseline status recorded (2026-02-23):
- `swiftlint --strict` passed
- `xcodebuild -project Ice.xcodeproj -scheme Ice -configuration Debug` passed
- `xcodebuild -project Ice.xcodeproj -scheme Ice -configuration Release` passed
  (with pre-existing `ScreenCapture` deprecation warnings)
- `Tools/RefactorLogicTests` SwiftPM harness added for pure logic tests
- `swift test` in `Tools/RefactorLogicTests` passed (11 tests)

Exit criteria:

- [x] Manual matrix is documented and runnable
- [x] At least minimal unit-test scaffolding exists for pure logic
- [x] Baseline lint/build status recorded

### Phase 1 TODO: Extract Pure Classification Types (No Behavior Change)

Goal: isolate section/off-screen classification from `MenuBarItemManager`
without changing behavior.

- [x] Create `Snapshot` folder/module files for classification types:
  - `NotchOcclusionHeuristics`
  - `MenuBarSectionClassifier`
  - `OffScreenVisibilityClassifier`
  - `MenuBarItemClassifier`
- [x] Port current notch overlap math into `OffScreenVisibilityClassifier`
  exactly (same thresholds and tolerance)
- [x] Preserve the branch's current notch heuristics defaults (`6`, `8`, `0.55`)
- [x] Model off-screen reasons (`systemReportedNotOnScreen`, `notchOccluded`)
  even if legacy cache still stores off-screen separately
- [x] Replace `CacheContext` inline methods with classifier calls:
  - section finding
  - off-screen determination
  - notch overlap helper checks used for logs/diagnostics
- [x] Keep existing `ItemCache` storage and APIs unchanged in this phase
- [x] Add unit tests for classifiers:
  - visible/hidden/alwaysHidden boundaries
  - missing `alwaysHidden` control item cases
  - notch overlap below/at/above thresholds
  - center-under-notch requirement
  - `isOnScreen == false` always off-screen
- [x] Add regression tests covering "near notch but should remain on-screen"
  false-positive scenarios
- [ ] Validate no behavior drift via manual checks:
  - off-screen item surfaces in IceBar
  - visible item near notch not duplicated

Exit criteria:

- [x] `MenuBarItemManager` no longer owns raw notch geometry math/classification
- [x] Classifier tests pass and match existing behavior
- [ ] Manual behavior unchanged

### Phase 2 TODO: Introduce `ObservedMenuBarSnapshot` in Parallel (Shadow Mode)

Goal: build a normalized truth model while legacy `ItemCache` remains the live
source for consumers.

- [x] Add snapshot model types:
  - `ObservedMenuBarSnapshot`
  - `MenuBarScreenContext`
  - `MenuBarControlItems`
  - `ObservedMenuBarItem`
  - `MenuBarItemVisibility`
  - `OffScreenReason`
  - `SnapshotDiagnostics` (+ support types)
- [x] Implement `MenuBarSnapshotBuilder` to:
  - fetch raw items
  - extract control items
  - collect screen context (active display, notch frame, app menu frame)
  - classify items using Phase 1 classifiers
  - capture fingerprint/window ID ordering
  - collect diagnostics for dropped/unclassifiable items
- [x] Decide and document snapshot ordering guarantees (global and per-section)
- [x] Publish `observedSnapshot` from `MenuBarItemManager` in parallel with
  existing `itemCache`
- [x] Add debug-only parity comparator utility:
  - compare legacy visible ordering vs snapshot-derived visible/on-screen + off
    screen splits
  - compare hidden and alwaysHidden membership
  - compare displayability semantics
- [x] Log parity mismatches with enough detail to debug (tags, sections,
  off-screen reasons, ordering deltas)
- [x] Keep parity comparator non-fatal initially
- [x] Add characterization tests for snapshot builder using synthetic fixtures
  (if builder can be fed fixture inputs)
- [ ] Validate shadow snapshot on manual scenarios:
  - notch overflow
  - app-menu overflow
  - overflow-only hidden rendering scenario

Snapshot ordering guarantees (implemented 2026-02-23):

- `rawWindowIDOrdering` preserves the raw fetch ordering used by legacy cache
  skip/parity checks (`currentItemWindowIDs` when supplied, otherwise fetched
  items reversed to match legacy behavior).
- `ObservedMenuBarSnapshot.items` preserves relative source order of
  non-control items after filtering/dropping/unclassifiable removals.
- Section projections (`visibleOnScreenItems`, `visibleOffScreenItems`,
  `items(in:)`) preserve stable relative order by filtering `items` only.
- `fingerprintOrdering` is a 1:1 ordered projection of `items` and is intended
  for parity/debug tooling rather than display.

Exit criteria:

- [x] Snapshot builds in parallel without changing UI behavior
- [ ] Parity comparator shows no unexpected mismatches in core scenarios
- [x] Snapshot models are stable enough for projector work

### Phase 3 TODO: Add `MenuBarPresentationProjector` + Legacy Adapter

Goal: centralize surface-specific behavior while preserving existing consumers.

- [x] Add `MenuBarPresentationSurface` enum
- [x] Add `MenuBarPresentationProjector`
- [x] Implement explicit surface policies for:
  - IceBar (visible / hidden / alwaysHidden)
  - LayoutBar (visible / hidden / alwaysHidden)
  - Search (visible / hidden / alwaysHidden)
  - ImageCapture (visible / hidden / alwaysHidden)
- [x] Encode visible off-screen inclusion rules explicitly (prepend behavior
  where applicable)
- [x] Encode temporary suppression hook points (even if source still comes from
  legacy `temporarilyShownItemTags` initially)
- [x] Add projector unit tests:
  - hidden IceBar prepends visible off-screen items
  - visible LayoutBar includes visible off-screen items
  - search visible includes visible off-screen items
  - hidden/alwaysHidden sections exclude visible off-screen unless intended
  - stable ordering expectations
- [x] Add `LegacyItemCacheAdapter` backed by snapshot + projector
- [x] Rewire `MenuBarItemManager.itemCache` publication to use adapter output
  while preserving current `ItemCache` API shape for callers
- [x] Verify parity between legacy helper outputs and adapter/projector outputs
  via debug comparator
- [ ] Validate consumer behavior manually (no caller changes yet):
  - IceBar hidden section
  - Layout settings visible section
  - Search listing and selection
  - settings loading state

Exit criteria:

- [x] Surface behavior is defined centrally in projector
- [x] Existing consumers still work through compatibility adapter
- [ ] No user-visible regression in off-screen handling

### Phase 4 TODO: Extract `MenuBarItemActionPerformer`

Goal: move low-level move/click/event side effects out of `MenuBarItemManager`
with no behavior change.

- [x] Create `Actions/MenuBarItemActionPerformer.swift`
- [x] Move event helper methods into performer:
  - event source creation/cache
  - barrier/scromble posting
  - event sleep helpers (if tied to action execution)
  - click event synthesis helpers
- [x] Move move/click implementations into performer while preserving retry
  behavior and logging semantics
- [x] Move move timeout cache / adaptation state into performer
- [x] Move `lastMoveOperationTimestamp` ownership into performer
- [x] Expose performer status hooks:
  - `lastMoveOccurred(within:)`
  - `lastMoveOperationTimestamp` (read-only)
- [x] Update `MenuBarItemManager` public methods to delegate to performer
- [x] Preserve `@MainActor`/threading assumptions and event semaphore behavior
- [ ] Add performer-focused tests where feasible (pure pieces only)
- [ ] Run manual interaction tests:
  - click left/right from IceBar
  - layout drag/move behavior
  - temporary show click path
  - non-movable item error path (if easy to reproduce)

Exit criteria:

- [x] `MenuBarItemManager` no longer contains low-level event pipeline details
- [ ] Move/click behavior unchanged in manual validation
- [x] Refresh/image-cache recent-move checks work via performer hooks

### Phase 5 TODO: Introduce `TemporaryExposureCoordinator` (Adapter Mode)

Goal: replace temp-show set bookkeeping with an explicit coordinator/reducer
while preserving current semantics and public API.

- [x] Create `TemporaryExposure` folder and base types:
  - `TemporaryExposureSession`
  - `TemporaryExposureCoordinatorState`
  - `RehideWorkerState`
  - enums for `SessionPhase`, `ObservedTemporaryVisibility`,
    `InterfacePresentationState`, `RehideState`, `RehidePriority`,
    `RehideBlocker`
- [x] Define `TemporaryExposureEvent` and `TemporaryExposureEffect`
- [x] Implement `TemporaryExposureReducer` skeleton with no-op/limited effects
  to establish event loop pattern
- [x] Implement `TemporaryExposureCoordinator.send(_:)` store loop:
  - reducer
  - state replace
  - publish derived compatibility state
  - effect execution callback path
- [x] Implement derived compatibility publication for
  `temporarilyShownItemTags` from session state (do not store as source of truth)
- [x] Introduce `TemporaryExposureSuppressionPolicy` and derive suppression sets
  (initially only for compatibility publishing)
- [x] Mirror existing temp context data into session model:
  - tag
  - origin section
  - return destination (legacy)
  - shown interface window
  - attempts/retry info
- [x] Keep existing timer/rehide imperative path temporarily if needed, but route
  state transitions through coordinator events first
- [x] Add reducer unit tests for core branch semantics:
  - hidden-origin off-screen -> immediate rehide queued + suppressed
  - visible-origin no longer visible -> projectable again
  - in-flight rehide stays suppressed
  - explicit remove cancels future rehide
  - duplicate show requests coalesce or replace cleanly
- [x] Add debug assertions for state invariants (from plan)

Exit criteria:

- [x] Temp session state is explicit and reducer-driven
- [x] `temporarilyShownItemTags` is derived compatibility state
- [x] Core reducer tests cover branch-critical transitions

### Phase 6 TODO: Migrate Temporary Show / Rehide to Planner + Scheduler

Goal: complete temp-show subsystem refactor with explicit planning, scheduling,
worker execution, and return verification.

- [x] Implement `TemporaryShowPlanner`:
  - boundary calculator (app menu frame + notch + fallback)
  - anchor selector (sorted candidates + projected fit)
  - plan output type (`TemporaryShowPlan`)
- [x] Replace `temporaryShowLeftBoundary` / `temporaryShowTargetItem` usage with
  planner
- [x] Define `ReturnPlacementPlan` and related types:
  - primary/secondary anchors
  - section fallback anchor
  - origin neighborhood metadata
- [x] Capture `ReturnPlacementPlan` at show time (instead of only a single
  legacy `returnDestination`)
- [x] Implement `ReturnPlacementVerifier` and explicit
  `ReturnVerificationResult`
- [x] Implement `TemporaryExposureScheduler`:
  - coalesced timer scheduling
  - retry scheduling
  - serialized rehide worker scheduling
  - cancellation-safe cleanup
- [x] Replace `rehideTimer`, immediate retry task, and ad hoc in-flight guards
  with coordinator + scheduler + worker state
- [x] Route forced post-show visibility refresh through reducer effect
  (`requestForcedSnapshotRefresh`)
- [x] Preserve existing default timing values initially:
  - temp show interval
  - retry delays
  - post-show forced refresh delay
- [x] Add worker/coordinator integration tests where feasible (or heavy
  reducer-level tests + manual validation)
- [ ] Run focused manual regression matrix for temp-show edge cases:
  - hidden-origin pushed off-screen
  - visible-origin transitions off-screen
  - duplicate suppression during rehide
  - multiple rapid temp-show operations
  - stale anchors requiring section correction

Exit criteria:

- [x] Temp-show/rehide scheduling and transitions no longer rely on legacy set
  bookkeeping
- [x] Planner and verifier own placement logic
- [ ] Branch-critical temp-show regressions remain fixed

### Phase 7 TODO: Migrate Consumers to Projector/Presentation APIs

Goal: stop using legacy `itemCache` helper semantics directly in UI/capture
consumers.

- [x] Decide whether to publish `MenuBarPresentationState` aggregate in manager
  (recommended) or have consumers call projector directly
- [x] Implement `MenuBarPresentationState` derivation (if chosen):
  - `hasDisplayableItems`
  - surface lists by section
  - search index by tag
- [x] Migrate IceBar to presentation API:
  - hidden section item source
  - visible/alwaysHidden sources
  - temporary suppression behavior via projector/overlay
  - loading state gating via presentation state
- [x] Migrate LayoutBar to presentation API:
  - visible section includes visible off-screen items
  - other sections remain direct/projected as intended
- [x] Migrate Search to presentation API:
  - `hasItems`
  - section listings
  - tag lookup (`searchIndexByTag` or projector aggregate)
- [x] Migrate settings pane gating (`hasDisplayableItems`) to presentation API
- [x] Migrate image capture target selection to projector (if not already moved
  in Phase 8)
- [x] Add/update tests for presentation-state derivation consistency across
  surfaces
- [x] Remove direct UI reliance on legacy off-screen helper methods where
  migrated
- [ ] Run manual consistency checks across IceBar/Search/Layout/settings on same
  snapshot scenarios

Exit criteria:

- [x] Consumer behavior comes from projector/presentation state
- [x] Legacy `itemCache` helper semantics are no longer primary for UI
- [ ] Off-screen and suppression behavior remains consistent across surfaces

### Phase 8 TODO: Image Coverage API + Capture Cleanup

Goal: make partial-capture semantics explicit and align capture target selection
with projector behavior.

- [x] Add `CaptureCoverage` model and per-section coverage tracking/publication
- [x] Keep `cacheFailed(for:)` compatibility adapter during transition
- [x] Update `MenuBarItemImageCache` to compute coverage from:
  - expected projected items per surface/section
  - successfully captured image tags
- [x] Move capture target selection to projector for all sections
- [x] Ensure hidden-section capture explicitly follows hidden IceBar projection
  semantics (including visible off-screen items)
- [x] Preserve composite -> individual capture fallback behavior
- [x] Preserve "recent move => individual capture" behavior via performer hook
- [x] Update consumers to use coverage semantics (when ready):
  - IceBar failure/placeholder decisions
  - LayoutBar failure/placeholder decisions
  - settings loading/failure messaging if applicable
- [x] Add capture coverage tests:
  - none expected
  - complete
  - partial
  - failed all
- [ ] Run manual tests for partial capture + placeholder actionability

Exit criteria:

- [x] Capture target selection is projector-driven
- [x] Partial vs full failure semantics are explicit in API
- [ ] Placeholders still keep items visible/actionable

### Phase 9 TODO: Final Cleanup and Simplification

Goal: remove compatibility shims and lock in the final architecture.

- [x] Audit all call sites still reading legacy `itemCache` helper semantics
- [x] Remove legacy `ItemCache` helper APIs that duplicate projector semantics:
  - `visibleItemsIncludingOffScreen()`
  - `hiddenItemsIncludingOffScreen()`
  - `allItemsIncludingOffScreen`
  - `hasDisplayableItems`
  - any other transitional adapters no longer needed
- [x] Decide final fate of `itemCache`:
  - retain as compatibility wrapper
  - or replace with clearly named presentation/snapshot state
- [x] Remove legacy temporary-show storage/set fields from `MenuBarItemManager`
- [x] Remove shadow-mode parity comparator and debug scaffolding no longer needed
- [x] Tighten access control and prune dead code/types
- [x] Consolidate logging names/messages after refactor stabilization
- [x] Update `docs/agents/ARCHITECTURE.md` with:
  - snapshot/projector model
  - temp coordinator + reducer architecture
  - migration-era gotchas that remain relevant
- [x] Update `AGENTS.md` discoveries for any new non-obvious constraints found
- [ ] Final validation pass:
  - `swiftlint --strict`
  - debug build
  - release build
  - full manual matrix

Exit criteria:

- [x] Compatibility shims removed or intentionally retained with documentation
- [x] `MenuBarItemManager` is primarily orchestration
- [x] Architecture docs reflect final design
- [ ] Refactor acceptance criteria ("What Done Looks Like") all satisfied

### Optional Stretch TODOs (Post-Refactor, Not Required for Completion)

- [ ] Add debug UI/overlay for classifying off-screen reasons per item
- [ ] Add telemetry/debug counters for temp-show state transitions (debug builds)
- [ ] Explore stronger return ordering restoration (not just section correction)
- [ ] Explore per-display notch heuristic tuning or adaptive calibration
- [ ] Add snapshot fixture corpus from real-world configurations (notched,
  non-notched, app-menu overflow-heavy)
