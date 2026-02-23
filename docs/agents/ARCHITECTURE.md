# Architecture Details

## Manager Setup Pattern

All managers follow this pattern. Match by grepping for `performSetup`
and `configureCancellables`.

```swift
@MainActor
final class SomeManager: ObservableObject {
    private weak var appState: AppState?
    private var cancellables = Set<AnyCancellable>()

    func performSetup(with appState: AppState) {
        self.appState = appState
        // Load initial state from Defaults or compute it
        configureCancellables()
    }

    private func configureCancellables() {
        var c = Set<AnyCancellable>()
        // Set up Combine subscriptions
        cancellables = c
    }
}
```

## Managers

`AppState` initializes all managers sequentially (order matters):

- `MenuBarManager` — core menu bar state, manages three sections
- `MenuBarItemManager` — menu bar item lifecycle and arrangement
- `MenuBarAppearanceManager` — visual customization (tints, shadows,
  borders, shapes)
- `SettingsManager` — settings persistence via UserDefaults
- `PermissionsManager` — accessibility/screen recording permission checks
- `HIDEventManager` — mouse/keyboard event monitoring for show-on-hover,
  show-on-click, etc.
- `HotkeyRegistry` — global hotkey registration

## Settings Persistence

Settings use the `Defaults` utility (grep `Defaults.Key` for all keys):

- `Defaults.Key` enum defines all UserDefaults keys
- Load with `Defaults.ifPresent(key:, assign: &property)`
- `@Published` properties auto-persist via Combine subscribers in
  `configureCancellables()`

## Domain: Menu Bar Sections

Three sections: **visible** (always shown), **hidden** (collapsible via
Ice icon click or hotkey), **alwaysHidden** (secondary, accessed via
Option-click or IceBar). Each section has a `ControlItem` with states
`.showSection` / `.hideSection`.

## Menu Bar Item Pipeline (Current)

`MenuBarItemManager` now maintains three layers of state with different
responsibilities:

- `observedSnapshot` (`ObservedMenuBarSnapshot`) is the normalized truth
  model for the active menu bar: item ordering, section classification,
  off-screen reasons, and snapshot diagnostics.
- `presentationState` (`MenuBarPresentationState`) is the projector-driven
  UI/capture view model. UI and capture consumers should read this instead
  of `itemCache` helper semantics.
- `itemCache` (`MenuBarItemManager.ItemCache`) is intentionally retained as
  a compatibility/raw-ordering cache for control-item lookups and temporary
  insertion/move workflows inside `MenuBarItemManager` and a small number of
  legacy call sites.

Search hints:

- Snapshot model/builders: `ObservedMenuBarSnapshot`, `MenuBarSnapshotBuilder`
- Projection rules: `MenuBarPresentationProjector`,
  `MenuBarPresentationStateBuilder`
- Manager publication points: grep `observedSnapshot =` and
  `presentationState =`

## Temporary Exposure Architecture

Temporary show/rehide logic is reducer-driven and split into focused pieces:

- `TemporaryExposureReducer` owns session state transitions and emits effects
  (forced refresh, immediate rehide requests/cancellations).
- `TemporaryExposureCoordinator` is the main-actor store around the reducer,
  with invariant checks and derived suppression state.
- `TemporaryExposureScheduler` owns coalesced timers and serialized rehide
  worker execution.
- `TemporaryShowPlanner` computes temporary placement plans (boundary +
  anchor selection).
- `ReturnPlacementPlanBuilder` captures richer return metadata at show time.
- `ReturnPlacementVerifier` resolves anchors/fallbacks and validates section
  placement after rehide.

`MenuBarItemManager` should primarily orchestrate these components, not own
the underlying placement/scheduling state machine logic directly.

## Image Capture Semantics

`MenuBarItemImageCache` now derives capture targets from
`presentationState` (`.imageCapture` surface) and publishes explicit
per-section `CaptureCoverage`.

- `CaptureCoverage.status == .failedAll` means no expected item images are
  available.
- `CaptureCoverage.status == .partial` is expected and should not be treated
  as a full UI failure.
- UI placeholders are the fallback for missing per-item images; consumers
  should avoid gating entire sections on image capture completeness.

## Finding Things

- Managers: grep `ObservableObject` + `performSetup`
- Settings keys: grep `Defaults.Key`
- Combine wiring: grep `AnyCancellable`, `configureCancellables`
- UI views: SwiftUI `View` conformances
- Private API shims: look in `Bridging` directories
- XPC service: `MenuBarItemService` target
