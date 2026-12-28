## Phase 19. Memory monitoring and release 1.3.0

- [x] SCAN-010 Stop category aggregation when the popover closes
Progress: 2026-12-29, DONE. A real Spotlight scan continued for 7.9 seconds after cancellation before the fix. In 12 closes per build the median footprint fell from 38.19 to 36.72 MiB. The cancellation test stops further disk reads. ADR not required because the change preserves the query and cache contracts.
Task Context
SpotlightCategoryScanner checks for cancellation between batches and before filesystem reads. The lookup budget applies to paths as well as file sizes.
Task DOD
CategoryScannerTests verifies cancellation on the first read and the 4096-file limit. Measure the closed footprint with a real scan in flight.
Source: retro
Priority: P2
Size: S
Depends on: SCAN-009
Agent: human
Docs: README.md, CHANGELOG.md, docs/techspec.md
Verify: manual check on hardware
