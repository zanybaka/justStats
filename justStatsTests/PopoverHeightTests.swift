import AppKit
import SwiftUI
import XCTest
@testable import justStats

/// The popover must never be taller than the room under the menu bar: AppKit shifts an
/// over-tall popover sideways and snaps it back under the icon when it later shrinks (the
/// first-open "jump"). The content scrolls past `PopoverLayout.maxContentHeight` instead.
@MainActor
final class PopoverHeightTests: XCTestCase {
    private var savedMax: CGFloat = 0

    override func setUp() {
        super.setUp()
        savedMax = PopoverLayout.maxContentHeight
    }

    override func tearDown() {
        PopoverLayout.maxContentHeight = savedMax
        super.tearDown()
    }

    private func makeHosting(fileCount: Int) -> NSHostingController<VolumeListView> {
        let boot = Volume(name: "Macintosh HD", mountURL: URL(fileURLWithPath: "/"),
                          totalBytes: 1_000_000_000_000, freeBytes: 400_000_000_000,
                          kind: .internal, bsdName: "disk3s5")
        let scanner = MockLargestFilesScanner()
        let model = VolumeListViewModel(
            enumerate: { VolumeEnumerator.Snapshot(internalVolumes: [boot], deferredVolumes: []) },
            resolver: MockDeferredVolumeResolver(),
            scanner: MockCategoryScanner(),
            largestFilesScanner: scanner,
            hiddenFilesStore: MockHiddenFilesStore()
        )
        model.load()
        let files = (0..<fileCount).map {
            LargestFile(displayName: "file\($0).bin", sizeBytes: Int64(10_000_000 - $0),
                        url: URL(fileURLWithPath: "/Users/me/file\($0).bin"))
        }
        scanner.deliver(.available(files))
        let hosting = NSHostingController(rootView: VolumeListView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        return hosting
    }

    func testTallContentIsCappedAtTheHeightBudget() {
        PopoverLayout.maxContentHeight = 400
        let hosting = makeHosting(fileCount: 15)
        XCTAssertEqual(hosting.view.fittingSize.height, 400, accuracy: 1,
                       "15 rows exceed the budget, so the popover stops at it and scrolls")
    }

    func testShortContentKeepsItsNaturalHeight() {
        PopoverLayout.maxContentHeight = 2_000
        // Keep the controllers alive: a deallocated hosting controller measures as 0.
        let tallHosting = makeHosting(fileCount: 15)
        let shortHosting = makeHosting(fileCount: 3)
        let tall = tallHosting.view.fittingSize.height
        let short = shortHosting.view.fittingSize.height
        XCTAssertLessThan(short, tall, "content under the budget is not stretched to it (short \(short), tall \(tall))")
        XCTAssertGreaterThan(short, 100)
        XCTAssertLessThan(tall, 2_000)
    }

    func testBudgetLeavesRoomForArrowAndMargin() {
        XCTAssertEqual(PopoverLayout.maxContentHeight(forVisibleHeight: 875),
                       875 - PopoverLayout.screenMargin)
        XCTAssertEqual(PopoverLayout.maxContentHeight(forVisibleHeight: 100),
                       PopoverLayout.minContentHeight, "never collapses below the floor")
    }
}
