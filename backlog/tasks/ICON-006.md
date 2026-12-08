## Phase 1 — Icon tier (always-on status)

- [x] ICON-006 Stop the status icon appearance redraw loop
Task Context
BUG. NSStatusItem replication emitted effective-appearance notifications that did not flip light/dark; each one made IconController.applyImages reassign freshly rendered images, which triggered another replication pass and kept the app near a full CPU core. Fixed in justStats/Modules/Disk/IconController.swift: applyImages remembers the last rendered DiskState and light/dark variant (lastRenderedState, lastRenderedVariantIsDark) and returns early when neither changed. Shipped in v1.2.1 (commit 7ff18c6).
Task DOD
A notification without a light/dark flip leaves button.image and button.alternateImage as the same objects (IconControllerTests.testSpuriousAppearanceNotificationDoesNotRedrawIcon); a real color-state or light/dark change still reassigns both; xcodebuild test is green. Idle CPU of the installed 1.2.1 against the loop is not measured here.
Source: owner
Priority: P2
Size: S
Depends on: ICON-003
Agent: human
Docs: CHANGELOG.md
Verify: xcodebuild test
