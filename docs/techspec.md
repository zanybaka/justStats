# TECHSPEC — justStats (macOS menu bar disk monitor)

Status: v1 build-complete (Phases 0-6 shipped; Phase 7 release QA in progress). Last updated: 2026-12-28. Traces to `docs/prd.md`.

## 1. Architecture Overview

Native macOS menu bar app, AppKit-based (not SwiftUI `MenuBarExtra`), mirroring the proven module structure of [exelban/stats](https://github.com/exelban/stats) (MIT), verified directly against its source rather than assumed.

```
justStats.app
├── App (AppKit lifecycle, NSStatusItem, NSPopover host)
├── Kit (shared helpers: extensions, formatting, UserDefaults wrapper — pattern borrowed from Stats' Kit)
└── Modules
    ├── Net (phase 18; sampler-on-open, see §14)
    ├── Memory (shared background tick and live tab, see §15)
    └── Disk
        ├── IconController   — cheap periodic boot-volume statfs → icon color
        ├── VolumeEnumerator — FileManager + DiskArbitration metadata (on-demand)
        ├── CategoryScanner  — Spotlight (NSMetadataQuery) category + largest-files (on-demand)
        └── FileActions      — Reveal in Finder / Move to Trash
```

**Why AppKit, not SwiftUI `MenuBarExtra`:** `NSStatusItem` + `NSPopover` gives full control over a dense, scrollable, interactive list (category bars, largest-files rows with action buttons) that `MenuBarExtra`'s popover model handles less predictably. It's also the exact shape of the reference project we're already borrowing patterns from.

**Refinement (per the installed `macos-app-design` skill, which defaults to "prefer SwiftUI, drop to AppKit only when needed"):** the AppKit choice is for the **shell** only — `NSStatusItem` creation, `.button`/`NSStatusBarButton`, and `NSPopover` lifecycle. The popover's actual **content** (volume rows, category bars, largest-files list) is a SwiftUI view tree hosted via `NSHostingView` inside that popover — matches the skill's own default (SwiftUI first) plus the real-world pattern already confirmed in the `multi.app` NSStatusItem article. Keep the AppKit↔SwiftUI bridging layer thin, per the skill's explicit rule ("if using AppKit, keep bridging layer thin and well-tested").

App archetype (per the skill's own taxonomy): **Menu-bar app** — "lives in menu bar, minimal UI." This means the skill's full "Mac Citizen" baseline (standard App/File/Edit/View/Window/Help menu, multi-window support) does **not** apply — those are for windowed archetypes. What still applies regardless of archetype: keyboard accessibility, VoiceOver labels, and Settings reachable via ⌘, (already covered by our separate Settings window, FR10–FR11).

## 2. Requirement → Decision Traceability

| PRD Requirement | Technical Decision |
|---|---|
| FR1 (icon color from boot volume) | `IconController` — lightweight background timer, single `statfs()` call on boot volume only. See §3. |
| FR2–FR5 (popover, internal-first, async external, per-row data) | `VolumeEnumerator` runs on popover open: `FileManager.default.mountedVolumeURLs` for the full list, internal volumes resolved and rendered first (synchronous, cheap), external/network volumes resolved on a background `DispatchQueue` and appended as they complete. |
| FR6 (category breakdown) | `CategoryScanner` — `NSMetadataQuery` (Spotlight) predicates per category, computed lazily on open. See §4. |
| FR7–FR8 (largest files, reveal/trash) | `CategoryScanner` largest-N query + `FileActions` using `NSWorkspace.activateFileViewerSelecting` (reveal) and `FileManager.trashItem(at:resultingItemURL:)` (trash — goes to Trash, not permanent delete). Confirmation alert required before `trashItem` call. |
| FR9 (sort by fullness) | Client-side sort on the already-fetched volume list; no extra data cost. |
| FR10 (configurable thresholds) | Plain `UserDefaults` keys: `redThresholdBytes`/`redThresholdPercent`, `yellowThresholdBytes`/`yellowThresholdPercent`, `thresholdMode` (`.absolute`/`.percentage`). No schema versioning (explicit simplicity call). |
| FR11 (launch at login) | `SMAppService.mainApp.register()` / `.unregister()` (macOS 13+ API) — no helper executable, unlike Stats' legacy pattern. See §5. |
| FR12 (Sparkle auto-update) | Sparkle framework, self-generated EdDSA key pair, `appcast.xml` served from `raw.githubusercontent.com` on the `main` branch, updated per release. Artifact: `.zip`. See §6. |
| FR13 (refresh model) | Two-tier: `IconController` timer (disk icon and memory) + lazy disk scans on popover open + manual "Refresh" button. See §3. |
| FR14 (reclaimable section) | `CleanupCatalog` — static table of `CleanupRule` values (id, name, detection, size probe, safety tier, action). `ReclaimableScanner` evaluates rules lazily on popover open, off the main thread, like the other scanners. See §12. |
| FR15 (Clean action) | `CleanupExecutor` — `.deleteDirectory(URL)` via `FileManager.removeItem` after the guard checks, or `.runCommand(AllowedCommand)` via `Process` with a fixed argv, timeout and no shell. See §12. |
| FR16 (AI prompt) | `AIPromptBuilder` — pure function producing the English prompt text from scanner output; copied with `NSPasteboard`. See §12. |
| FR17 (eject volume) | `VolumeEjecting` seam; production `DiskArbitrationVolumeEjector` (`DADiskUnmount` on the whole disk) names the refusing process via the dissenter PID. `VolumeListViewModel` holds per-volume `EjectState` and drops rows on `NSWorkspace.didUnmountNotification`. See §13. |
| FR19 (memory) | MemoryMonitor shares the disk timer and listens for pressure transitions. See §15. |
| NFR1–NFR4 (performance) | The disk and memory checks share one timer. Spotlight queries and full volume enumeration remain on demand. See §7 and §15. |

## 3. Refresh Model (resolved architecture question)

Two independent data tiers, deliberately decoupled because their cost profiles differ by orders of magnitude:

1. **Icon tier** (must be live without any click — PRD Goal 2): a single lightweight repeating timer (`Timer`/`DispatchSourceTimer`) calls `statfs()` on the boot volume only. The disk read takes less than a millisecond. Memory sampling shares this timer (§15). Interval: default 30s (tunable constant, not user-facing — no config UI for this, per PRD non-goal on configurable refresh interval).
2. **Popover tier** (full volume list, category breakdown, largest files): computed **only** when the popover opens, plus on explicit "Refresh" button press. No background polling for this tier at all.
   - Internal volumes: resolved synchronously (fast, local `statfs`) — render immediately.
   - External/network volumes: resolved on `DispatchQueue.global(qos: .utility)`, appended to the UI as each resolves — protects against a hung SMB mount blocking anything.
   - Category breakdown + largest files: `NSMetadataQuery` per volume, also off the main thread, streamed into the UI per volume as results arrive.

This resolves PRD's former open question ("should mount/unmount trigger an immediate refresh?") — **no dedicated mount/unmount listener in v1.** Opening the popover always re-enumerates current volumes, which is equivalent in practice and matches Stats' own verified approach (timer + re-enumerate, not `DARegisterDiskAppearedCallback` event subscriptions).

- **ADR-CANDIDATE: Split data into a "live, cheap, always-on" tier (icon) and a "lazy, expensive, on-demand" tier (popover contents), rather than one uniform background-refresh loop.**
  Context: PRD required both "icon glanceable without opening" and strict low CPU/memory NFRs; a single uniform poll loop would force a choice between staleness (long interval) and system load (short interval) for data that's expensive to compute (Spotlight queries).
  Alternatives considered: one interval driving everything (simpler, but forces the expensive Spotlight/enumeration work to run on a timer even when nobody's looking); full event-driven `DiskArbitration` mount/unmount subscription (more "real-time," but adds complexity Stats itself doesn't carry, for a benefit — instant mount detection — the user didn't ask for and popover-open already provides in practice).
  Chosen: two-tier split, confirmed with the user directly.
  Promoted to ADR: `ADR/002-two-tier-refresh-model.md` (Accepted).

## 4. Category Breakdown — Default Taxonomy (resolves PRD open question)

Concrete default mapping, computed via `NSMetadataQuery` scoped to the volume:

| Category | Query / method |
|---|---|
| Apps | `kMDItemContentType == 'com.apple.application-bundle'`, summed logical size. |
| Media | `kMDItemContentTypeTree` intersects `public.image`, `public.movie`, `public.audio`. |
| Free | `statfs` free bytes (not a Spotlight query). |
| System | **Residual**: `Total − Free − Apps − Media − Other`, clamped to ≥ 0. Avoids needing to positively classify every OS/cache/hidden file — matches the "large residual bucket" approach Finder's own "About This Mac → Storage" view uses. |
| Other | User-owned files not matching Apps or Media (documents, archives, code, etc.) via one additional Spotlight predicate scoped to `/Users/*`. |

This is a default, not exhaustively validated — flagged for adjustment once real data is seen during implementation (e.g., if "System" ends up absurdly large due to a missed bucket, or "Other" query is too expensive, simplify further).

**Degraded state:** if `NSMetadataQuery` returns no usable index for a volume (external/network drives are frequently unindexed), show "Not indexed — category breakdown unavailable" in that volume's row instead of a zero/misleading bar. No automatic fallback to a raw recursive scan (would violate NFR1–NFR4); if this proves insufficient in practice, an opt-in manual "scan anyway" action is a candidate for a later backlog item, not v1.

## 5. Launch at Login

`SMAppService.mainApp.register()` called from Settings toggle; `.unregister()` to disable. Status read via `SMAppService.mainApp.status`. No separate helper target, no embedded login-item executable — this **corrects** the PRD's original plan to reuse Stats' `LaunchAtLogin` module, made after reading Stats' actual source: that module is a legacy helper-executable pattern needed only for macOS versions older than our Sequoia-15+ baseline, so copying it would add unnecessary complexity here.

## 6. Distribution & Update Mechanism

- The package uses an ad hoc signature. For the first launch of a downloaded app, follow the [installation guide](../README.md#install).
- **Update framework:** Sparkle, with a self-generated EdDSA key pair (`generate_keys` tool from Sparkle) — public key embedded in `Info.plist`, private key kept outside the repo (never committed).
- **Appcast hosting:** `appcast.xml` committed to the repo, served via `https://raw.githubusercontent.com/<org>/justStats/main/appcast.xml`. Updated as part of the release process (manual step, documented in a release checklist).
- **Release artifact:** `.zip` of the `.app` bundle, attached to a GitHub Release; Sparkle points at the GitHub Release asset URL.
- **Gatekeeper × Sparkle upgrade — VERDICT: GO (with an install requirement).** Spike run 2026-07-05 (REL-002) on **macOS 15.7.5, Apple Silicon (arm64), Gatekeeper enabled** (`spctl --status` = assessments enabled). Built v0.0.1 + v0.0.2 (unsigned), served a local signed test appcast, installed v1, approved it via right-click → Open, and triggered the real Sparkle upgrade. Result: **the update installed and relaunched to 0.0.2 silently — no fresh Gatekeeper block, no re-prompt.** Evidence on the updated bundle: `com.apple.quarantine` is **absent** (Sparkle strips the quarantine xattr on the replacement bundle; only a benign `com.apple.provenance` remains). Note: `spctl -a -vvv` reports "rejected: no usable signature" — that is the *expected* static assessment for an unsigned app and is **not** a launch block; the operative runtime gate is the quarantine flag, which is gone. Silent Sparkle auto-update for the unsigned build is therefore **GO**.
  - **Install requirement uncovered by the spike (must be in the README):** the **first** Sparkle update only works if the user moved the app into `/Applications` **via a Finder drag**. A quarantined app launched from where it was extracted/copied (or copied with `ditto`/`cp` on the CLI) is subject to **App Translocation** (Gatekeeper path randomization) — it runs from a read-only randomized path, and Sparkle refuses to update it with *"justStats can't be updated if it's running from the location it was downloaded to."* Moving the app in Finder clears translocation; after that the silent-update path above works. This is a documentation/UX requirement, not a code change.
  - **Fallback (not needed — spike passed):** had the spike returned FAIL (a re-block), the plan was to keep Sparkle for *detection* only and point users to a manual `.zip` re-download. Retained here for the record; the proper long-term removal of all Gatekeeper friction is Developer ID signing + notarization, still out of scope for v1.

## 7. Performance, Reliability, Security

- **NFR1/NFR2 (CPU/memory):** the background timer now covers both disk and memory (§15). The original disk-only measurements below predate that change.

  **Pinned baseline — measured on Apple Silicon (2026-07-05).** Environment: Apple M1 Pro, macOS 15.7.5 (24G624), Xcode 26.3; a `-configuration Release` build (`CODE_SIGNING_ALLOWED=NO`), launched via `open`, left to idle, sampled with `ps -o %cpu,rss` and `top -l … -s 1` while nothing but the 30s icon timer was running (no popover opened, no Spotlight/enumeration work). The app is `LSUIElement`, so the pid was found with `pgrep -x justStats`.

  | NFR | Metric | Measured (idle) |
  |---|---|---|
  | NFR1 | Idle CPU | **≈ 0.0%.** Over a 34-sample, 1-second-interval window spanning a full 30s timer tick, 32 of 34 samples read 0.0%; the two nonzero samples were 0.2% and 0.1% (max 0.2%). `ps` reported a steady 0.0% across a full minute. |
  | NFR2 | Idle memory | **≈ 9.9 MB phys footprint** (`top` MEM/`rsize`, stable ~9.87–9.92 MB). `ps` RSS was ≈ 38–43 MB — that figure includes shared framework/dyld pages counted per-process and is expected to be larger than the phys footprint. Thread count: 4–5. |
  | NFR3 | Cold-launch perception | **≈ 0.12 s** from the `open` call to the process pid existing (best-effort wall-clock; the status item is created synchronously in `applicationDidFinishLaunching` immediately after process start — see below). This number includes `open`/`LaunchServices` and process-spawn overhead, so it is a loose upper bound on "time to status item", not a precise render timestamp. |

  These absolute numbers are consistent with the "one cheap `statfs` per 30s" design intent: idle CPU sits at 0.0% between ticks with only sub-0.3% momentary blips (the periodic statfs plus normal runloop wakeups), and there is no background Spotlight/enumeration activity when the popover is closed. Idle memory (~10 MB phys footprint) is small for an AppKit + SwiftUI-hosted menu-bar app.

  **Stats side-by-side comparison — MANUAL FOLLOW-UP, not done here.** exelban/stats is **not installed** on the measurement machine, so the PRD NFR1–NFR3 "≤ Stats disk-module footprint" comparison could **not** be run and no comparison numbers are recorded (deliberately not fabricated). To close the PRD open question, a human should install Stats with only its Disk module enabled on the same Mac and compare its idle CPU / idle memory against the justStats baseline above. On current evidence justStats' absolute idle footprint is already very low (idle CPU ≈ 0%), so the comparison is expected to pass, but it remains unverified until run.

  **Network section (NET-005) — measured 2026-11-22.** Same machine and OS as the pinned baseline (Apple M1 Pro, macOS 15.7.5 (24G624)), same method (`-configuration Release`, `CODE_SIGNING_ALLOWED=NO`, launched directly, 8 s settle, then `top -l 61 -s 1 -pid <pid>`; the first `top` sample is cumulative and dropped, leaving 60 one-second samples; popover never opened). A same-session A/B: the pre-network commit (`cebd2ef`) versus this change, one 60 s run each.

  | Build (popover closed) | CPU, 60 samples | MEM (`top`) | `footprint` | Threads |
  |---|---|---|---|---|
  | Before network (`cebd2ef`) | 59 × 0.0%, one 44.1% sample at the ~30 s mark (avg 0.74%) | 9.78–9.83 MB for 19 samples, 12 MB for the other 41 | 12 MB | 5–7 |
  | With network section | 59 × 0.0%, one 0.1% sample (avg 0.002%, max 0.1%) | 10 MB, flat across all 60 samples | 10 MB | 5–6 |
  | **Pinned baseline (2026-07-05)** | 32 of 34 samples 0.0%, max 0.2% | ≈ 9.9 MB | — | 4–5 |

  **Closed-popover delta: none attributable to the network section.** The new build sits at the baseline's numbers (idle CPU 0.0% in 59 of 60 samples, the one exception 0.1% against the baseline's 0.2% max; 10 MB footprint against 9.9 MB pinned). By construction nothing network-related exists while the popover is closed: no sampler timer, no `nettop`, no CoreWLAN/Location access (`NetSamplerTests.testNoTimerExistsOrFiresUntilStart`, coordinator spy). Caveat, stated plainly: the *pre-network* build showed one 44.1% sample and a 12 MB footprint in this run; that is a transient of the unchanged baseline code (it appears in the build without the net module, near the 30 s mark, not reproduced in the second run), so the A/B is "within run-to-run noise", not "the new build is leaner". n = 1 run per build.

  **Open-popover cost (NET-006) — measured 2026-11-22.** Same machine, OS and method as above (Release, direct launch, 9 s settle, `top -l 61 -s 1`, first sample dropped, 60 samples per run). The popover cannot be clicked headlessly here, so a *throwaway local patch, not in the repository*, made the app open its own popover 3 s after launch (`JS_DEBUG_STATE` = `disks` | `net` | `net-expanded`, the last also expanding Interfaces and Top processes); the measured code is otherwise `main`. Runs were left untouched (any outside click closes the popover).

  | State | Runs | CPU avg / max (60 samples) | Footprint (`footprint`) |
  |---|---|---|---|
  | Closed, before network (`cebd2ef`) | 3 | 0.00–0.02% / 0.1–0.5% (55–58 of 60 samples 0.0%) | 10–11 MB |
  | Closed, with network section | 3 | 0.00–0.02% / 0.1–0.4% (56–59 of 60 samples 0.0%) | 9.9–11 MB |
  | Open on **Disks** (the default) | 2 | 0.00–0.01% / 0.1–0.3% | 24–25 MB |
  | Open on **Network**, both disclosures collapsed | 2 | **0.98–1.01%** / 1.4–1.5% (no 0.0% sample) | 32–33 MB |
  | Open on **Network**, Interfaces + Top processes expanded | 2 | **1.37–1.51%** / 2.7–2.9% (no 0.0% sample) | 33–34 MB |

  **Reading.** (1) The closed popover is unchanged by the network section: six runs, all within the baseline's noise. The 44.1% sample seen once in the pre-network build did **not** reproduce in any of the six closed runs; it stays unexplained noise of the unchanged baseline code. (2) The default Disks tab costs nothing extra (0.0%); opening any popover raises the footprint to ≈ 24–25 MB. (3) **The Network tab is not free while it is on screen: ≈ 1% of one core with both disclosures collapsed, ≈ 1.4–1.5% expanded, and ≈ +8 MB footprint** — far above the ≈ 0.04% the sampler tick alone costs, so the cost is the once-per-second SwiftUI re-render, not the sysctl read (the sampler publishes four properties per tick). This is within the PRD's ~1% idle bar for the expanded state only barely, and it exists only while the Network tab is open. NET-008 investigated it (2026-11-22): a 8 s `sample` of the app on the Network tab shows the main thread busy ≈ 38 ms of 8 s (≈ 0.5%), dominated by SwiftUI stack layout (`sizeThatFits`, driven by the hosting controller's `.preferredContentSize` re-measure after each state change) and body updates, not by the sysctl read, the Canvas sparkline or number formatting. Two cheap fixes were tried and measured on the same method (publish the sampler state as one value per tick instead of four properties; fixed-width value columns so the changing texts keep a constant size) and made **no measurable difference** (1.00–1.06% collapsed, 1.50–1.53% expanded, two runs each), so they were reverted. The remaining lever is the popover's dynamic-height sizing, which is not worth removing for a cost that exists only while the Network tab is open.

  Component costs, measured separately:
  - **`nettop` pass** (`-P -L 1 -n -k …`, 20 passes, the real argument list): **10.7 ms CPU per pass** (user+sys), 10–18 ms wall (avg 12), 4.7 MB peak RSS for the child, 1.4 KB of CSV. At the 4 s interval that is **≈ 0.27% of one core on average**, as a burst of ≈ 11 ms every 4 s; the child exists only for that pass.
  - **Sampler tick** (sysctl `NET_RT_IFLIST2` read of 23 interfaces + `NetThroughputEngine.ingest`, 5000 ticks, in the *Debug* unit-test build, so an upper bound): **≈ 405 µs CPU per tick**, i.e. ≈ 0.04% of one core at 1 Hz — the data path is cheap; the open-popover table above shows the UI redraw dominates.
  - **ICMP echo + metadata read:** once per expand/Refresh; the echo has a 2 s timeout and measured 10 ms round trip on this network; the CoreWLAN/SystemConfiguration reads are one-shot.

- **NFR3 (launch time):** `NSStatusItem` creation and icon rendering happen at app launch before any Spotlight/enumeration work — nothing blocks icon appearance. The status item and its first `statfs`-driven icon refresh are created synchronously in `applicationDidFinishLaunching` (see `justStats/App/AppDelegate.swift`) before the popover/enumeration seams are wired, so the glanceable icon is present as soon as the process is up (measured cold-launch-to-pid ≈ 0.12 s above). A precise on-screen "status item visible" timestamp requires a GUI/accessibility observation and is a manual follow-up.
- **Reliability — external/network volumes:** all `statfs`/Spotlight calls for non-internal volumes run off the main thread (`DispatchQueue.global(qos: .utility)`); a hung SMB mount can only delay that specific row's data, never the popover's initial render or the internal-disk rows.
- **Security — Full Disk Access:** requested **lazily**, not at first launch. The app attempts Spotlight/category queries normally; if a volume's results come back empty/incomplete in a way consistent with a permissions block, the popover shows an inline notice ("Grant Full Disk Access for complete data") with a button opening `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles` directly.
- **Security — Move to Trash:** uses `FileManager.trashItem(at:resultingItemURL:)` (recoverable via macOS Trash, never `removeItem` / permanent delete), gated by an inline confirmation dialog before the call (PRD FR8).
- **Security — Eject:** unmounting uses DiskArbitration with the current user's rights (no sudo, no helper, no shell, no `lsof`). Force Eject is a second explicit tap after a data-loss warning (PRD FR17). Process names/PIDs of other programs are shown in the UI only, never logged or sent anywhere.
- **Data at rest:** no telemetry, no network calls except Sparkle's update check and GitHub Release asset download, plus the single ICMP echo behind the network section's expanded "Internet" row (§14: one echo per expand or Refresh, never periodic, no public-IP lookup) — nothing else leaves the machine.

## 8. UI/Layout Notes (grounded in verified sources, not invented)

Sourced from two places only: (a) a technical article on `NSStatusItem` that directly quotes Apple's HIG (Apple's own HIG pages are JS-rendered and could not be fetched as text — flagged, not substituted with invented content), and (b) exelban/stats' actual `Modules/Disk/popup.swift` source, read directly.

**Hard API constraints (verified, not a design choice):**
- Menu bar status items are a fixed **24pt tall**; only width is flexible (`NSStatusItem.variableLength`).
- The `NSStatusItem.view` property has been **deprecated since macOS 10.14** — only `.button` (`NSStatusBarButton`) is viable. This is the entry point for icon rendering and popover attachment.
- Standard menu bar icons use **template images** (black + transparent; macOS auto-adapts them to light/dark mode and the highlighted state). **This does not work for FR1**, which requires an actual green/yellow/red icon — a real color can't be a template image. Consequence: the icon must be a non-template `NSImage`, and light/dark-mode + highlighted-state appearance must be handled explicitly in code (not automatic) — e.g., render two icon variants (normal/highlighted) per color state, similar to how colored menu-bar indicators (e.g., battery icon) already do this in practice. Flagging as a real implementation detail, not a nice-to-have.
- Apple's HIG explicitly says **"avoid relying on the presence of menu bar extras"** (quoted from the sourced article) — i.e., HIG's default position is that core functionality shouldn't live *only* in the menu bar. justStats is a menu-bar-only utility by design (PRD Goal 1), same accepted trade-off every comparable app in this space makes (Stats, iStat Menus, diskbar.app all have no meaningful window/Dock-icon alternative either) — noted as a known, deliberate deviation from HIG's general preference, not an oversight.

**Structural precedent from Stats' actual popup code (`Modules/Disk/popup.swift`):**
- Popup content is a single vertical `NSStackView` (`orientation = .vertical`), fixed popup **width** as a shared constant, **height computed dynamically** from summed subview heights (`recalculateHeight()`), resized on content change rather than fixed up front.
- Each volume is one row inside that stack; a secondary list section (in their case, top-N I/O-heavy processes) is appended **below** the volume rows, with a configurable row count and a computed height per row.

**Applying this to justStats' popover (structure, not visual polish):**
1. Vertical `NSStackView`, dynamic height (matches Stats' own approach) — avoids guessing a fixed popup size that won't fit varying volume counts.
2. One row per volume (internal rows populate first, external/network rows appended below as they resolve — per §3), each row containing: name, total/used/free (FR5), and the category breakdown bar (FR6) inline in the same row — mirrors diskbar.app's single-row-per-volume layout rather than a separate screen per volume.
3. A "largest files" section **below the volume rows**, scoped to the currently-relevant volume (structurally identical to Stats' below-the-list processes section) — top-N rows, each with Reveal/Trash actions (FR7–FR8) and an inline delete-confirmation state rather than a separate modal, to stay consistent with Stats' compact-popup precedent.
4. A settings-gear affordance (opens the separate Settings window, FR10–FR11) — a standard, low-risk placement (top-right corner of the popup), not specified further here.
5. **Height budget (UX-020).** The popover content is never taller than the room under the menu bar: `PopoverController` sets `PopoverLayout.maxContentHeight` (the status item screen's `visibleFrame.height` minus 40 pt) before each open, and `VolumeListView` is a `ScrollView` (header, tabs, volume rows, largest files) over a pinned footer, so a long list scrolls instead of growing. Reason: a popover taller than that space is placed beside the status icon by AppKit and snaps back under it when the content later shrinks — the first-open jump seen with a cold largest-files cache (also the likely cause of the cancelled NET-007). The largest-files scan asks for the default limit plus one slot per hidden path (UX-015), and the visible list is capped at the default limit after the hidden filter, so hidden rows never shrink the list between a progressive partial and the final result.
6. The inline Move-to-Trash confirmation (point 3) is its own panel on a separate line under the row, with a bordered Cancel and a filled red destructive button (UX-021), the same affordance rule as the eject panel (§13).

**Explicitly not decided here (real open item, not filled in with invented specifics):** exact spacing/padding values and typography beyond "use system text styles and default spacing" (the skill's own rule) — these remain a deferred, iterative design pass during implementation (per PRD Assumptions), now at least working from a structurally grounded skeleton instead of a blank page.

**Two corrections from the installed `macos-app-design` skill, both substantive:**

1. **Liquid Glass is out of scope for v1.** It's Apple's new material system introduced with **macOS Tahoe 26**, not available on our Sequoia-15+ baseline. (This also explains why diskbar.app itself requires macOS 26+ — it's likely built around this exact material.) v1 uses standard system materials/vibrancy, which render correctly across the whole 15–26 range without any conditional code. Revisit Liquid Glass only if/when the OS baseline is raised — explicit non-goal for now, not an oversight.
2. **Icon color must not be the only signal (accessibility rule: "don't encode meaning by color alone").** FR1 as written relies solely on hue (green/yellow/red) — this excludes colorblind users and provides nothing for VoiceOver. Concrete fix: pair the color with (a) a distinct glyph/shape change at the red/critical state (e.g., an exclamation badge or a visibly different icon fill, not just a color swap) and (b) an accessibility label on the status item (`NSStatusBarButton.setAccessibilityLabel`, e.g. "Disk status: critical, 8 GB free") so VoiceOver announces the actual state, not just an unnamed colored icon. Added as a correction to FR1 in the PRD (color-only was the original gap).

**Iconography:** prefer **SF Symbols** for in-popover icons (gear for Settings, trash/Finder-reveal glyphs) per the skill's guidance ("use SF Symbols for system concepts, only design custom symbols when domain requires"). The colored status-bar icon itself is the one deliberately custom element (SF Symbols don't natively support arbitrary per-state fill colors the way we need for the traffic-light indicator), built as described above (non-template image, explicit light/dark + highlighted variants, now also with the redundant non-color cue from point 2).

## 9. Verification Strategy

- **Unit tests (XCTest):** pure logic only — used/free/percentage math, threshold → color mapping (absolute and percentage modes), category-residual math (`System` clamp-to-zero edge case), largest-files sort/truncation. No UI automation (`XCUITest` against `NSStatusItem`/`NSPopover` is fragile and explicitly out of scope, confirmed with the user).
- **CI:** GitHub Actions — build + run unit tests on every push/PR. No release automation in this pipeline yet (release/appcast update stays a manual, documented step per §6).
- **Manual QA checklist (pre-release, minimum set):**
  1. Cold launch — icon appears immediately, correct color for current boot-volume free space.
  2. Open popover — internal disks appear first with no visible delay.
  3. Attach an external (USB) volume — appears in the list without blocking the rest of the UI.
  4. Simulate/mock a disconnected or slow network volume — popover still renders internal + external rows without freezing.
  5. Volume with abundant free space → green icon; force free space under yellow/red thresholds (or lower thresholds in Settings) → icon color updates within one timer tick.
  6. Largest-files → Reveal in Finder opens the correct file; Move to Trash prompts for confirmation and actually moves the file to Trash (verify recoverability).
  7. Toggle Launch at Login on/off, log out/in, confirm actual behavior matches the toggle.
  8. Volume without Full Disk Access granted → degraded notice shown, granting access and reopening resolves it.
  9. VoiceOver on → status item announces actual disk state (not just "button"); every popover control (rows, Reveal, Trash, Refresh, Settings gear) is reachable and operable via keyboard alone.

## 10. Assumptions & Open Questions Carried Forward

- Exact idle CPU/memory numbers: measured and pinned in §7 (2026-07-05, Apple Silicon — idle CPU ≈ 0.0%, idle memory ≈ 9.9 MB phys footprint). Remaining open item: the side-by-side comparison against a real exelban/stats install, which is a manual follow-up (Stats is not installed on the measurement machine).
- Category taxonomy (§4) is a first-pass default, expected to be refined once real volumes are tested.
- Whether an opt-in manual raw-scan fallback is needed for unindexed volumes: deferred, default is to only show the degraded state in v1.
- Non-template colored icon needs explicit normal/highlighted (and possibly light/dark) variants handled in code, since macOS's automatic template-image adaptation doesn't apply to a real-color icon (see §8) — needs a concrete implementation pass, not fully specified here.

## 11. ADR-Candidate Summary (see also `docs/prd.md`)

- Native AppKit (`NSStatusItem`/`NSPopover`) over SwiftUI `MenuBarExtra` — §1. Promoted to ADR: `ADR/001-native-appkit-shell-swiftui-content.md` (Accepted).
- Two-tier refresh model (live icon timer vs. lazy on-demand popover compute) — §3. Promoted to ADR: `ADR/002-two-tier-refresh-model.md` (Accepted).
- Spotlight-based category/largest-files computation, with explicit degraded state instead of raw-scan fallback — §4 (refines PRD's original ADR-CANDIDATE). Promoted to ADR: `ADR/003-spotlight-based-scanning.md` (Accepted).
- Sparkle auto-update with a self-managed EdDSA key, no Apple notarization/Developer ID — §6. Promoted to ADR: `ADR/004-sparkle-without-notarization.md` (Accepted).
- `SMAppService` for launch-at-login instead of reusing Stats' legacy helper-executable pattern — §5 (corrects PRD's original ADR-CANDIDATE after source inspection). Promoted to ADR: `ADR/005-smappservice-launch-at-login.md` (Accepted).
- Mirror Stats' `Kit`/`Modules` structural pattern for the module boundary, without adopting its `DiskArbitration`-as-event-source approach (Stats itself doesn't use it that way either) — §1, §3.
- Eject with holder naming via the DiskArbitration dissenter PID (resolved at runtime), no `lsof`/sudo — §13. Promoted to ADR: `ADR/007-diskarbitration-eject-with-holder.md` (Accepted).
- Rule-catalog cleanup (directory delete + allowlisted commands, no heuristics, no AI) — §12. Promoted to ADR: `ADR/006-rule-catalog-cleanup.md` (Deferred 2026-11-21).

## 12. Reclaimable Space Cleanup (FR14–FR16)

> Deferred 2026-11-21 (owner decision): cleanup moves to the separate macos-cleanup
> app; justStats stays statistics-only. FR14–FR16 and the backlog branch ADR-004 +
> CLEAN-001…006 are deferred with it. This section stays as the design reference the
> cleanup app can build on.

### 12.1 Rule model

```swift
struct CleanupRule {
    let id: String              // stable, e.g. "vscode-shipit"
    let title: String
    let detect: Detection       // .path(URL) | .tool(binary: String, probe: AllowedCommand)
    let tier: SafetyTier        // .green (one-click) | .yellow (explain only)
    let action: CleanupAction   // .deleteDirectory(URL) | .runCommand(AllowedCommand)
    let guardrail: Guardrail?   // e.g. .processNotRunning("Visual Studio Code")
    let note: String            // shown in the confirmation
}
```

- Rules are data in one file. Adding a rule never touches executor logic.
- Initial catalog (all green unless noted): VS Code ShipIt leftovers (`~/Library/Caches/com.microsoft.VSCode.ShipIt`), uv cache (`uv cache prune`), npm cache (`npm cache clean --force`), Homebrew cache (`brew cleanup`), Docker (`docker system prune -a -f`, requires a running daemon), Xcode DerivedData. Yellow, explain-only: Hugging Face model cache (`~/.cache/huggingface`), app VM bundles.
- Sizes come from a bounded directory-size walk (allocated size, consistent with UX-010/UX-011) or the tool's own report; results are cached with the existing TTL cache (UX-002).

### 12.2 Execution safety

- No shell. Commands are fixed argv arrays from the `AllowedCommand` enum; user data never reaches argv.
- `deleteDirectory` only accepts a URL that equals a rule's declared path after standardizing; symlinks are not followed; the path must be inside the user's home and must not be the home itself.
- A rule with a guardrail refuses to run while the guarded process is running and says why in the row.
- Every action needs the inline confirmation (same pattern as ACT-002), is keyboard- and VoiceOver-operable, and reports bytes freed measured before/after.

### 12.3 AI prompt

`AIPromptBuilder` output (English) has four parts: (1) role and hard rules — analysis is read-only first, report before proposing, never delete without explicit confirmation, never run `rm -rf` on a variable or home-level path, measure with allocated size and beware symlink double counting, check last-used time before calling something stale; (2) the machine facts the app already knows — volume, total/free, category breakdown, largest files (paths); (3) what the catalog already offered and what was cleaned; (4) the ask — find the next biggest safe wins and list them with size, last-used date and how to reverse.

The preview dialog shows the full text before it is copied; file paths in the prompt are the only personal data and nothing leaves the Mac unless the user pastes it.

## 13. Volume Eject (FR17)

**UI.** External and network volume rows (and `.unavailable` deferred rows — a hung share is the mount most worth unmounting) show an eject glyph button (`HoverFillButtonStyle`, revealed on row hover). It is never offered on the boot volume — checked by path `/`, so macOS booted from an external SSD is covered too — nor on internal fixed disks or `.pending` rows (`VolumeListViewModel.Row.isEjectable`). The panel under a row follows the Move-to-Trash inline-confirmation pattern (§8), not a modal.

**State machine** (`VolumeListViewModel.EjectState`, per mount URL): idle → `.ejecting` → success (row removed) | `.refused(message)` | `.failed(message)`. From `.refused`: Retry re-issues the plain unmount; Force Eject → `.confirmingForce` (shows the data-loss warning) → second tap re-issues with the force option. A late completion for a state that is no longer `.ejecting` is dropped; state survives Refresh for rows that still exist.

**Removal.** The model observes `NSWorkspace.didUnmountNotification` (through an injected `NotificationCenter`) while the popover is open and drops the row for each unmounted URL — so every volume of an ejected multi-volume stick leaves the list, and a volume ejected from Finder disappears too. The observer is removed in `invalidate()`.

**Seam: `VolumeEjecting`** — `eject(volumeAt:force:completion:)` delivering `EjectResult` (`success` | `refused(holder:)` | `failed(reason:)`) on the main queue. Mockable like `VolumeInfoProviding` (`MockVolumeEjector`); the view model never touches DiskArbitration.

**Production: `DiskArbitrationVolumeEjector`.**
- The volume's `DADisk` comes from `DADiskCreateFromVolumePath`; `DADiskCopyWholeDisk` + `kDADiskUnmountOptionWhole` unmounts every volume on the physical disk, like Finder; `kDADiskUnmountOptionForce` is added for Force Eject. After a successful unmount a best-effort `DADiskEject` powers the media off. Callbacks run on a private queue (`QueueLabels.volumeEject`) and complete on main.
- **Holder.** On dissent the status is `EBUSY` (observed `0xc010`, no status string). The holder PID comes from `DADissenterGetProcessID`: exported by the DiskArbitration framework (present in its `.tbd`) but **not in the public headers**, so it is resolved with `dlsym` at first use; if absent, the refusal reads "a program is using it". Verified on macOS 15.7.5 / SDK 26.2 with a real mounted image held by a process: the PID matches `diskutil unmount`'s "dissented by PID …".
- **Process name.** `proc_name` returns nothing for other users' processes (it is empty for `mds_stores`, the usual holder), so the name falls back to `sysctl(kern.proc.pid)` `p_comm`, which any user can read.
- **Network mounts** have no DiskArbitration disk: plain eject uses `FileManager.unmountVolume(at:options:)`, Force uses `unmount(2)` with `MNT_FORCE`. These paths name no holder (a busy network volume reads "a program is using it"). Not exercised against a real SMB/NFS share in this task.
- **Which sibling refused.** On a multi-volume stick the dissenter does not say which volume's holder dissented; the message names the volume the user pressed Eject on plus the holder.

**Holder phrases** (`EjectMessages.knownHolderPhrases`, English only): `mds_stores` → Spotlight indexing, usually releases in a minute or two; `rsync` → file copy in progress; `backupd` → Time Machine backup; `Finder` → Finder has this disk or its files open; `photoanalysisd` → Photos analyzing. Anything else: `process <name> (PID <n>)`.

**Spotlight hint.** When the holder is `mds_stores` (`EjectMessages.lowRiskForceHolders`), the refusal panel adds a line saying Force Eject is safe here (Spotlight only writes its own index on the disk), and the force warning says so instead of the generic data-loss text. Every other holder, known or not, keeps the generic warning.

**Timing.** A busy volume takes about 11 s to refuse (measured), so the row shows an "Ejecting…" spinner for that long.

- **ADR-CANDIDATE: Eject via DiskArbitration `DADiskUnmount`, naming the holder through the dissenter's process ID (resolved at runtime, no `lsof`/sudo).** Promoted to ADR: `ADR/007-diskarbitration-eject-with-holder.md` (Accepted). Rationale and alternatives: `docs/prd.md`.

## 14. Network Monitoring (NET-001…005, phase 18)

Owner decisions of 2026-11-21: **no menu bar item**; the section lives in the existing disk popover, as a **Network tab** (tab switch under the header, with Disks selected on first open and session restoration per FR20); **no public-IP row**; **no network-related work while the popover is closed**. Source mechanics were verified against exelban/stats `Modules/Net/readers.swift` (MIT, read 2026-11-21).

**Two-tier note (ADR-002).** The net module keeps the two-tier shape with *sampler-on-open as its only live tier*: there is no icon-tier equivalent, so nothing network-related exists at launch or at idle. `NetSampler` is created idle by `VolumeListPopoverCoordinator`; its timer is created in `start()` when the Network tab is selected (`NetworkSectionViewModel.activate()` via `PopoverTabsModel.select`) and cancelled in `stop()` when the user leaves Network or the popover closes (`popoverDidClose`, every close route). The two disclosures — **Interfaces** and **Top processes**, expanded independently — are a third, lazier level: nothing is read until the respective disclosure is expanded, and all of it stops on collapse, tab switch or popover close.

### 14.1 Layout (`justStats/Modules/Net/`)

| File | Role |
|---|---|
| `NetCounters.swift` | `InterfaceCounters`, the `NetCounterSource` seam, `NetInterfaceKind` (name-prefix filter), `SysctlNetCounterSource` (thin sysctl layer) |
| `NetThroughputEngine.swift` | Pure core: delta, clamp, plausibility cutoff, physical/virtual split, since-boot totals, reset offset |
| `NetSampler.swift` | `RingBuffer` (180 samples), `NetTickScheduling` seam (real `Timer`), `NetworkSampling` lifecycle protocol, `NetSampler` |
| `NetworkCardContent.swift`, `NetworkSectionView.swift`, `NetworkSectionViewModel.swift` | Card, sparkline, the two disclosures, `PopoverTabsModel`; pure state → content mapping (pattern of `VolumeRowView.Content`) |
| `NetworkMetadata.swift`, `NetworkDetails.swift` | Wi-Fi / local IP / DNS / ICMP / Location seams and production implementations; details state mapping and `NetworkDetailsModel` |
| `NettopParser.swift`, `ProcessTraffic.swift` | nettop CSV parser, process runner, ranking, `ProcessTrafficModel` |

### 14.2 Sampler (NET-001)

- **Counters:** `sysctl([CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0])`, parsing `RTM_IFINFO2` (`if_msghdr2`) for the 64-bit `ifi_ibytes` / `ifi_obytes`, plus `ifi_baudrate` and `IFF_UP|IFF_RUNNING`. One read costs microseconds and touches no network.
- **Rates** are deltas against the previous totals divided by the measured elapsed time, clamped to ≥ 0 (counter reset). A one-shot jump above `baudrate / 8 × elapsed × 1.5` (fixed 5 GB/s cap when the driver reports no link rate) is zeroed rather than plotted, as in Stats.
- **Physical vs virtual:** names starting `utun ipsec ppp tun tap gif stf wg` are virtual — they keep their own counters and rows and are never merged into the physical aggregate. `lo*` is loopback and excluded from both. Headline rates and since-boot totals cover physical interfaces only.
- **Totals:** since-boot totals are the sum of the monotonic physical counters (no accumulation work). Reset stores an offset (in memory; a reboot restarts the counters, and an interface that disappears can lower the sum, in which case the offset is rebased so the total never goes negative).
- **Baseline:** `start()` takes one baseline read (so totals show immediately); the first rate needs a second read one second later. `stop()` clears the ring buffer and forgets the previous counters so a reopen minutes later never produces one giant rate or a chart with a gap. The chart plots real samples only — an empty buffer renders an explicit empty track.

### 14.3 Expanded details (NET-003)

- **Wi-Fi:** CoreWLAN (`CWWiFiClient.shared().interface()`): SSID, channel, RSSI. **SSID needs Location authorization on modern macOS**, so Location is requested lazily on the *first expand* (never at launch; `NSLocationWhenInUseUsageDescription` in `Info.plist`), following the SCAN-006 Full Disk Access pattern: without the permission the row shows the interface name (plus channel/RSSI when CoreWLAN returns them) and a bordered grant button — the system prompt while undetermined, the `Privacy_LocationServices` pane once denied. It never blocks. The app never reads the device location.
- **Rates per interface:** the Wi-Fi row shows its own live down/up rate; other wired `en*` links that have carried traffic get a row with rates. **Tunnels:** virtual interfaces carrying traffic right now get rows with their own rates; tunnels that are up but idle (the system `utun*` ones) collapse into one muted `Idle tunnels: …` line. **Down interfaces:** one muted line (`Inactive: en1, en2 …`), never polled.
- **Connection rows:** Internet (one ICMP echo, below), Local IP (System Configuration `State:/Network/Global/IPv4` → primary interface address), DNS servers (`State:/Network/Global/DNS`). No public-IP row, ever.
- **ICMP:** one echo request to 1.1.1.1 over an unprivileged `SOCK_DGRAM`/`IPPROTO_ICMP` socket (no root, no helper, 2 s timeout). Exactly one per expand or Refresh; no periodic ping. This is the only network request the module makes (`NetworkModuleSurfaceTests` scans the module sources for any other network API).
- **Threading:** metadata read and echo run off-main (`Task.detached(priority: .utility)`) and are generation-guarded: collapse/close invalidates the generation, a cancelled expand never sends the echo, and a late result is never published.

### 14.4 Top processes (NET-004)

While — and only while — the Top processes disclosure is expanded, the Network tab is shown **and** the popover is open, `ProcessTrafficModel` runs `/usr/bin/nettop -P -L 1 -n -k <excluded columns>` (env `NSUnbufferedIO=YES`, 5 s timeout) every 4 s. Cancelling the loop (collapse, tab switch or close) terminates the process immediately. The CSV is parsed header-driven (`name.pid`, `bytes_in`, `bytes_out`, quoting honoured); rates are deltas between consecutive passes (first pass shows "Measuring…"), friendly names come from `NSRunningApplication`, rows are ranked by `max(down, up)` and truncated to 5. A missing/failing/timed-out nettop or unparsable output shows a single muted notice and is retried on the next interval silently (no logging). nettop is the only heavyweight piece of the module, which is why it sits in the most lazy corner.

### 14.5 Verification

Unit tests: `NetThroughputTests` (delta/clamp/cutoff/filter/totals/reset, no timer before `start()`), `NetworkSectionTests` (card mapping loaded/empty/reset, chart honesty, coordinator start-on-open/stop-on-close spy, expand/collapse/close spawn-and-terminate spies, one metadata read + one echo per expand/Refresh), `NetworkDetailsTests` (permission → row mapping, down-interface row, lazy Location, cancellation, network-API surface scan), `NettopTests` (parser fixtures, ranking, rates, failure path). SwiftUI's accessibility tree is not materialised without a live AX client, so — as in `RowAccessibilityLabelTests` — the label sources (`NetworkCardContent.accessibilitySummary`, `NetworkDisclosureContent`) are asserted instead of walking the view tree; the visual pass (light/dark; collapsed, expanded, Location-denied, empty-buffer) was rendered through `NSHostingView` to PNG.

## 15. Memory (FR19)

[ADR-008](../ADR/008-monitor-memory-on-icon-ticks.md) extends the live tier of ADR-002. The app installs a Dispatch memory pressure source after attaching the icon. It does no synchronous process enumeration at launch. The existing 30-second timer and wake observer request background readings. The Memory tab samples immediately and every two seconds until tab switch or close. MemoryMonitor coalesces overlapping requests into one pending read and runs system calls in a detached utility task. Local notification clicks reveal Memory. For FR20 the coordinator remembers only the tab for this session. It selects Disks on first open and restores the previous tab before measuring the popover. It defers volume enumeration and Spotlight until the first visit to Disks on each open. Network details stay collapsed. Memory buttons and menus use the shared cursor and hover treatments.

- SystemMemory reads the current pressure level, swap usage and host VM counters. Free RAM excludes speculative pages already included in free_count. Available RAM includes free and file-backed pages as described in §15.6. Wired uses wire_count. All three use the host page size. Swap in and Swap out use differences in swapins and swapouts from the same host_statistics64 call. Multiply page counts by page size and divide by elapsed seconds. These rates describe VM activity. Physical SSD traffic can differ. Zero Swap out means no new pages moved to swap during this interval, even if Swap used remains large. Missing values and counter resets show an unavailable rate. A clock reversal or gap over 90 seconds starts a new series.
- The reader lists processes of the current user, reads physical footprint and start time with libproc, and skips unreadable entries. It resolves the optional responsibility lookup dynamically. A missing, unknown or newer owner leaves a process separate. Totals include compressed memory and can exceed RAM. Grouping and the list of accessible processes can differ from macOS.
- MemoryHistory keeps a pressure chart for up to 30 minutes and process samples for five minutes in RAM. Samples are spaced at least 25 seconds apart to tolerate timer drift. Each row compares the same PID and start time with its earliest available baseline in that window. The list shows up to three increases of at least 1 MiB. A separate ranking shows the five largest groups and expands to 20.
- An increase of 1 GiB highlights the row. At 2 GiB the icon gets a badge. If still elevated after at least 25 seconds of observations, the largest sustained increase can trigger a local alert, limited to one growth notification per five minutes. Warning pressure adds a badge. Critical pressure takes precedence and alerts once per episode. Enable & test asks macOS for permission and sends a local test alert. Test alert repeats the check with a fresh identifier separate from real warnings. The app confirms delivery only after finding that identifier in Notification Center or receiving a click. A successful submission alone leaves delivery unconfirmed. Focus may suppress a banner. Permission denial leaves the badge and tab usable.
- MemoryApp binds Show, Quit and Force Quit to a regular NSRunningApplication with a bundle identifier. It excludes Finder and this app, verifies PID and start time at execution, and never signals a process group. Only Force Quit has a destructive confirmation. A successful request can still be cancelled in the target app.

Tests in MemoryTests cover pressure transitions, growth persistence, bounded history, grouping, app eligibility and the popover lifecycle.

### 15.1 Release measurements, 2026-12-28

On the same Apple Silicon Mac with 16 GiB RAM, macOS 15.8.3 and Xcode 26.3, compare the pre-change tree at 4a9f6b5 and the Memory build. Build both in Release with ad hoc signing. Use temporary copies with a flushed readiness marker at the end of status-button setup in applicationDidFinishLaunching. The packaged app contains no marker. Suppress scheduled Sparkle checks for both processes.

For launch, measure elapsed time from direct process spawn to the marker. Discard one warm-up per build, then alternate which build goes first in 30 pairs. The median was 216.3 ms before and 218.8 ms after. The middle half ranged from 183 to 273 ms before and 182 to 281 ms after. The 90th percentile was 420 ms for both. Memory took longer in 14 of 30 pairs. This run shows no clear launch regression. It measures repeated process launches with normal system caches, without a reboot or an independent measurement of the first frame on screen.

For background work, launch both binaries together with popovers closed. After eight seconds, record process counters via proc_pid_rusage every 30 seconds. Convert combined user and system ticks using mach_timebase_info, then divide the change by elapsed time for one-core utilization. Measure physical footprint in MiB. The machine was under memory pressure and other work continued during the comparison. The table excludes the measuring process.

| 330 seconds, 11 samples per build | Before | Memory |
|---|---:|---:|
| Total CPU time | 49.4 ms | 100.9 ms |
| Mean CPU, one core | 0.015% | 0.031% |
| Footprint range | 10.03 to 10.10 MiB | 10.28 to 10.52 MiB |
| Median footprint | 10.07 MiB | 10.41 MiB |
| Final footprint | 10.07 MiB | 10.52 MiB |

The monitor adds about 0.016 percentage points of one core and 0.45 MiB at the end of this run. Both builds stay below the 1% idle budget. In a separate 65-second check after warm-up, the packaged app used 0.022% of one core and finished at 10.60 MiB. Longer sessions and battery consumption were outside these measurements.

The initial Memory suite passed 500 tests. The live popover showed process data and a swap-out rate. Closing it stopped the fast timer. A disposable app accepted both quit paths on separate runs. Automated tests exercised alert decisions without creating real memory exhaustion. The direct notification handler opened Memory. Delivery of an authorized macOS banner remains unverified.


### 15.2 Reopening Memory

A follow-up Release check used the same live system counters with the popover open. After starting on Disks, four readings on Memory showed 52 to 60 MiB of process footprint. Three reopenings went directly to Memory with live sampling, then stopped the fast timer on close. The closed process measured 53 to 54 MiB after these visits. The fresh idle figures in §15.1 describe a process that has never opened the popover. This short run cannot establish long-term memory behavior.

The follow-up suite passed 505 tests including free-page accounting, session restoration and simulated notification delivery, denial, submission failure and click handling.

### 15.3 Reclaiming unused pages after close

After AppKit confirms dismissal, PopoverController releases the hosting controller and schedules one utility-queue call to [malloc_zone_pressure_relief](https://github.com/apple-oss-distributions/libmalloc/blob/main/include/malloc/malloc.h) after one second. Opening the panel again or destroying the controller cancels pending work. A call that has already started can finish. No repeating timer is added. The allocator can return unused pages, while the app retains the scan cache, tab selection and memory history. Closing the popover cannot restore the pre-UI state of the process.

Release comparison on 2026-12-28 on the same Mac as §15.1. Use temporary builds with identical instrumentation. Start on Disks, select Memory, close it, then reopen Memory eight times in the first pair and six times in the second. Reverse build order between pairs. Measure each process with proc_pid_rusage 1.75 seconds after requesting close. Time the synchronous call that builds the view, measures its layout and calls show, excluding the rest of the animation. Check a weak reference to the hosting controller after each close.

| Measurement per build | Before | With delayed release |
|---|---:|---:|
| Median footprint after closing, 16 samples | 50.83 MiB | 39.83 MiB |
| Footprint range | 48.02 to 53.58 MiB | 37.86 to 48.41 MiB |
| Median reopen time, 14 samples | 83.92 ms | 79.36 ms |
| Reopen time range | 65.99 to 97.15 ms | 63.46 to 102.09 ms |

The hosting controller was gone after each close in both builds. The median footprint fell by 11 MiB. Timing ranges overlap, so the comparison shows no clear reopening penalty or proven speedup. The allocator decides how much memory it can return. PopoverControllerTests covers cancellation on reopen and deallocation and ignores stale close callbacks.

### 15.4 Stopping category work after close

SpotlightCategoryScanner used to queue stop() on the run loop that was still processing the results. In one Release trace the callback continued for 7.9 seconds after cancellation. The scanner now checks the active generation every 128 items, before sorting and before each filesystem read. It drains temporary objects between batches and keeps only result indices and logical sizes. With updates disabled, the indices stay valid until the query stops. The scanner reads paths for at most the 4,096 largest items in each category. Unreadable files keep their logical size. A cancelled scan cannot populate the cache with partial totals. CategoryScannerTests cancels a scan during the first size lookup and checks that no further reads occur.

On 2026-12-29, repeat the §15.3 comparison with the one-second allocator cleanup enabled in both builds. Open Disks for two seconds, switch to Memory for 2.4 seconds, then close. Reopen Memory six times per build in the first pair and four times per build in the reverse pair. The hosting controller was released on all 24 closes.

| Release measurement | Previous scanner | Cancellable scanner |
|---|---:|---:|
| Median footprint after close, 12 samples per build | 38.19 MiB | 36.72 MiB |
| Footprint range | 35.77 to 46.91 MiB | 35.21 to 37.58 MiB |
| Median reopen time, 10 samples per build | 72.73 ms | 74.27 ms |
| Mean reopen time | 74.74 ms | 73.17 ms |
| Reopen time range | 63.43 to 90.74 ms | 65.20 to 81.70 ms |

The largest reduction occurred when closing during aggregation. The timing differences were small relative to the spread. These short runs cannot exclude a small change in latency. In a separate snapshot of the previous scanner after close, the footprint tool attributed 27.2 MiB to malloc regions and metadata, 6.1 MiB to data and authentication segments, 3.4 MiB to graphics and 3.1 MiB to other regions. Allocator pages include unused space between live objects. This breakdown measures the process footprint, including compressed or swapped pages.

### 15.5 Swap activity

MemoryHistory keeps the highest valid sampled rate in each direction per pressure point. Sampling every two seconds while visible can reveal shorter bursts than the 30-second background averages. A quiet reading updates the current labels without erasing a peak. A missing or reset counter affects only its own direction. No separate history, timer, extra system call or persistent storage is needed.

Memory renders the two series in one Canvas. Blue bars above the line show swap in and orange bars below show swap out. Both scale to the largest peak in view. The center line marks measured intervals, including idle ones. Hovering over a sample shows both peaks and its age. The chart covers the last 30 minutes of this session, starting over after a gap longer than 90 seconds.

On Apple silicon the pressure point grows from 16 to 24 bytes. At most 73 points fit in the window, so the two series add up to 584 bytes of point data per full history, excluding array capacity and temporary copies. The existing five-minute process readings also gain one optional counter.

Release comparison on 2026-12-29 using the packaged builds before and after the chart. Launch both with the panel closed and scheduled update checks suppressed. Wait eight seconds and read proc_pid_rusage at 0, 30 and 60 seconds. Report CPU as a percentage of one core and average the two footprint readings after the baseline. Reverse launch order in the second pair.

| Background measurement | Before | With chart |
|---|---:|---:|
| First pair, CPU | 0.0345% | 0.0419% |
| First pair, footprint | 10.23 MiB | 10.64 MiB |
| Reverse pair, CPU | 0.0237% | 0.0245% |
| Reverse pair, footprint | 10.53 MiB | 10.36 MiB |

The mean difference across these short runs was about 0.004 percentage points of one core and 0.12 MiB. Footprint differences changed sign between pairs. Other applications were active and the system reported memory pressure. These measurements do not establish zero overhead. MemoryTests also exercises an hour of simulated history, counter resets, gaps, idle readings after bursts and the point size limit.

### 15.6 Available RAM

Show Free RAM and Available RAM side by side. The estimate adds external_page_count times the host page size to Free RAM. Apple's [host statistics](https://github.com/apple-oss-distributions/xnu/blob/xnu-11417.140.69/osfmk/kern/host.c#L747-L797) include read-ahead pages in free_count. The kernel [also counts them as file-backed](https://github.com/apple-oss-distributions/xnu/blob/xnu-11417.140.69/osfmk/vm/vm_resident.c#L5541-L5542). Subtracting speculative_count when computing Free RAM counts these pages once in the estimate. Adding inactive pages would count some pages twice. The ≈ symbol marks an estimate. Reclaiming a file-backed page can require disk I/O and an app may need it again.

SystemMemory retains one UInt32 from the existing HOST_VM_INFO64 response. MemoryReading uses 120 bytes per array element on the tested Apple silicon Mac both before and after the change. The visible Memory view computes the estimate. No new timer or system call runs in the background. Failed VM reads leave both values unavailable. Tests cover read-ahead accounting, 4 KiB and 16 KiB pages, zero free pages, missing values and popover width.

On 2026-12-29, compare the packaged app with the preceding swap-chart build as in §15.5. During the first 120-second run, the new process rose from 10.61 to 25.50 MiB between seconds 60 and 90. Its CPU averaged 0.513% versus 0.028% in the previous build. The counters alone cannot identify the cause or confirm the panel stayed closed. In a separate 60-second run with launch order reversed, mean footprint at 30 and 60 seconds was 10.42 MiB before and 10.53 MiB after. CPU was 0.035% and 0.026% of one core respectively. The spike did not repeat. This short comparison cannot rule out intermittent spikes.

### 15.7 System processes

SystemProcessModel runs `top -l 1 -F -R -o mem -stats pid,mem,uid,command` when the Memory tab becomes visible and every 60 seconds until it is hidden. Reopening within a minute keeps the last reading and its schedule. Older numbers are dropped before the first new pass. Leaving the tab cancels the loop and terminates a running `top`. ToolInvocation is shared with `nettop` and reports a timeout or cancellation before it kills the process, otherwise the exit could race it and look like a plain failure.

TopParser requires the exact header PID MEM UID COMMAND, skips rows of the current user and ignores the change sign after a size. The section shows up to three rows of at least 256 MiB. `top` cuts names at 16 characters, so the full name comes from proc_pidpath, which works for other users. Rows have no actions. Sizes are rounded to whole MiB, or whole GiB from 10 GiB.

Measured on 2026-12-30 on an M1 Pro with 16 GiB RAM, macOS 15.8.3 and load average above 30. One pass took 1.4 to 1.8 s and about 1.2 s of CPU time. At utility QoS a pass took 9 s, so the tool keeps the default priority and has a 20 s limit. For 53 of 54 processes of the current user, `top` and ri_phys_footprint agreed within 5%.
