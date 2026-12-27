# WindowDimmer

A lightweight, native macOS Swift (AppKit + SwiftUI) menu bar utility that dims individual target windows independently—without lowering your entire display brightness and without requiring Screen Recording permission.

## Features

- **Per-Window Dimming:** Dim a single blindingly bright window (e.g., a white browser or document) while keeping the rest of your screen at full brightness, with independent dimming levels across multiple windows.
- **Zero Screen Recording Required:** Uses click-through, non-activating `NSPanel` overlays (`ignoresMouseEvents = true`) paired with macOS Accessibility API (`AXUIElement` / `AXObserver`) and `CGWindowList` geometry tracking. Mouse clicks, scrolling, and keyboard input pass straight through to the underlying window with minimal CPU/GPU overhead.
- **Global Keyboard Shortcuts:**
  | Shortcut | Action |
  | :--- | :--- |
  | `⌃ + ⌘ + -` | Dim active window further (`+10%` opacity, up to `90%`) |
  | `⌃ + ⌘ + +` | Brighten active window (`-10%` opacity, down to `0%`) |
  | `⌃ + ⌘ + 0` | Toggle dimming on/off for the active window |
- **Apple Continuous Corner & Z-Order Occlusion Masking:**
  - Automatically masks out portions covered by overlapping front windows using Apple's continuous squircle corner geometry (`RoundedRectangle(..., style: .continuous)`), matching native macOS window curvature.
  - Handles Stage Manager thumbnails, Spaces switching, window minimize/deminiaturize, app hide/show, and window close lifecycle events cleanly.
  - Adaptive tracking switches between low-power idle polling and 120Hz high-frequency drag tracking (`CGWindowListCopyWindowInfo([.optionIncludingWindow], ...)`).
- **Menu Bar Controls:**
  - Dimming intensity slider (`0%–90%`)
  - Warm color-temperature tint slider (`0%–100%`)
  - Corner radius adjustment slider (`0–28 pt`, default `16 pt`)
  - Clear Active / Clear All controls and Accessibility permission status banner
  - Automatic floating panel fallback if the menu bar icon is occluded behind a MacBook Pro notch

## Requirements

- **macOS 14.0+** (built and tested on Apple Silicon / macOS 27.3)
- **Swift 6.2+** (Xcode or Command Line Tools)
- **Accessibility permission** (`System Settings → Privacy & Security → Accessibility`) — no Screen Recording permission required.

## Build, Test & Package

```bash
# Run the automated test suite (34 tests across 7 suites using Swift Testing)
swift test

# Build and package a launchable WindowDimmer.app bundle
./scripts/package_app.sh

# Launch the packaged app
open WindowDimmer.app
```

On first launch, click **Grant Access** in the WindowDimmer popover to enable Accessibility permission, then focus any window and press `⌃⌘-` / `⌃⌘+`.

## Project Structure

```text
window_dimmer/
├── Package.swift
├── Resources/
│   └── Info.plist
├── scripts/
│   └── package_app.sh
├── Sources/
│   ├── WindowDimmerCore/
│   │   ├── Controller/DimmerController.swift
│   │   ├── Geometry/
│   │   │   ├── CoordinateConverter.swift
│   │   │   └── OcclusionCalculator.swift
│   │   ├── Models/
│   │   │   ├── DimmingLevel.swift
│   │   │   ├── HotKeyDefinition.swift
│   │   │   └── WindowModels.swift
│   │   ├── Overlay/DimmingOverlayWindow.swift
│   │   └── Protocols/SystemServices.swift
│   └── WindowDimmerApp/
│       ├── AppDelegate.swift
│       ├── WindowDimmerMain.swift
│       ├── Platform/
│       │   ├── AccessibilityWindowTracker.swift
│       │   ├── CGWindowListService.swift
│       │   └── CarbonHotKeyService.swift
│       └── UI/MenuBarPopoverView.swift
└── Tests/
    └── WindowDimmerCoreTests/
```

## License

MIT License — see [LICENSE](LICENSE).
