# LM Studio Status for macOS

Native macOS SwiftUI app plus WidgetKit desktop widget for monitoring local LM Studio status via `lms ps --json`.

## Features

- Native macOS app target: `LMStudioStatus`
- WidgetKit extension target: `LMStudioStatusWidgetExtension`
- Small desktop widget with a compact model/status dial
- App view with memory and context dials
- LM Studio reachability, loaded model, model state, queue, parallelism, context usage, and memory pressure
- Polling collector that runs while the app is open
- Widget cache fallback for local development builds where App Group provisioning is unavailable

## Requirements

- macOS 14 or newer
- Xcode 16 or newer
- XcodeGen
- LM Studio command-line tool available as `lms`

Install XcodeGen with Homebrew:

```zsh
brew install xcodegen
```

## Build

Generate the Xcode project:

```zsh
xcodegen generate
```

Open the project:

```zsh
open LMStudioStatus.xcodeproj
```

Build and run the `LMStudioStatus` scheme. Add the widget from the macOS widget gallery after the app has launched once.

## Package

Create a local Release ZIP:

```zsh
./scripts/package-release.sh
```

The package is written to:

```text
dist/LMStudioStatus-macOS.zip
```

## Signing Notes

The project currently uses automatic Apple Development signing with these bundle IDs:

- `com.brainless.LMStudioStatus`
- `com.brainless.LMStudioStatus.widget`

For broad distribution outside your Mac, use a Developer ID distribution certificate and notarize the packaged app. The local development build is intended for your machine and may rely on the widget-container cache fallback when App Group provisioning is not available.

## Runtime Behavior

- The app polls every 5 seconds while open.
- The app writes a normalized status snapshot to cache.
- The app requests WidgetKit timeline reloads after status changes.
- The widget reads cached status only; it does not run shell commands.
