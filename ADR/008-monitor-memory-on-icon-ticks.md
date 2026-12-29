# ADR-008: Sample memory on the existing icon timer

Status: Accepted
Date: 2026-12-28
Decision maker: project owner
Related: [ADR-002](002-two-tier-refresh-model.md), [PRD FR19](../docs/prd.md), [TECHSPEC §15](../docs/techspec.md)

## Context

The owner wants to notice growing apps before macOS pauses them. The original disk timer in ADR-002 only read the boot volume. An on-demand view like Network would miss growth while closed. Pressure events alone cannot tell us how much each app grew before the event.

## Decision

Extend the cheap tier of ADR-002. Run the disk check at launch as before. Start memory sampling on the first regular tick, a pressure event, wake or explicit visit. Share the existing 30-second tick and keep the two-second timer scoped to the visible Memory tab. A single in-process reader handles overlapping requests. No helper, elevated privileges, telemetry or persistent process history.

Group current-user footprints by the responsible process where macOS supplies it. The optional lookup can disappear. Keep separate process rows when it fails. A group represents an estimate and never grants authority to terminate its members. Only the user can request a regular app to quit. Recheck process identity and require a separate confirmation to force quit.

### Amendment, 2026-12-30: system processes come from `top`

The owner saw warning pressure while the tab left out WindowServer, which held 8.8 GiB. An unprivileged process cannot read footprints of other users: on macOS 15.8.3 proc_pid_rusage and proc_pidinfo returned EPERM for all 201 such processes.

While the Memory tab is visible, run Apple's `/usr/bin/top` once on opening and then once a minute, as Network already does with `nettop`. `top` is setuid root and prints these sizes for any user. The app itself ships no helper and gains no privileges. Never run it in the background, so growth detection, the badge and alerts still cover only the current user. Hide the section when `top` fails or its header changes.

Alternatives considered: an "Other and system" remainder computed from host totals gave 14 to 18 GiB when `top` counted 10.9 GiB, so it would mislead. A privileged helper is too much for one list. A plain pointer to Activity Monitor would not name the cause.

## Consequences

The background work has a measurable cost. Compare matched Release builds before shipping. Keep up to 30 minutes of pressure and five minutes of footprint samples in memory. An app that starts and exits between samples can be missed. The badge works without permission. The user can authorize local notifications in Memory. macOS can keep delivered messages in Notification Center.

## Implementation plan

- In AppDelegate and IconController, attach the pressure listener and share the existing tick. Preserve disk colors and the activation path for Network.
- Keep sampling, trend detection, alerts and regular-app actions in Modules/Memory. Use the existing popover coordinator to stop live updates on every close.
- Use only system frameworks. No migration or new package is needed. Removing this module and its hooks restores the original behavior without user data conversion.

## Verification

- [x] MemoryTests covers growth, pressure, PID reuse, tab switching and badge redraws.
- [x] Exercise quit and force quit on disposable app instances and reject a stale instance.
- [x] Compare startup and background CPU and footprint with the original build on the same Mac.
