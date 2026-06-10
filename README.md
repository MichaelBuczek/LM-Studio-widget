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

## Run Locally

For local development, you can build and launch the app with:

```zsh
./scripts/run-local.sh
```

This generates the Xcode project, builds the Debug app into `.build/local`, and opens the app. The widget can then be added from the macOS widget gallery.

## Signing Notes

The project currently uses automatic Apple Development signing with these bundle IDs:

- `com.brainless.LMStudioStatus`
- `com.brainless.LMStudioStatus.widget`

This project is currently intended for local use and source sharing, not downloadable binary distribution. Before publishing a binary release or submitting to the Mac App Store, the signing, App Group provisioning, sandbox behavior, and distribution pipeline should be hardened.

## Runtime Behavior

- The app polls every 5 seconds while open.
- The app writes a normalized status snapshot to cache.
- The app requests WidgetKit timeline reloads after status changes.
- The widget reads cached status only; it does not run shell commands.
