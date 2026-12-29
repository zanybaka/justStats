import SwiftUI
import XCTest
@testable import justStats

/// Lines as printed by `top` on macOS 15.8, with the user's own processes mixed in.
private func topOutput(_ rows: String) -> String {
    """
    Processes: 641 total, 6 running, 635 sleeping, 4189 threads
    2026/12/30 01:36:21
    PhysMem: 15G used (3463M wired, 6681M compressor), 187M unused.

    PID    MEM   UID COMMAND
    \(rows)
    """
}

private let sampleRows = """
42860  10G   501 com.apple.Virtua
595    8982M 88  WindowServer
700    300M+ 0   Some Root Daemon
619    251M  202 coreaudiod
0      47M   0   kernel_task
812    1280K 0   tiny
"""

final class TopParserTests: XCTestCase {
    func testKeepsOnlyOtherUsersAndNamesWithSpaces() throws {
        let rows = try XCTUnwrap(TopParser.parse(topOutput(sampleRows), excluding: 501))
        XCTAssertEqual(rows.map(\.pid), [595, 700, 619, 0, 812])
        XCTAssertEqual(rows[0], SystemProcess(pid: 595, name: "WindowServer", bytes: 8982 << 20))
        XCTAssertEqual(rows[1].name, "Some Root Daemon")
        XCTAssertEqual(rows[1].bytes, 300 << 20)
    }

    func testSizes() {
        XCTAssertEqual(TopParser.bytes("10G"), 10 << 30)
        XCTAssertEqual(TopParser.bytes("1.5G"), 3 << 29)
        XCTAssertEqual(TopParser.bytes("1280K-"), 1280 << 10)
        XCTAssertEqual(TopParser.bytes("0B"), 0)
        for text in ["", "M", "N/A", "12", "-5M", "nanG", "1e30T"] {
            XCTAssertNil(TopParser.bytes(Substring(text)), text)
        }
    }

    func testChangedOrEmptyOutputIsRejected() {
        XCTAssertNil(TopParser.parse("", excluding: 501))
        XCTAssertNil(TopParser.parse("PID COMMAND MEM UID\n595 WindowServer 8982M 88", excluding: 501))
        XCTAssertNil(TopParser.parse(topOutput(""), excluding: 501))
    }

    /// The table is valid even when nobody else is in it.
    func testOnlyOwnProcessesIsAnEmptyList() {
        XCTAssertEqual(TopParser.parse(topOutput("42860  10G   501 com.apple.Virtua"), excluding: 501), [])
    }
}

@MainActor
final class SystemProcessModelTests: XCTestCase {
    private var time: TimeInterval = 1000
    private var runs = 0
    private var sleeps: [TimeInterval] = []

    private func model(_ output: @escaping () throws -> String) -> SystemProcessModel {
        SystemProcessModel(run: { [self] in runs += 1; return try output() },
                           resolveName: { $0 == 700 ? "Full Name Of The Daemon" : nil },
                           now: { [self] in time },
                           sleep: { [self] in sleeps.append($0); try await Task.sleep(for: .seconds(60)) })
    }

    func testShowsLargestAboveThresholdWithFullNames() async {
        let model = model { topOutput(sampleRows) }
        await model.pass()
        let rows = model.reading?.processes.filter { $0.pid != 42860 }
        XCTAssertEqual(rows?.map(\.name), ["WindowServer", "Full Name Of The Daemon"])
        XCTAssertEqual(model.reading?.time, 1000)
    }

    func testLimitsRows() async {
        let many = (1...6).map { "\($0) \($0)G 0 daemon\($0)" }.joined(separator: "\n")
        let model = model { topOutput(many) }
        await model.pass()
        XCTAssertEqual(model.reading?.processes.map(\.pid), [6, 5, 4])
    }

    func testFailureHidesOldNumbers() async {
        var fail = false
        let model = model { if fail { throw NettopError.failed }; return topOutput(sampleRows) }
        await model.pass()
        XCTAssertNotNil(model.reading)
        fail = true
        await model.pass()
        XCTAssertNil(model.reading)
    }

    func testReopeningWithinAMinuteWaitsForTheRest() async {
        let model = model { topOutput(sampleRows) }
        model.start()
        model.start()
        await waitUntil { self.sleeps.count == 1 }
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(sleeps, [60])
        model.stop()
        time += 20
        model.start()
        await waitUntil { self.sleeps.count == 2 }
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(sleeps.last, 40)
        XCTAssertNotNil(model.reading)
        model.stop()
        time += 300
        model.start()
        XCTAssertNil(model.reading, "Old numbers must not flash on reopen")
        await waitUntil { self.runs == 2 }
        XCTAssertEqual(runs, 2)
        model.stop()
    }

    func testRunsOnlyWhileMemoryIsVisible() async {
        let model = model { topOutput(sampleRows) }
        let monitor = MemoryMonitor(systemProcesses: model) {
            MemoryReading(time: 0, pressure: .normal, compressed: 0, swap: 0, swapOut: 0, footprints: [:])
        }
        monitor.backgroundTick()
        monitor.refresh()
        await waitUntil { monitor.snapshot != nil }
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(runs, 0)
        monitor.setLive(true)
        XCTAssertTrue(model.isRunning)
        monitor.setLive(false)
        XCTAssertFalse(model.isRunning)
    }

    func testCancellingTerminatesTheTool() async {
        let started = Date()
        let task = Task { try await ToolInvocation.run("/bin/sleep", arguments: ["30"], timeout: 30) }
        try? await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testToolTimeoutAndMissingBinaryFail() async {
        do {
            _ = try await ToolInvocation.run("/bin/sleep", arguments: ["30"], timeout: 0.2)
            XCTFail("Expected a timeout")
        } catch { XCTAssertEqual(error as? NettopError, .timedOut) }
        do {
            _ = try await ToolInvocation.run("/usr/bin/no-such-tool", arguments: [], timeout: 1)
            XCTFail("Expected a missing tool")
        } catch { XCTAssertEqual(error as? NettopError, .unavailable) }
    }

    func testSectionAppearsOnlyWithRowsAndFitsPopover() async {
        let width = PopoverLayout.contentWidth - 24
        func height(_ model: SystemProcessModel) -> CGFloat {
            let host = NSHostingView(rootView: VStack(spacing: 10) { SystemProcessesView(model: model, now: 1020) }.frame(width: width))
            XCTAssertEqual(host.fittingSize.width, width, accuracy: 0.5)
            return host.fittingSize.height
        }
        let empty = model { topOutput("812 1280K 0 tiny") }
        await empty.pass()
        XCTAssertEqual(height(empty), 0, accuracy: 0.5)
        let filled = model { topOutput(sampleRows) }
        await filled.pass()
        XCTAssertGreaterThan(height(filled), 50)
        XCTAssertEqual(SystemProcessesView.updated(-3), "Updated just now")
        XCTAssertEqual(SystemProcessesView.updated(20), "Updated 20s ago")
    }

    /// The first `top` pass ends after the panel is already open.
    func testPopoverGrowsWhenSectionArrivesLate() async throws {
        let savedMax = PopoverLayout.maxContentHeight
        PopoverLayout.maxContentHeight = 2_000
        defer { PopoverLayout.maxContentHeight = savedMax }
        var ready = false
        let model = model { if !ready { throw NettopError.failed }; return topOutput(sampleRows) }
        let monitor = MemoryMonitor(systemProcesses: model) {
            MemoryReading(time: 1000, pressure: .normal, compressed: 0, swap: 0, swapOut: 0, footprints: [:])
        }
        let coordinator = VolumeListPopoverCoordinator(makeModel: {
            VolumeListViewModel(enumerate: { .init(internalVolumes: [], deferredVolumes: []) })
        }, memory: monitor)
        coordinator.showMemory()
        let host = try XCTUnwrap(coordinator.makeContentViewController() as? NSHostingController<VolumeListView>)
        coordinator.popoverDidOpen()
        await waitUntil { monitor.snapshot != nil }
        let before = host.view.fittingSize.height
        ready = true
        await model.pass()
        await waitUntil { host.view.fittingSize.height > before + 50 }
        XCTAssertGreaterThan(host.view.fittingSize.height, before + 50)
        coordinator.popoverDidClose()
        XCTAssertFalse(model.isRunning)
    }
}
