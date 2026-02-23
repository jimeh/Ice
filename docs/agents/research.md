# Branch Research: `show-notch-hidden-items-in-ice-bar` vs `macos-26`

## Scope and Method

- Compared committed changes in `macos-26...HEAD` only.
- Excluded unrelated local uncommitted workspace changes from analysis.
- Reviewed all commits in the branch range (8 commits).
- Read final implementations and baseline (`macos-26`) versions of changed
  files.
- Ran `swiftlint --strict` (passes: 0 violations).

Base branch SHA:
`6d74d25c33a9ab04307c1f222fbe68ad71847234` (`macos-26`)

Analyzed HEAD SHA:
`fb084aa2097ab24b4b7e7eedfddbb7b7c9c06b2e`

Diff summary (`macos-26...HEAD`):

- 7 files changed
- 903 insertions / 102 deletions
- Most complexity is concentrated in
  `Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift`

## Executive Summary

This branch strongly addresses the stated goal and expands it in a useful way:
it does not only surface notch-hidden items, but broadly handles menu bar items
that macOS pushes off-screen (including app-menu overflow cases).

The implementation quality is generally high for a difficult, OS-quirk-heavy
problem:

- Strong relevance to the branch goal
- Thoughtful iterative hardening (8 commits, each fixing concrete edge cases)
- Good logging and defensive behavior
- Good UX fallback behavior for partial image capture

The main tradeoff is complexity. The solution significantly increases state and
branching in `MenuBarItemManager`, especially around temporary-show / rehide
lifecycle handling. Reliability is improved, but maintainability risk is now
primarily tied to that file's size and implicit state machine behavior.

## Commit Timeline (What Changed, in Order)

1. `6f999a9` - Initial notch-hidden item surfacing
   - Detects visible items hidden behind notch and stores them separately.
   - Surfaces them in IceBar.

2. `87e3034` - Generalizes to off-screen overflow
   - Extends detection beyond notch to app-menu overflow.
   - Adds fallback when app menu frame lookup fails.
   - Filters temporarily shown items from IceBar to avoid duplicates.
   - Shows off-screen items in visible section of layout settings UI.

3. `1de7c98` - Consistency fixes for overflow-only setups
   - Hidden image capture and loading states now count off-screen items.
   - Renames notch-specific cache naming to off-screen terminology.

4. `e18de23` - Unifies off-screen handling across consumers
   - Adds shared `ItemCache` helper APIs.
   - Fixes search visibility and cache lookup consistency.
   - Extends cache insertion to support off-screen destination anchors.
   - Publishes temporary-show tags reactively.

5. `f5b00ff` - Partial image capture resilience
   - Adds placeholder rendering in IceBar and LayoutBar when images are missing.
   - Clarifies section-level cache failure semantics.

6. `536e9f3` - Notch detection refinement + temp tag lifecycle fix
   - Tightens notch occlusion logic.
   - Tracks rehide-in-flight tags to avoid duplicate flicker during rehide.

7. `f95198f` - Hidden-origin temp-show off-screen handling
   - Adds origin-section-aware temporary item behavior.
   - Queues immediate rehide when hidden-origin temporary items are pushed
     off-screen.
   - Adds targeted rehide and state cleanup hardening.

8. `fb084aa` - Placement and rehide stabilization
   - Replaces temporary-show placement heuristic with a deterministic planner.
   - Adds forced post-show visibility refresh.
   - Verifies and corrects hidden-origin rehide placement.
   - Refines notch overlap thresholds to reduce false positives.

## Detailed Findings by Category

### 1. Off-Screen Items Became a First-Class Cache Concept

Primary changes:

- `ItemCache` now stores off-screen visible items separately in
  `offScreenStorage` and exposes `offScreenItems`
  (`Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift:254`,
  `Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift:264`,
  `Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift:272`).
- New helper APIs unify consumer behavior:
  - `hasDisplayableItems` (`.../MenuBarItemManager.swift:278`)
  - `allItemsIncludingOffScreen` (`.../MenuBarItemManager.swift:294`)
  - `visibleItemsIncludingOffScreen()` (`.../MenuBarItemManager.swift:313`)
  - `hiddenItemsIncludingOffScreen()` (`.../MenuBarItemManager.swift:319`)

Why this matters:

- Before this branch, off-screen items could still exist in the cache pipeline
  but were not treated consistently by UI and capture consumers.
- The new API makes "off-screen" an explicit part of the domain model, instead
  of a one-off rendering exception.

Quality assessment:

- Strong design move.
- The helper API reduces repeated ad-hoc logic and fixes multiple consumer bugs.
- Good naming evolution (`notch` -> `offScreen`) reflects broader scope.

Maintainability note:

- `managedItems` intentionally excludes off-screen items, which is now a footgun.
- The helper methods are good, but future code can still accidentally use
  `managedItems` and regress behavior.

### 2. Visibility Classification Is More Accurate and Explicit

Primary changes:

- `CacheContext` now receives notch geometry and classifies visible items as
  off-screen using:
  - `item.isOnScreen`
  - notch overlap tests with tolerance and thresholds
  (`Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift:419`,
  `.../MenuBarItemManager.swift:470`,
  `.../MenuBarItemManager.swift:493`,
  `.../MenuBarItemManager.swift:513`).
- `findSection(for:)` now returns `(section, isOffScreen)` instead of only
  section (`.../MenuBarItemManager.swift:530`).

What improved:

- Branch evolved from coarse notch checks to a more reliable signal:
  overlap width threshold + overlap fraction + item center under notch.
- This reduces false positives for items near the notch boundary.

Reliability assessment:

- Good practical heuristic approach for a platform behavior that likely lacks a
  clean API.
- The final heuristic is noticeably more defensible than a simple `maxX`
  cutoff.

Residual risk:

- The constants are heuristic (`6`, `8`, `0.55`) and may be display- or
  scaling-sensitive (`.../MenuBarItemManager.swift:420`-`427`).
- Future macOS layout changes could require retuning.

### 3. Cache Consumers Were Brought Into Alignment (Important)

This is one of the most important parts of the branch, because the original
classification work would still fail UX-wise if consumers read the cache
inconsistently.

### IceBar

- Hidden section now includes off-screen items:
  `Ice/MenuBar/IceBar/IceBar.swift:276`
- Loading state now uses `hasDisplayableItems`:
  `Ice/MenuBar/IceBar/IceBar.swift:287`
- Temporarily shown items are filtered reactively using published tags (via
  `temporarilyShownItemTags`, sourced from manager changes).

Impact:

- Directly fixes the "inaccessible hidden by notch/overflow" user problem.

### Layout Settings (LayoutBar)

- Visible section includes off-screen items in the settings layout UI:
  `Ice/MenuBar/LayoutBar/LayoutBarContainer.swift:89`

Impact:

- Makes layout configuration consistent with the actual new model.
- Prevents confusing discrepancies where users cannot see/reorder the items that
  Ice is otherwise surfacing.

### Search

- Search "has items" check uses `hasDisplayableItems`:
  `Ice/MenuBar/Search/MenuBarSearchPanel.swift:198`
- Visible-section search list includes off-screen items:
  `Ice/MenuBar/Search/MenuBarSearchPanel.swift:325`
- Selection lookup searches all items including off-screen:
  `Ice/MenuBar/Search/MenuBarSearchPanel.swift:377`

Impact:

- Fixes a subtle but important consistency hole.
- Without this, search could list/filter incorrectly or fail to resolve selected
  off-screen items.

### Settings Pane Gating

- Menu Bar Layout settings pane now uses `hasDisplayableItems`:
  `Ice/Settings/SettingsPanes/MenuBarLayoutSettingsPane.swift:13`

Impact:

- Fixes overflow-only setups getting stuck in "loading" semantics.

### 4. Image Capture Pipeline Was Hardened for Off-Screen and Partial Failures

Primary changes:

- Image capture for hidden content now includes off-screen overflow items:
  `Ice/MenuBar/MenuBarItems/MenuBarItemImageCache.swift:220`,
  `.../MenuBarItemImageCache.swift:225`,
  `.../MenuBarItemImageCache.swift:268`
- `cacheFailed(for:)` now explicitly behaves as a section-level failure signal
  and treats "some images present" as success:
  `Ice/MenuBar/MenuBarItems/MenuBarItemImageCache.swift:353`

UI fallback improvements:

- IceBar renders a placeholder when an image is missing, instead of hiding the
  item:
  `Ice/MenuBar/IceBar/IceBar.swift:462`,
  `Ice/MenuBar/IceBar/IceBar.swift:471`
- LayoutBar item view renders a placeholder in `draw(_:)` when `cachedImage` is
  missing:
  `Ice/MenuBar/LayoutBar/LayoutBarItemView.swift:114`

Why this matters:

- Screen capture failures are normal in edge cases (permissions timing, partial
  capture, transient overlap).
- Branch now treats missing image data as degraded rendering, not missing item
  identity.

Quality assessment:

- Excellent UX choice.
- Keeps items actionable and visible, which matches the branch goal better than
  perfect-image-or-nothing behavior.

### 5. Temporary-Show / Rehide Lifecycle Was Substantially Hardened

This is the most complex and highest-risk part of the branch, but also where a
lot of reliability improvements landed.

### New State Tracking (suppression vs rehide vs context)

New state sets in `MenuBarItemManager`:

- `rehideInFlightTags` (`.../MenuBarItemManager.swift:33`)
- `activeTemporarilyShownTags` (`.../MenuBarItemManager.swift:43`)
- `immediateRehideTags` (`.../MenuBarItemManager.swift:50`)
- `temporarilyShownItemTags` is now `@Published` and synchronized via
  `syncTemporarilyShownItemTags()` (`.../MenuBarItemManager.swift:57`,
  `.../MenuBarItemManager.swift:132`)

Why this is good:

- The old model effectively treated "temporarily shown" as one state.
- The new model separates:
  - currently suppressed in IceBar
  - actively being rehidden
  - queued for fast rehide

That separation is what avoids duplicate/flicker behavior during transitions.

### Origin-Aware Temporary Item Handling

- Temporary context now stores `originSection`
  (`Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift:1702`)
- `temporaryOriginSection(for:)` derives origin from cache, including off-screen
  items as visible-origin (`.../MenuBarItemManager.swift:137`)
- `uncheckedCacheItems(...)` now branches temp-item handling by origin and
  current visibility classification
  (`.../MenuBarItemManager.swift:560`)

Key behavior improvements:

- Hidden-origin / always-hidden-origin temporary items pushed off-screen are
  queued for immediate rehide and remain suppressed.
- Visible-origin temporary items that are no longer actually visible fall back
  to normal classification, so they can reappear in IceBar as off-screen items.

This directly addresses the "temporarily shown item disappears from both places"
failure mode described in the commit history.

### Targeted and Deferred Immediate Rehide

- `scheduleImmediateRehideIfNeeded(after:)` introduces targeted retries and
  delayed retry scheduling (`.../MenuBarItemManager.swift:154`)
- `rehideTemporarilyShownItems(matching:retryInterval:)` supports targeted rehide
  and guards against overlapping runs (`.../MenuBarItemManager.swift:2061`)
- `cacheItemsIfNeeded()` forces recache while temporary or immediate-rehide state
  exists (`.../MenuBarItemManager.swift:790`)

Quality assessment:

- Strong reliability improvement.
- This is sophisticated state management, but it is solving real race/transition
  problems.

Complexity assessment:

- High.
- The behavior now resembles a state machine, but it is encoded across multiple
  sets + conditionals instead of a single explicit enum model.
- This is maintainable today, but fragile for future feature additions unless it
  is refactored.

### 6. Temporary-Show Placement Is Much Better Planned

Primary changes:

- New left boundary computation with fallback when app menu frame is unavailable:
  `Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift:1761`
- Deterministic target planner (`temporaryShowTargetItem`) chooses an anchor only
  if the item will fit left of it while respecting app menu/notch boundary:
  `.../MenuBarItemManager.swift:1779`

Why this is better than the old approach:

- Old logic trimmed candidates using a coarse `maxX` heuristic and then picked
  the first remaining item.
- New logic computes projected position explicitly and sorts candidates by actual
  current `minX`.

Reliability impact:

- Reduces unstable placement near the notch/app menu boundary.
- Makes behavior more deterministic across rapid temporary-show sequences.

Residual risk:

- Still depends on current bounds and heuristics from system APIs.
- App menu frame fallback (`+200pt`) is reasonable, but inherently approximate.

### 7. Post-Move Visibility Refresh and Rehide Placement Verification

### Forced Post-Show Visibility Refresh

- `scheduleTemporaryVisibilityRefresh()` coalesces a forced refresh ~200ms after
  temporary-show moves (`Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift:200`)
- `cacheItemsRegardless(allowRecentMove:)` can bypass the usual "skip cache
  shortly after move" logic (`.../MenuBarItemManager.swift:734`)

Why this matters:

- The manager previously skipped cache refreshes after moves to avoid unstable
  snapshots.
- That skip also delayed visibility-state correction for temporary-show
  transitions.
- This branch keeps the protection but adds a targeted bypass for this specific
  case.

Quality assessment:

- Good tradeoff.
- Coalescing prevents excessive refresh churn.

### Rehide Placement Verification + Correction

- Hidden-origin items are verified after rehide and corrected if they land in the
  wrong section:
  - `fallbackDestination(...)` (`.../MenuBarItemManager.swift:1849`)
  - `ensureItemInOriginSection(...)` (`.../MenuBarItemManager.swift:1877`)

Why this matters:

- Return destinations are neighbor-based and can become stale after multiple
  temporary shows / movements.
- This catches a real class of failures and actively repairs them.

Limitations:

- Correction verifies section membership, not exact original ordering within the
  section.
- That is probably acceptable for the branch goal, but it is worth documenting
  as a behavior tradeoff.

## Evaluation by Dimension

### Relevance to Branch Goal

Rating: Very high

- Directly solves inaccessible items hidden by notch/overflow in IceBar.
- Extends solution to broader macOS off-screen overflow behavior.
- Fixes supporting surfaces (Search, Layout settings, capture/loading states),
  which are required for a complete UX fix.

### Code Quality

Rating: Good, with complexity caveat

Strengths:

- Clear iterative commits that each address a specific regression/edge case
- Strong logging for diagnosis in complex OS interaction code
- Good naming and documentation comments in new helpers
- Good fallback UX for partial image capture
- Shared helper APIs reduce repeated consumer mistakes

Weaknesses / concerns:

- `MenuBarItemManager.swift` is now carrying a larger implicit state machine
  across many mutable collections.
- The temporary-show logic is harder to reason about locally without tracing
  several methods.

### Complexity

Rating: High (justified, but should be watched)

- Most new complexity is in temp-show state transitions and off-screen
  classification.
- Complexity appears to be a response to real edge cases, not gratuitous
  abstraction.
- The code is still understandable, but debugging future regressions will be
  harder unless this is decomposed.

### Reliability

Rating: Significantly improved; still heuristic-dependent

Improvements:

- Off-screen/notch detection is more accurate
- Overflow-only configurations now render correctly
- Temporary item duplicate/flicker windows are reduced
- Hidden-origin temp items pushed off-screen are handled explicitly
- Hidden-origin rehide misplacement is detected and corrected

Remaining reliability risk:

- macOS behavior and geometry APIs are unstable inputs
- Notch overlap thresholds are heuristic
- Repeated temporary-show of same item may still produce ordering drift (section
  is corrected for hidden-origin items, not exact placement)

### Maintainability

Rating: Mixed

Positive:

- Off-screen behavior is much more consistently modeled and consumed
- Helper methods and commit history make intent clearer

Negative:

- Heavy concentration of branch logic in `MenuBarItemManager`
- Future contributors can regress behavior if they bypass the new `ItemCache`
  helper APIs and use `managedItems` directly

### Performance

Rating: Likely acceptable

- Additional visibility checks and bounds lookups are per-item and menu bar item
  counts are typically small.
- Forced post-show refresh adds extra cache work but is coalesced and scoped.
- No obvious pathological behavior from static review, but runtime profiling
  during rapid temp-show sequences would still be useful.

## Potential Follow-Up Improvements (Non-Blocking)

1. Extract temporary-show state management into a dedicated type
   - Example: `TemporaryShowStateMachine` or `TemporaryVisibilityCoordinator`
   - Would reduce cognitive load in `MenuBarItemManager`

2. Add debug-only instrumentation for visibility classification
   - Track why an item was classified off-screen (`isOnScreen` false vs notch
     overlap)
   - Useful for tuning notch thresholds on different hardware

3. Add unit tests for pure logic slices
   - `ItemCache` insertion/addressing with off-screen storage
   - notch overlap threshold helpers (pure geometry)
   - temporary item tag synchronization behavior (if isolated)

4. Consider logging when `temporaryOriginSection(for:)` falls back to `.visible`
   - Silent fallback is reasonable, but a debug log could improve diagnosis of
     cache staleness / mismatches

5. Consider documenting exact ordering guarantees after rehide
   - Current fix guarantees hidden-origin section correctness, not strict
     original index restoration in all cases

## Manual Test Matrix (Recommended)

The project has no unit tests and documents manual testing as the norm, so this
branch should be validated with a focused matrix:

1. Notched MacBook, many menu bar items (notch-hidden overflow)
   - Confirm items appear in IceBar hidden section
   - Confirm search can find and activate them

2. Long app menu (left-side overflow pressure)
   - Confirm off-screen items are surfaced, not just notch-hidden items

3. Overflow-only hidden section state
   - No regular hidden items, only off-screen items
   - Confirm IceBar/Search/Layout settings do not show perpetual loading state

4. Temporary show of hidden-origin item near notch boundary
   - Trigger rapid temporary shows of multiple items
   - Confirm no persistent duplicates between menu bar and IceBar
   - Confirm pushed-off-screen hidden-origin temp items rehide quickly

5. Temporary show of visible-origin item that becomes off-screen
   - Confirm it reappears in IceBar via normal off-screen classification

6. Partial image capture conditions
   - Confirm missing captures show placeholders and remain clickable/actionable

7. Rehide after multiple temporary shows
   - Confirm hidden-origin item returns to correct section even if neighbor
     anchors changed

## Final Assessment

This is a strong branch for a hard problem domain. It is not a minimal patch,
but the added complexity maps directly to real behavioral edge cases and fixes
several user-visible inconsistencies that would otherwise undermine the feature.

The main risk is maintainability concentration in
`Ice/MenuBar/MenuBarItems/MenuBarItemManager.swift`, not obvious correctness
issues in the current implementation.
