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

## Finding Things

- Managers: grep `ObservableObject` + `performSetup`
- Settings keys: grep `Defaults.Key`
- Combine wiring: grep `AnyCancellable`, `configureCancellables`
- UI views: SwiftUI `View` conformances
- Private API shims: look in `Bridging` directories
- XPC service: `MenuBarItemService` target
