# justStats — developer notes

Technical detail kept out of the [README](README.md).

## Build from source

Requires Xcode 26 or later.

```sh
git clone https://github.com/zanybaka/justStats.git
cd justStats
xcodebuild -project justStats.xcodeproj -scheme justStats -destination 'platform=macOS' build
```

Or open `justStats.xcodeproj` in Xcode and run. VS Code build/test/run tasks are in
`.vscode/tasks.json`.

## Tests

```sh
xcodebuild -project justStats.xcodeproj -scheme justStats -destination 'platform=macOS' \
  build test CODE_SIGNING_ALLOWED=NO
```

Unit tests only (logic, thresholds, scanners via protocol seams, view-model state,
cache). No real Spotlight or filesystem in tests. CI runs the same command on every
push (`.github/workflows/ci.yml`). Manual QA and accessibility checklists live in
[`docs/manual-qa-checklist.md`](docs/manual-qa-checklist.md) and
[`docs/manual-accessibility-test.md`](docs/manual-accessibility-test.md).

## Architecture

AppKit shell (`NSStatusItem` + `NSPopover`) hosting SwiftUI content. The first open shows Disks. Later opens restore the last tab until the app quits.

- **Icon tier** checks the boot volume with `statfs` every 30 seconds for the
  icon color. The same tick also requests a memory sample.
- **Memory** uses libproc and VM counters, with extra samples for pressure events
  and a two-second timer while the tab is visible. Both swap directions use
  the existing VM read and share the 30-minute pressure history.
  macOS hides the footprint of other users' processes from libproc, so System processes
  runs `/usr/bin/top` once a minute while the tab is visible.
  See TECHSPEC §15 and ADR-008.
- **Disk popover** reads volume details lazily when the popover opens (plus a
  manual Refresh), never on a timer. Internal volumes resolve synchronously; external
  and network volumes stream in off the main thread so a hung mount can't freeze the UI.
- **Category breakdown & largest files** use Spotlight (`NSMetadataQuery`), not a
  recursive walk. A cascading `kMDItemFSSize > floor` predicate keeps the largest-files
  query fast; sizes are then resolved to **on-disk (allocated)** bytes so sparse files
  (disk images, VM bundles) aren't overstated. Results are cached in memory for 5 minutes.
- **Network** reads interface counters once a second while the tab is visible.
  Expanding Interfaces requests connection metadata and sends a latency probe.
  Expanding Top processes starts nettop. Closing each section stops its work.
- The app keeps monitoring data in memory. Sparkle contacts the update feed and
  downloads releases. There is no telemetry.

For launch, background CPU, memory footprint and reopening measurements, see
[TECHSPEC §15](docs/techspec.md#15-memory-fr19).

Design docs: [`docs/prd.md`](docs/prd.md), [`docs/techspec.md`](docs/techspec.md),
[`docs/architecture-draft.md`](docs/architecture-draft.md), and the decision records in
[`ADR/`](ADR/).

## Repository layout

```
justStats/
  App/            AppKit lifecycle, status item, popover host
  Kit/            shared helpers (thresholds, byte formatting, layout)
  Modules/
    Disk/         enumeration, Spotlight scanners, cache, views
    Memory/       pressure, footprint history, local alerts and app actions
    Net/          throughput sampler (on Network only), network section, nettop processes
    Settings/     settings window, About section
    Updates/      SoftwareUpdating seam (see auto-update below)
justStatsTests/   XCTest unit tests
docs/             PRD, techspec, checklists, images
ADR/              architecture decision records
scripts/          package.sh (build the .zip), gatekeeper-spike.md
```

## Updates and packaging

Sparkle reads the update feed and public key from Info.plist. It verifies
each update archive against the EdDSA signature in [appcast.xml](appcast.xml).
See the [integration notes](justStats/Modules/Updates/README-sparkle-integration.md)
for key management.

Run `./scripts/package.sh` to build the Release app, include license notices,
apply an ad hoc code signature and produce `dist/justStats.zip`. Packaging
does not publish an update. Follow the [release checklist](docs/release-checklist.md)
to sign the archive with Sparkle, upload the release and publish the feed.
