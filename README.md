# LM Studio Status for macOS

Native macOS SwiftUI app plus WidgetKit desktop widget for monitoring local and remote LM Studio status via `lms ps --json`.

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

## Monitor a second Mac (read-only)

Run the app on the 128 GB MacBook Pro. Enter the neural MacBook's **existing SSH
alias or user@hostname** in the app and click Apply. Leave the field blank to
disable the second host. The setting is stored locally, not in LM Studio.

The same collector runs on each machine: local commands on the MacBook Pro and
fixed read-only commands via SSH on the neural MacBook. SSH requires existing
noninteractive authentication and a previously verified host key; it will not
prompt for a password or trust a new key. No SSH or LM Studio server setup is
performed by this app. If access is not already available, leave the second host
unconfigured until you have separately approved a suitable access method.

The official [LM Studio API changelog](https://lmstudio.ai/docs/developer/api-changelog)
documents generation status and queue counts in `lms ps --json`. The
[model-list REST API](https://lmstudio.ai/docs/developer/rest/list) provides model
inventory/configuration, not all these live metrics or macOS memory pressure.
The CLI's remote-host option cannot collect OS memory, so SSH reuses the local
CLI and macOS memory query without changing inference settings or adding an agent.

- Context allocation is the configured context window divided by the model's
  maximum supported window; it is **not** currently occupied tokens/KV cache.
  Missing context or queue data displays as unknown, not zero.
- Memory shows the OS-reported free percentage and the existing estimated
  pressure thresholds (below 10% critical, below 20% warning); this is not the
  Activity Monitor pressure graph. If unavailable, it is shown as unknown.
- Each host gets its own sample timestamp, models, queue and memory. A failed
  neural connection does not mark the local LM Studio instance unavailable.
  Each subprocess has a four-second timeout (plus a short termination grace).
  The app polls five seconds after the preceding collection finishes.
- Use the **medium** widget for both hosts (primary model per host, plus count of
  other loaded models). The small widget retains its local dial. The app lists
  all loaded LLMs for each host. WidgetKit reads only the shared cache; refresh
  timing is controlled by macOS, and data is not live when the app is closed.
- Existing model-control actions remain local-only; do not click Unload or Reset
  during read-only verification.

### Verification (on the MacBook Pro)

1. Confirm existing access, without modifying either inference server:
   ```zsh
   lms ps --json
   /usr/bin/memory_pressure
   ssh -o BatchMode=yes -o StrictHostKeyChecking=yes neural 'test -x "$HOME/.lmstudio/bin/lms" && "$HOME/.lmstudio/bin/lms" ps --json'
   ssh -o BatchMode=yes -o StrictHostKeyChecking=yes neural /usr/bin/memory_pressure
   ```
   Replace `neural` with the existing alias. If the CLI is installed elsewhere,
   use its actual absolute path. If SSH fails, do not change server settings
   as part of this test.
2. Run the fixture-only collector/serialization checks (no server access):
   ```zsh
   swiftc -parse-as-library Shared/LMStatusSnapshot.swift LMStudioStatus/LMStatusCollector.swift tests/StatusSmoke.swift -o /tmp/lm-status-smoke
   /tmp/lm-status-smoke
   ```
3. Build with `xcodegen generate` and `./scripts/run-local.sh` (or use Xcode).
   Verify the existing local view and enter the existing neural alias. Compare
   displayed status, context allocation, queues and memory to step 1. Observe
   normal existing inference traffic, without triggering additional requests.
4. Add the medium widget from the gallery; compare both host summaries with the
   app. Check that sample timestamps advance and that the small widget still works.
5. Enter a nonexistent SSH alias temporarily. Confirm neural status becomes
   unavailable, the local host continues updating, and no modal SSH prompt
   appears. Restore the original alias and check recovery. Clear the field to
   test the unconfigured state. No server shutdown is needed.
6. Upgrade with an existing v2 cache: the prior local snapshot should still
   decode; the next successful poll writes both hosts using the new envelope.
