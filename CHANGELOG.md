# Changelog

All notable changes to justStats are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **Memory** now lists **System processes**. See when WindowServer or another process
  outside your account holds a lot of memory. The list refreshes once a minute while the
  tab is open. (MEM-002)

### Changed

- The README now loads three screenshots instead of six. Each shows the same tab in light and dark mode side by side. (DOC-004)

## [1.3.0] - 2026-12-29

### Added

- **Memory** shows 30 minutes of pressure and swap activity. Compare free and
  available RAM, find the largest apps and see which grew fastest. Enable local
  alerts for critical pressure or sustained growth and send a test notification.
  Use an app's menu to show it, quit or confirm Force Quit. (MEM-001)

### Changed

- The panel remembers your last tab until quit. After closing, justStats asks
  macOS to reclaim unused pages and keeps cached disk results. (UX-022)
- The guide shows Disks, Network and Memory in light and dark mode. (DOC-003)

### Fixed

- Closing the panel interrupts Spotlight category calculations. Only files
  selected for a size check need a path lookup. (SCAN-010)

### Distribution

- Release 1.3.0 is build 13 for Apple silicon and macOS 15 or later. (REL-010)

## [1.2.2] - 2026-12-08

### Fixed

- Fixed the popover jumping on the first open after launch (UX-020). When the largest-files list
  was taller than the screen, AppKit placed the popover to the side of the status icon and
  snapped it back under the icon once the list shrank. The popover height is now capped to
  the room under the menu bar (the content scrolls past it), and hidden files no longer eat
  the visible slots, so the list no longer collapses from 15 rows to a handful when the final
  scan result lands. The footer stays pinned below the scrolling content.
- The Move-to-Trash confirmation in the largest-files list (UX-021) is now a separate panel with real
  buttons (bordered Cancel, filled red Move to Trash) that highlight on hover, instead of
  link-style text that did not look pressable.

## [1.2.1] - 2026-12-08

### Fixed

- ICON-006: fixed a runaway menu-bar icon redraw loop that could keep the app near a full CPU
  core: `NSStatusItem` replication emitted effective-appearance notifications, each
  notification reassigned freshly rendered images, and that reassignment triggered
  another replication pass. Rendering is now gated on an actual color-state or
  light/dark-variant change, with a regression test for spurious appearance
  notifications.

## [1.2.0] - 2026-11-25

### Added

- **Network tab in the popover** (NET-001…005, PRD FR18) — a Disks | Network switch
  under the header (the popover always opens on Disks); the Network tab shows live
  download/upload rates with a 3-minute sparkline and since-boot totals (with a Reset).
  Two independent lazy disclosures, Interfaces and Top processes, show the Wi-Fi network (name needs Location access, requested only on the
  first expand; without it the row shows the interface and a grant button), active
  tunnels with their own rates, inactive interfaces, Internet status with one ICMP
  latency echo, local IP, DNS servers, and the top apps by traffic (via `nettop`).
  No menu bar item and no public-IP lookup. Nothing network-related runs unless
  the Network tab is open: the sampler starts when the tab is selected and stops on
  switching back or closing the popover, and each disclosure's reads and `nettop` run
  only while it is expanded. See TECHSPEC §14.

### Fixed

- Fixed the same crash class in the category scanner (SCAN-009): releasing the
  scanner while one of its state-queue blocks was still running could run its
  teardown on that queue, and libdispatch aborted the app ("dispatch_sync called on
  queue already owned by current thread"). Its state now lives behind an unfair lock
  like the largest-files scanner's (SCAN-008), so teardown is safe from any thread.
  Covered by a regression test that reproduces the exact release path.

## [1.1.0] - 2026-11-21

### Added

- **Eject button on external and network volumes, with the holder named on refusal**
  (VOL-008, PRD FR17) — hover a volume row and press the eject glyph to unmount it (a
  multi-volume stick ejects whole, like Finder; the row leaves the list without reopening
  the popover). When macOS refuses, an inline panel names the volume and what is using
  it in plain words ("Spotlight indexing, usually releases in a minute or two", "Time
  Machine backup", or `process <name> (PID <n>)`) and offers **Retry** and **Force
  Eject** (behind a data-loss warning). Never shown on the boot volume or internal
  fixed disks. The holder comes from the DiskArbitration dissenter's PID — see
  `ADR/007-diskarbitration-eject-with-holder.md`; no admin rights needed.

### Changed

- **Read-only mounts no longer appear in the volume list** — mounted .dmg images and
  write-protected cards are filtered out: their free space can never change, so a stats
  row was noise. A volume is hidden only when the filesystem explicitly reports it
  read-only; read-write disk images such as sparsebundle backups stay visible.

### Fixed

- Fixed a crash in the largest-files scanner (SCAN-008): closing the largest-files
  view while a scan was in flight could run the scanner's teardown on its own state
  queue, and libdispatch aborted the app ("dispatch_sync called on queue already
  owned by current thread" — 10 crash reports on 2026-07-05). The scanner's state
  now lives behind an unfair lock (`OSAllocatedUnfairLock`) instead of queue
  confinement, so teardown is safe from any thread; ordering between scan/cancel
  operations is unchanged. Covered by a regression test that reproduces the exact
  release path.

## [1.0.0] - 2026-07-05

First public release — a native macOS menu bar disk monitor.

### Added

- **Menu bar status icon** colored by the boot volume's free space (green / yellow /
  red), with a distinct shape at the critical state and a VoiceOver label, refreshed
  by a lightweight ~30s timer (single `statfs`, ~0% idle CPU, ~10 MB).
- **Popover volume list** — internal disks render instantly; external and network
  volumes stream in without blocking, and a hung network mount can't freeze the UI.
- **Category breakdown** (System / Apps / Media / Other / Free) and a **largest files**
  list, both via Spotlight, sized by actual on-disk (allocated) bytes so sparse files
  (disk images, VM bundles) aren't overstated; results cached 5 minutes.
- **File actions** — Reveal in Finder, Move to Trash (inline confirm, recoverable),
  and Hide (remembered) on largest-file rows; sort by fullness; on-demand Refresh.
- **Settings** — warning/critical thresholds (GB or %), Launch at Login (`SMAppService`),
  About with version + GitHub link, Quit; opens with ⌘,.
- **Auto-update** via Sparkle (EdDSA-signed) — verified to install silently with no
  Gatekeeper re-block (see TECHSPEC §6); install by dragging to Applications in Finder.
- Native AppKit shell + SwiftUI content, appearance-adaptive (light/dark), accessible.

The detailed development history of the pre-1.0 milestones follows below.

## [0.3.1] - Unreleased

Correctness fixes (Phase 11), from feedback running the redesigned build.

### Fixed

- **Sizes now reflect actual disk usage** — the largest-files list and the category
  breakdown used a file's *logical* size, so sparse files (a `Docker.raw` disk image
  reads 345 GB logical but only 3.25 GB on disk; VM bundles similarly) appeared
  enormous and, because a `.raw` is Spotlight-typed as an image, inflated "Media" to
  hundreds of phantom gigabytes. Both now use the on-disk (allocated) size that
  Finder reports.
- **GitHub link** shows the actual GitHub mark again instead of a generic
  external-link square.

## [0.3.0] - Unreleased

Visual redesign (Phase 10), from feedback that the UI looked plain.

### Changed

- **Redesigned popover** — a denser, Stats-inspired look: appearance-adaptive
  segmented usage bars (rounded, on a track), volume rows as cards with a
  kind-tinted disk icon (internal / external / network) and a "running low" flag
  when free space is under the yellow threshold, largest-files rows with per-file
  SF Symbols and hover-revealed reveal/trash actions, a header (sort · refresh ·
  settings) and an integrated footer (version · GitHub · Quit). Fully adaptive to
  light and dark; the low-space cue is never color-only.

## [0.2.0] - Unreleased

Post-v1 UX pass (Phase 9), from feedback running the built app.

### Added

- **Settings → About** — the app version, a link to the GitHub repository, the MIT
  license line, and a **Quit justStats** control (a menu-bar app has no Dock or
  app-menu quit; ⌘Q also works via a Quit menu item).

### Changed

- **Largest-files scan is much faster** — a cascading size-floor Spotlight
  predicate (`kMDItemFSSize > floor`, 100 MB → 10 MB → 1 MB → 0) replaces gathering
  every indexed file, cutting a full-volume scan from ~17 s to ~0.3 s on a 500 GB
  disk, and removing the transient memory spike from holding hundreds of thousands
  of results.
- **Scan results are cached** — an in-memory cache (5-minute TTL) shows the last
  breakdown and largest-files list instantly on reopen and skips the Spotlight
  scan entirely while fresh; the Refresh button forces a re-scan. Volume free/used
  figures still refresh on every open.
- **Largest files appear progressively** — a running best-so-far list with a
  "Scanning… N found" caption replaces the blank spinner.

### Fixed

- De-flaked the Spotlight scanner lifecycle tests so they no longer time out under
  heavy CPU load (deterministic drain instead of a wall-clock wait).

## [0.1.0] - Unreleased

First feature-complete build: a native macOS menu bar app that monitors disk health.

### Added

- **Menu bar status icon** — colored disk-status icon reflecting the boot volume
  at a glance (green / yellow / red), with a shape change in addition to color so
  the state is distinguishable without relying on color alone, and a descriptive
  VoiceOver label.
- **Popover volume list** — click the icon to open an `NSPopover` with a SwiftUI
  volume list. Internal volumes appear immediately (streaming, internal-first);
  external and network volumes are enumerated asynchronously and appended without
  blocking the UI.
- **Per-volume category breakdown** — each volume shows a bar breakdown across
  System / Apps / Media / Other / Free.
- **Largest files** — per volume, a list of the largest files with quick actions:
  **Reveal in Finder** and **Move to Trash** (with an inline confirmation step
  before deleting).
- **Sort and refresh** — volumes are sorted by fullness; a **Refresh** action
  re-runs the scan on demand.
- **Settings window** — configurable warning/critical thresholds (by GB and by
  percentage) and **Launch at Login** (via `SMAppService`). Reachable via ⌘,.
- **Accessibility** — VoiceOver labels throughout and full keyboard navigation.
- **Auto-update seam** — a `SoftwareUpdating` protocol abstraction with a guarded
  `SparkleUpdaterController` and a manual integration guide. The shipped build
  wires the `NoopSoftwareUpdater` (Sparkle is not linked yet — see Limitations).

### Known limitations

- **Unsigned and unnotarized.** There is no Apple Developer ID backing this build,
  so Gatekeeper requires a right-click → **Open** on first launch. See the README
  install steps.
- **Auto-update is not active.** The Sparkle package is not yet linked into the
  build; the app ships the no-op updater. Enabling live updates requires adding the
  Sparkle Swift package — see
  `justStats/Modules/Updates/README-sparkle-integration.md`.
- **Performance numbers are self-measured.** NFR measurements were taken against
  justStats alone. A side-by-side comparison with exelban/stats was **not** run
  (Stats is not installed on the build machine) and remains a manual follow-up.

[1.3.0]: https://github.com/zanybaka/justStats/releases/tag/v1.3.0
[1.2.2]: https://github.com/zanybaka/justStats/releases/tag/v1.2.2
[1.2.1]: https://github.com/zanybaka/justStats/releases/tag/v1.2.1
[1.2.0]: https://github.com/zanybaka/justStats/releases/tag/v1.2.0
[1.1.0]: https://github.com/zanybaka/justStats/releases/tag/v1.1.0
[1.0.0]: https://github.com/zanybaka/justStats/releases/tag/v1.0.0
