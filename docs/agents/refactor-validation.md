# Refactor Validation Protocol (Off-Screen + Temporary Show)

## Purpose

Working checklist for validating the menu bar off-screen item refactor in
phases. Use this alongside `docs/agents/plan.md`.

## Baseline Commands

Run before starting a phase and after any mergeable milestone:

```bash
swiftlint --strict
xcodebuild -project Ice.xcodeproj -scheme Ice -configuration Debug
xcodebuild -project Ice.xcodeproj -scheme Ice -configuration Release
```

## Logging Focus During Migration

Track these behaviors when comparing pre/post-refactor runs:

- Off-screen classification reason (`system not on screen` vs `notch overlap`)
- Temporary suppression reason (hidden-origin vs visible-origin handling)
- Rehide scheduling reason (timer vs immediate)
- Rehide outcome (success, retry, correction, failure)
- Projection source for each surface (IceBar/Search/Layout/ImageCapture)

## Manual Validation Matrix

## Core Scenarios

1. Notched MacBook with enough menu bar items to force notch-hidden overflow
   - Off-screen items appear in IceBar hidden section
   - Search finds and activates them

2. App-menu overflow (long app menu title/menu items on leading side)
   - Off-screen items are surfaced (not only notch-hidden cases)

3. Overflow-only hidden display
   - No regular hidden items, only off-screen overflow items
   - IceBar/Search/Layout settings do not appear stuck loading

4. Partial image capture
   - Missing images render placeholders
   - Placeholder items remain visible and actionable

## Temporary Show / Rehide Scenarios

1. Hidden-origin temporary show near notch boundary
   - No duplicate item in menu bar + IceBar
   - If pushed off-screen, item is rehidden quickly

2. Visible-origin temporary show transitions off-screen
   - Item can reappear in IceBar as off-screen item

3. Rapid repeated temporary show actions (same item and mixed items)
   - No persistent duplicate/flicker regressions
   - Rehide still succeeds

4. Multiple temporary shows causing stale anchors
   - Hidden-origin item returns to correct section after rehide/correction

5. Temporary show while Search is open
   - Search selection remains consistent and action paths work

6. Temporary show while Layout settings are open
   - LayoutBar remains coherent and draggable state behaves correctly

## Comparison Checklist (Per Phase)

- Lint/build unchanged or expected warnings only
- Off-screen item classification stable in core scenarios
- IceBar/Search/Layout all show consistent off-screen items
- Temporary suppression behavior matches branch expectations
- Rehide timing and correction behavior preserved
- Partial capture placeholders still visible and actionable

