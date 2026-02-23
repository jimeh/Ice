# Research: `show-notch-hidden-items-in-ice-bar` Branch

Deep analysis of changes since `macos-26` base branch.

## Overview

This branch makes previously inaccessible menu bar items — those hidden by
the notch or pushed off-screen by app menu overflow — visible and
interactable through IceBar, Search, and the Layout Settings pane.

**Scope:** 8 commits, 7 files changed, ~903 insertions / ~102 deletions.
The bulk of the work is in `MenuBarItemManager.swift` (+763/-60 lines,
growing from 1839 to 2542 lines).

---

## Problem Statement

On notched MacBooks (and even non-notched displays with many menu bar items),
macOS silently hides items that don't fit. These items still exist as windows
but are marked off-screen or positioned behind the notch. Ice's original
design assumed every item lives in one of three sections (visible, hidden,
always-hidden) and is on-screen. Items that macOS hid simply vanished from
Ice entirely — users couldn't see, click, or manage them.

---

## Change Categories

### Category 1: Off-Screen Item Detection & Storage

**Commits:** 6f999a9, 87e3034, 1de7c98

The foundational work. Adds the concept of "off-screen items" to the
`ItemCache` data model and the `CacheContext` classification logic.

**What changed:**

- `ItemCache` gains `offScreenStorage: [MenuBarItem]` as a separate store
  for items macOS has hidden. This is parallel to the section-keyed
  `storage` dictionary.
- `CacheContext.findSection()` now returns a tuple
  `(section: MenuBarSection.Name, isOffScreen: Bool)?` instead of just
  the section name, so callers can distinguish between a visible-section
  item that's on-screen vs. one that's been pushed off.
- `CacheContext.isOffScreen()` combines two signals:
  1. `!item.isOnScreen` — macOS's own flag (works for both notch and app
     menu overflow)
  2. `overlapsNotchHorizontally()` — bounds-based check as a secondary
     signal for notch occlusion
- Off-screen items are routed to `offScreenStorage` via
  `cache.addOffScreenItem()` instead of being appended to a section.

**Evolution across commits:**

- Commit 1 (6f999a9) introduced this as "notch-hidden" items with a
  `maxX <= notch.maxX` check. Too narrow — missed app menu overflow.
- Commit 2 (87e3034) renamed to "off-screen" and broadened the check to
  prioritize `!item.isOnScreen` before the notch bounds check.
- Commit 3 (1de7c98) cleaned up naming (`notchHiddenItems` ->
  `offScreenItems`) and treated off-screen items as first-class content
  for display purposes.

**Evaluation:**

| Criterion       | Assessment |
|-----------------|------------|
| Relevance       | Core to the feature; directly addresses the problem statement |
| Correctness     | Two-signal approach (macOS flag + bounds check) is defensive and handles both notch and overflow cases |
| Complexity      | Moderate — the tuple return from `findSection` is a clean pattern, offScreenStorage is a simple parallel array |
| Maintainability | Good — separated storage makes it clear which items are off-screen vs. in-section |

**Concern:** Off-screen items from the *visible* section are surfaced in
IceBar's *hidden* section view via `hiddenItemsIncludingOffScreen()`. This
is a UX-level design choice (users expect them in the hidden section's
IceBar), but the naming could confuse future maintainers since the items
don't actually belong to the hidden section in the data model. Worth a code
comment explaining the reasoning.

---

### Category 2: Consumer Unification

**Commits:** e18de23, f5b00ff

Makes all consumers of `ItemCache` (IceBar, LayoutBar, Search, image cache)
consistently handle off-screen items.

**What changed:**

- `ItemCache` gains several convenience methods:
  - `hasDisplayableItems` — checks `!managedItems.isEmpty || !offScreenItems.isEmpty`
  - `allItemsIncludingOffScreen` — union across all sections + off-screen
  - `visibleItemsIncludingOffScreen()` — off-screen items prepended to visible section
  - `hiddenItemsIncludingOffScreen()` — off-screen items prepended to hidden section
- `CacheAddress` enum replaces the previous `(section, index)` tuple to
  support addressing into either section storage or off-screen storage.
  `insert(_:at:)` and `address(for:)` updated accordingly.
- `MenuBarItemImageCache`:
  - `cachedItemsForCapture(in:from:)` helper routes hidden-section
    captures through `hiddenItemsIncludingOffScreen()`.
  - `cacheFailed(for:)` updated for partial capture tolerance — returns
    `false` when at least one item image is available, even if some are
    missing.
- IceBar:
  - `items` computed property uses `hiddenItemsIncludingOffScreen()` for
    the hidden section.
  - Filters out `temporarilyShownItemTags` to prevent duplicate
    rendering.
  - `hasCachedItems` uses `hasDisplayableItems`.
- LayoutBar:
  - Visible section shows `visibleItemsIncludingOffScreen()`.
- Search:
  - Visible section uses `visibleItemsIncludingOffScreen()`.
  - Item lookup uses `allItemsIncludingOffScreen`.
- LayoutBarItemView:
  - Placeholder rendering for items with missing cached images (rounded
    rectangle with quaternary fill).
- IceBarItemView:
  - Placeholder rendering for items with missing cached images.

**Evaluation:**

| Criterion       | Assessment |
|-----------------|------------|
| Relevance       | Essential — without this, off-screen items would be invisible in most of the app |
| Correctness     | Good — every consumer now has a consistent view of items |
| Complexity      | Low — helper methods hide the dual-storage complexity from consumers |
| Maintainability | Good — the helper method pattern (e.g., `hiddenItemsIncludingOffScreen()`) is easy to grep for and understand |

**Concern:** `hiddenItemsIncludingOffScreen()` prepends off-screen items
*and* is used for the hidden section specifically. If a consumer needed
off-screen items for a different section, they'd need a new helper. The
current design works because only the hidden section in IceBar should show
off-screen items, but the API doesn't enforce that — it's a convention.

**Placeholder rendering** is a good defensive addition. Without it, items
with failed captures would silently disappear from IceBar/LayoutBar. The
placeholders use the item's `bounds` for sizing, which may be stale for
off-screen items, but is the best available data.

---

### Category 3: Temporary-Show Origin Tracking & Immediate Rehide

**Commits:** f95198f, 536e9f3

Adds the concept of an item's "origin section" to the temporary-show
system, enabling different behavior for hidden-origin vs. visible-origin
items when they get pushed off-screen during temporary display.

**What changed:**

- `TemporarilyShownItemContext` gains `originSection: MenuBarSection.Name`
  tracking where the item came from before being temporarily shown.
- New state tracking properties:
  - `activeTemporarilyShownTags: Set<MenuBarItemTag>` — items currently
    suppressed from IceBar
  - `immediateRehideTags: Set<MenuBarItemTag>` — items queued for
    immediate rehide
  - `rehideInFlightTags: Set<MenuBarItemTag>` — items currently being
    moved back
  - `isRehidingTemporarilyShownItems: Bool` — serialization guard
  - `immediateRehideRetryTask: Task<Void, Never>?` — retry scheduling
- `temporarilyShownItemTags` is now `@Published` and computed as the union
  of `activeTemporarilyShownTags` and `rehideInFlightTags`, synchronized
  via `syncTemporarilyShownItemTags()`.
- `temporaryOriginSection(for:)` determines origin by checking which
  section the item's tag lives in within the current cache.
- Cache logic in `uncheckedCacheItems` splits handling by origin:
  - **Hidden/always-hidden origin:** If the item is actively visible in
    the menu bar, keep it in its temporary position. If it's been pushed
    off-screen, queue immediate rehide and suppress from IceBar.
  - **Visible origin:** If actively visible, keep in temporary position.
    If confirmed not visible, fall back to normal cache classification
    (appear as off-screen in IceBar). If visibility is unknown, stay
    suppressed (conservative approach to avoid duplicate rendering).
- `rehideTemporarilyShownItems(matching:retryInterval:)` is the new
  parametric version supporting targeted rehide of specific tags with
  configurable retry intervals.
- `scheduleImmediateRehideIfNeeded(after:)` manages the retry task
  lifecycle.

**Evaluation:**

| Criterion       | Assessment |
|-----------------|------------|
| Relevance       | Critical — without origin tracking, hidden items pushed off-screen would vanish from both menu bar and IceBar |
| Correctness     | The split handling is logically sound: hidden-origin items should return home, visible-origin items should become accessible |
| Complexity      | **High** — 5 new state sets/flags, multiple interleaving state machines, retry scheduling |
| Maintainability | **Moderate concern** — the state interactions between `activeTemporarilyShownTags`, `immediateRehideTags`, `rehideInFlightTags`, `temporarilyShownItemContexts`, and `isRehidingTemporarilyShownItems` form a complex state machine that's distributed across multiple methods |

**Concerns:**

1. **State explosion:** Five interrelated state containers for temporary
   items is a lot. The `syncTemporarilyShownItemTags()` method and its
   `didSet` triggers on three properties help, but reasoning about the
   full state space is non-trivial. A state machine enum might be clearer
   (e.g., `.active`, `.queuedForRehide`, `.rehideInFlight`, `.rehidden`).

2. **Race conditions:** The `isRehidingTemporarilyShownItems` guard
   prevents concurrent rehide operations, which is good. But the
   immediate rehide scheduling via `Task` has a timing dependency — if
   `scheduleImmediateRehideIfNeeded()` runs while a rehide is in
   progress, it's silently dropped. The deferred call at the end of
   rehide picks it back up, but the flow is subtle.

3. **Retry behavior:** Failed immediate rehides retry after
   `retryInterval` (default 1s), and failed regular rehides retry after
   `retryInterval` (default 3s). This is reasonable but the retry counts
   (max 3 per context) and intervals are hardcoded. If macOS is slow to
   respond, these could all fail and the item might end up permanently
   misplaced until the next regular rehide cycle.

---

### Category 4: Notch Detection Refinement

**Commits:** 536e9f3, fb084aa

Progressively tightens the notch overlap detection to avoid false positives
that would misclassify items near (but not behind) the notch.

**Evolution:**

1. **6f999a9** (initial): `itemBounds.maxX <= frameOfNotch.maxX` — too
   aggressive, catches items merely to the left of the notch.
2. **536e9f3**: `itemBounds.intersects(frameOfNotch)` — better, but
   `CGRect.intersects` triggers on any pixel overlap including edges.
3. **fb084aa** (final): Multi-criteria check:
   - Expands notch frame by 6pt tolerance on each side
   - Requires `overlapWidth >= max(8pt, 55% of item width)`
   - Requires item center to be behind the notch
   - All criteria must pass

**Current implementation:**

```swift
// CacheContext constants
private static let notchHorizontalTolerance: CGFloat = 6
private static let notchMinimumOverlapWidth: CGFloat = 8
private static let notchMinimumOverlapFraction: CGFloat = 0.55

func overlapsNotchHorizontally(itemBounds: CGRect) -> Bool {
    guard let notchRange = notchHorizontalRangeWithTolerance() else {
        return false
    }
    let overlapWidth = notchOverlapWidth(itemBounds: itemBounds)
    guard overlapWidth > 0 else { return false }
    let requiredOverlap = max(
        Self.notchMinimumOverlapWidth,
        itemBounds.width * Self.notchMinimumOverlapFraction
    )
    let isItemCenterBehindNotch = itemBounds.midX > notchRange.lowerBound &&
        itemBounds.midX < notchRange.upperBound
    return overlapWidth >= requiredOverlap && isItemCenterBehindNotch
}
```

**Evaluation:**

| Criterion       | Assessment |
|-----------------|------------|
| Relevance       | Essential — false positives cause items to appear in both menu bar and IceBar simultaneously |
| Correctness     | The multi-criteria approach is solid; center-behind-notch + minimum overlap is a reliable heuristic |
| Complexity      | Moderate — well-encapsulated in helper methods |
| Maintainability | Good — constants are named and documented, logic is well-factored |

**Concern:** The tolerance values (6pt, 8pt, 55%) are empirically tuned
magic numbers. They work for current MacBook notch dimensions but could
break if Apple changes the notch geometry (which they've done before with
the transition from larger to smaller notch, and then to no notch). The
values should ideally be documented with the hardware context they were
tuned against.

---

### Category 5: Temporary-Show Placement Stabilization

**Commit:** fb084aa

Replaces heuristic temporary-show placement with deterministic planning
and adds post-rehide correction.

**What changed:**

- `temporaryShowLeftBoundary(for:)` computes the safe left boundary:
  - Application menu frame's `maxX` (with 200pt fallback)
  - Notch frame's `maxX + 30pt` if on a notched display
  - Plus 8pt padding
- `temporaryShowTargetItem(for:in:on:)` finds the leftmost item in the
  visible section whose `minX - itemWidth >= leftBoundary`. This ensures
  the temporarily shown item won't be placed behind the notch or app menu.
- `scheduleTemporaryVisibilityRefresh()` triggers a forced cache refresh
  200ms after a temporary-show move, coalesced via task cancellation. This
  re-evaluates notch occlusion after the item has settled.
- `ensureItemInOriginSection(_:originSection:)` runs after each rehide
  move to verify the item ended up in the correct section. If not, it uses
  `fallbackDestination(for:in:)` (which anchors off control items) to
  correct the placement.
- `section(of:in:)` helper determines an item's current section by
  comparing its bounds against control item bounds.

**Evaluation:**

| Criterion       | Assessment |
|-----------------|------------|
| Relevance       | Directly addresses instability from rapid temporary-show sequences |
| Correctness     | The deterministic planning approach is much more reliable than the prior heuristic |
| Complexity      | Moderate — the post-rehide correction adds another layer but is well-isolated |
| Maintainability | Good — each piece (boundary calc, target selection, correction) is a separate method |

**Concern:** The 200ms visibility refresh delay is a timing heuristic. If
macOS takes longer to settle the item position, the refresh could
misclassify. The coalescing via task cancellation helps (subsequent shows
reset the timer), but the fundamental assumption is that 200ms is enough
for macOS to finish repositioning.

---

## Overall Assessment

### Strengths

1. **Incremental development:** Each commit addresses a specific concern
   and builds on the previous. The progression from "detect notch items"
   to "handle all off-screen items" to "manage temporary-show
   interactions" is logical and well-sequenced.

2. **Defensive coding:** Multiple layers of detection (macOS flag +
   bounds check), placeholder rendering for failed captures, fallback
   destinations for rehide failures, retry logic with backoff.

3. **Consumer consistency:** All UI surfaces (IceBar, LayoutBar, Search,
   Settings) are updated together with shared helper methods, preventing
   inconsistent behavior.

4. **Good logging:** Extensive use of `os_log` with structured messages
   that include item tags, bounds coordinates, and notch ranges. This is
   invaluable for debugging the timing-sensitive temporary-show flows.

5. **Correct concurrency patterns:** Uses `@MainActor` consistently,
   `AsyncSemaphore` for event serialization, task cancellation for
   coalescing, and `isRehidingTemporarilyShownItems` guard for reentrancy
   prevention.

### Concerns

1. **Complexity of temporary-show state management:** The five
   interrelated state containers (`temporarilyShownItemContexts`,
   `activeTemporarilyShownTags`, `immediateRehideTags`,
   `rehideInFlightTags`, `isRehidingTemporarilyShownItems`) plus the
   three async tasks (`rehideTimer`, `immediateRehideRetryTask`,
   `temporaryVisibilityRefreshTask`) form a complex state machine.

   Each state transition is correct in isolation, but reasoning about
   the combined behavior under rapid user interaction (e.g., quick
   successive temporary-shows of different items) requires tracing
   through multiple methods. The `syncTemporarilyShownItemTags()`
   unification helps, but a more formal state machine (e.g., per-item
   enum states) could reduce the surface area for bugs.

2. **File size growth:** `MenuBarItemManager.swift` grew from 1839 to
   2542 lines (38% increase). The file already handled item caching,
   event posting, moving, clicking, and temporary showing. The new
   off-screen detection, origin tracking, immediate rehide, and placement
   stabilization add significant surface area. Consider whether the
   temporary-show system (now ~550 lines including `TemporarilyShownItem`
   section, immediate rehide, placement planning, post-rehide correction)
   warrants extraction into a dedicated type.

3. **Hardcoded timing constants:** The codebase accumulates several
   timing assumptions:
   - 200ms visibility refresh delay
   - 6pt notch tolerance
   - 8pt minimum notch overlap
   - 55% minimum overlap fraction
   - 200pt fallback for app menu width
   - 30pt notch-to-boundary padding
   - 8pt boundary padding
   - 1s/3s retry intervals

   These are scattered across `CacheContext`, `temporaryShowLeftBoundary`,
   and `scheduleImmediateRehideIfNeeded`. Consolidating them as named
   constants in one location (already partially done in `CacheContext`)
   would improve discoverability and tuning.

4. **Off-screen items dual membership:** Off-screen items conceptually
   belong to the visible section (they're visible-section items that
   macOS pushed off-screen) but are surfaced through the hidden section's
   UI in IceBar. This is correct from a UX perspective (users look in
   IceBar for items they can't see), but the code path where
   `hiddenItemsIncludingOffScreen()` merges visible-section overflow
   into hidden-section display is a subtle design decision that deserves
   a prominent comment.

5. **The `TODO` on line 305:** `managedItems(for:)` is flagged as
   redundant but kept. This is pre-existing but worth resolving since the
   branch adds significant new API surface to `ItemCache`.

### Reliability

The branch handles many edge cases:

- Overflow-only setups (no regular hidden items, only off-screen overflow)
- Partial image capture (some items captured, others failed)
- Hidden-origin items pushed off-screen during temporary show
- Visible-origin items transitioning behind the notch
- Stale return destinations after multiple temporary shows
- Concurrent rehide prevention
- Failed rehide retries with backoff

The main reliability risk is the timing-dependent nature of the
temporary-show flow. The 200ms visibility refresh, immediate rehide retry
delays, and move operation timeouts all assume macOS responds within
specific time windows. Under heavy system load, these assumptions could
break.

### Testing

No automated tests (consistent with project convention). Manual testing is
the only verification path, which is particularly concerning for the
complex state interactions in the temporary-show system. The state machine
has many transitions that would benefit from at least basic unit tests for
the pure logic (e.g., `overlapsNotchHorizontally`, `temporaryOriginSection`,
`isOffScreen`).

---

## Commit-by-Commit Summary

| # | Commit | Purpose | Files | Key Change |
|---|--------|---------|-------|------------|
| 1 | 6f999a9 | Detect notch-hidden items | 3 | Add `notchHiddenStorage`, bounds-based notch check |
| 2 | 87e3034 | Generalize to off-screen | 3 | Rename to off-screen, add `!isOnScreen` check, add temp-item filtering |
| 3 | 1de7c98 | Treat off-screen as displayable | 4 | `hasDisplayableItems`, fix capture for overflow-only setups |
| 4 | e18de23 | Unify all consumers | 5 | `CacheAddress`, helper methods, Search/LayoutBar/IceBar updates |
| 5 | f5b00ff | Handle partial capture | 4 | Placeholder rendering, `cacheFailed` tolerance |
| 6 | 536e9f3 | Refine notch detection | 1 | `intersects` check, `rehideInFlightTags` lifecycle |
| 7 | f95198f | Origin tracking & immediate rehide | 1 | `originSection`, `immediateRehideTags`, split handling by origin |
| 8 | fb084aa | Stabilize placement | 1 | Deterministic target selection, post-rehide correction, hardened notch check |

---

## File-by-File Impact

| File | +/- | Nature of Changes |
|------|-----|-------------------|
| `MenuBarItemManager.swift` | +763/-60 | Core: off-screen detection, ItemCache extensions, temporary-show origin tracking, immediate rehide, placement stabilization, notch refinement |
| `IceBar.swift` | +58/- | Display: off-screen items in hidden section, temp-item filtering, placeholder rendering, `hasDisplayableItems` guard |
| `LayoutBarItemView.swift` | +58/- | Display: placeholder rendering for missing cached images |
| `MenuBarItemImageCache.swift` | +45/- | Capture: include off-screen items in hidden-section capture, partial capture tolerance in `cacheFailed` |
| `MenuBarSearchPanel.swift` | +13/- | Search: include off-screen items in visible/hidden sections, use `allItemsIncludingOffScreen` for lookup |
| `LayoutBarContainer.swift` | +6/- | Layout: visible section includes off-screen items |
| `MenuBarLayoutSettingsPane.swift` | +2/-1 | Settings: use `hasDisplayableItems` for loading state |

---

## Recommendations

1. **Document the off-screen-in-hidden-section design decision** with a
   prominent comment at both `hiddenItemsIncludingOffScreen()` and the
   IceBar rendering site.

2. **Consider extracting the temporary-show subsystem** into a dedicated
   type (e.g., `TemporaryShowManager`) that owns the five state
   containers, the retry tasks, and the placement logic. This would make
   the state machine's boundaries explicit and reduce
   `MenuBarItemManager`'s responsibilities.

3. **Consolidate timing constants** into a single configuration struct or
   extension with documentation explaining what hardware/behavior each
   value was tuned for.

4. **Add unit tests** for the pure-logic functions:
   `overlapsNotchHorizontally`, `isOffScreen`, `temporaryOriginSection`,
   `temporaryShowTargetItem`, `temporaryShowLeftBoundary`. These don't
   require UI or system interaction and would catch regressions from
   future notch geometry changes.

5. **Resolve the `managedItems(for:)` TODO** since the cache API surface
   has grown.
