# AGENTS.md

macOS menu bar management app (Swift, SwiftUI + AppKit, macOS 14+).

## Build & Lint

```bash
xcodebuild -project Ice.xcodeproj -scheme Ice -configuration Debug
xcodebuild -project Ice.xcodeproj -scheme Ice -configuration Release
swiftlint              # lint
swiftlint --strict     # CI mode
```

## Code Style

SwiftLint enforced (`.swiftlint.yml`), CI runs `--strict`.

- 4-space indentation (tabs forbidden)
- Trailing commas mandatory in multi-line collections
- Modifier order: `acl, setterACL, override, mutators, lazy, final,
  required, convenience, typeMethods, owned`
- `dynamic` must immediately follow `@objc` (custom lint rule)
- Every Swift file must start with:
  ```swift
  //
  //  Filename.swift
  //  Ice
  //
  ```

## Architecture

Manager-based, centered on `AppState` (`ObservableObject`). All managers
and models are `@MainActor` isolated. See
[docs/agents/ARCHITECTURE.md](docs/agents/ARCHITECTURE.md) for patterns,
domain concepts, and search hints.

## Testing

Unit tests in `IceTests/` target using Swift Testing (`@Test`,
`#expect`, `@Suite`). Run with:

```bash
xcodebuild -project Ice.xcodeproj -scheme Ice test \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO
```

Test helpers in `IceTests/TestHelpers.swift` provide `makeTag()` and
`makeItem()` factories for constructing `MenuBarItemTag` and
`MenuBarItem` without system dependencies.

Tested components (pure logic only, no system dependencies):
- `ScreenGeometry` / `NotchGeometry` — geometry classification
- `TemporaryShowCoordinator` — state machine, suppression, disposition
- `ItemCache` — intent-based query methods

## Key Components

- **`ScreenGeometry`** (`ScreenGeometry.swift`) — pure struct for notch
  detection and off-screen classification. Contains all tuning constants
  in `ScreenGeometry.Constants`. Single source of truth for notch
  occlusion and placement boundary math.
- **`TemporaryShowCoordinator`** (`TemporaryShowCoordinator.swift`) —
  `@MainActor ObservableObject` owning per-item state machine for
  temporarily shown items. States: `.active`, `.awaitingRehide`,
  `.rehiding`, `.releasedToOffScreen`. Manages rehide scheduling and
  IceBar suppression tags.
- **`ItemCache`** intent-based API: `iceBarItems(for:)` (IceBar),
  `layoutItems(for:)` (settings layout), `allItems` (search), and
  `hasDisplayableItems`.

## Discoveries

- Displayability checks must use `itemCache.hasDisplayableItems`,
  because off-screen overflow items are stored separately from section
  items.
- Image capture can be partial. UI paths should handle missing per-item
  captures gracefully instead of treating every missing image as a full
  section failure.
- Temporary-show state is tracked per-item via
  `TemporaryShowCoordinator`. Hidden-origin items pushed off-screen
  transition to `.awaitingRehide` and are suppressed from IceBar until
  rehide succeeds.
- On notched displays, notch occlusion uses tolerant overlap (6pt
  expansion), minimum overlap width (8pt), minimum overlap fraction
  (55%), and center-under-notch. All constants in
  `ScreenGeometry.Constants`.
- For visible-origin temporary items, only lift IceBar suppression after
  non-visible state is positively classified; unknown section state
  should stay suppressed to avoid duplicate visibility.
- Temporary rehide return destinations can become stale after multiple
  temporary shows; validate hidden-origin section placement post-rehide
  and apply a control-item-based fallback move when needed.
- Off-screen items from the visible section appear in IceBar's hidden
  section (via `iceBarItems(for: .hidden)`) and in layout settings'
  visible section (via `layoutItems(for: .visible)`).
