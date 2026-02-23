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

Pure-logic unit tests live in `Tools/RefactorLogicTests` (SwiftPM).
Source files are symlinked from `Ice/MenuBar/MenuBarItems/Snapshot/`,
`Ice/MenuBar/MenuBarItems/TemporaryExposure/`, and selected pure model
files in `Ice/MenuBar/MenuBarItems/` (for example `CaptureCoverage.swift`).

```bash
cd Tools/RefactorLogicTests && swift test
```

No Xcode test target yet. Manual testing required for UI/integration.

## Discoveries

- UI/capture displayability and section item lists should come from
  `presentationState`, not `itemCache`. `itemCache` is retained for
  raw ordering/control-item workflows inside `MenuBarItemManager`.
- Image capture can be partial. UI paths should handle missing per-item
  captures gracefully instead of treating every missing image as a full
  section failure.
- Image failure semantics are explicit via `CaptureCoverage`; treat
  `.failedAll` as section-level capture failure and allow `.partial`
  sections to render placeholders for missing item images.
- Temporary contexts do not always imply an item is still visibly shown.
  Hidden-origin temporary items pushed off-screen should be rehidden
  immediately and remain suppressed until rehide succeeds.
- On notched displays, notch occlusion checks for menu bar items should
  use tolerant notch X-overlap and should be re-evaluated with a short
  forced refresh after temporary-show moves.
- For visible-origin temporary items, only lift IceBar suppression after
  non-visible state is positively classified; unknown section state
  should stay suppressed to avoid duplicate visibility.
- Temporary rehide return destinations can become stale after multiple
  temporary shows; validate hidden-origin section placement post-rehide
  and apply a control-item-based fallback move when needed.
- Treating any notch X-overlap as off-screen is too aggressive and can
  duplicate items in menu bar + Ice Bar; require meaningful overlap and
  center-under-notch before classifying notch occlusion.
- `Ice.xcodeproj` uses filesystem-synchronized root groups
  (`PBXFileSystemSynchronizedRootGroup`), so new Swift files under the `Ice/`
  tree are automatically included in the app target without manual source-file
  entries in `project.pbxproj` (exceptions still apply).
