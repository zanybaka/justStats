import AppKit
import SwiftUI
import XCTest
import UserNotifications
@testable import justStats

private let identity = MemoryIdentity(pid: 987654, start: 5)
private let gib: UInt64 = 1 << 30

private func sample(_ time: Double, _ value: UInt64 = gib, pressure: MemoryPressure = .normal,
                    id: MemoryIdentity = identity, out: UInt64? = nil, inbound: UInt64? = nil) -> MemoryReading {
    MemoryReading(time: time, pressure: pressure, compressed: 0, swap: 0, swapOut: out,
                  footprints: [id: value], swapIn: inbound)
}

final class MemoryHistoryTests: XCTestCase {
    func testGroupsOnlyKnownOwnersWithoutCrossingRelaunch() {
        let helper = MemoryIdentity(pid: 42, start: 7)
        let older = MemoryIdentity(pid: 14, start: 3)
        let processes = [identity.pid: (identity, gib), helper.pid: (helper, gib), older.pid: (older, gib)]
        let grouped = SystemMemory.group(processes) { _ in identity.pid }
        XCTAssertEqual(grouped, [identity: 2 * gib, older: gib])
        XCTAssertEqual(SystemMemory.group(processes) { _ in nil }.count, 3)
        XCTAssertEqual(SystemMemory.group(processes) { _ in 54321 }.count, 3)
    }

    func testGrowthMustPersistAndNotificationIsThrottled() {
        var history = MemoryHistory()
        XCTAssertNil(history.record(sample(0)).consumers.first?.growth)
        let highlighted = history.record(sample(30, 2 * gib))
        XCTAssertTrue(highlighted.growing[0].highlighted)
        XCTAssertEqual(highlighted.badge, .normal)
        let jump = history.record(sample(60, 3 * gib))
        XCTAssertNil(jump.alert)
        XCTAssertEqual(jump.badge, .warning)
        XCTAssertNil(history.record(sample(62, 3 * gib)).alert)
        XCTAssertNil(history.record(sample(64, gib)).alert)
        XCTAssertNil(history.record(sample(90, 3 * gib)).alert)
        let sustained = history.record(sample(120, 4 * gib))
        XCTAssertEqual(sustained.alert, .growth(sustained.growing[0]))
        XCTAssertNil(history.record(sample(150, 5 * gib)).alert)
    }

    func testPressureTransitionsHavePriorityAndFailuresDoNotFabricateRecovery() {
        var history = MemoryHistory()
        XCTAssertEqual(history.record(sample(0, pressure: .warning)).badge, .warning)
        XCTAssertNil(history.record(sample(10, 4 * gib)).alert)
        XCTAssertEqual(history.record(sample(40, 4 * gib, pressure: .critical)).alert, .critical)
        XCTAssertNil(history.record(sample(42, pressure: .unknown)).alert)
        XCTAssertNil(history.record(sample(44, pressure: .critical)).alert)
        XCTAssertEqual(history.record(sample(46)).badge, .normal)
        XCTAssertEqual(history.record(sample(48, pressure: .critical)).alert, .critical)
    }

    func testGrowthRankingIsIndependentOfFootprintAndOldGrowthExpires() {
        let large = MemoryIdentity(pid: 88, start: 5)
        var history = MemoryHistory()
        for time in stride(from: 0, through: 360, by: 30) {
            let footprint = UInt64(time == 0 ? 1 : 3) * gib
            let reading = MemoryReading(time: Double(time), pressure: .normal, compressed: nil, swap: nil,
                                        swapOut: nil, footprints: [large: 10 * gib, identity: footprint])
            let result = history.record(reading)
            XCTAssertEqual(result.consumers.first?.id, large)
            if time == 30 { XCTAssertEqual(result.growing.first?.id, identity) }
            if time > 300 {
                XCTAssertTrue(result.growing.isEmpty)
                XCTAssertEqual(result.badge, .normal)
            }
        }
    }

    func testRateAndIdentityReset() {
        var history = MemoryHistory()
        XCTAssertNil(history.record(sample(0, out: 42)).swapOutRate)
        let other = MemoryIdentity(pid: identity.pid, start: 10)
        let restarted = history.record(sample(2, 4 * gib, id: other, out: 1042))
        XCTAssertTrue(restarted.growing.isEmpty)
        XCTAssertEqual(restarted.swapOutRate, 500)
        XCTAssertNil(history.record(sample(4, out: 0)).swapOutRate)
        XCTAssertNil(history.record(sample(200, 8 * gib)).consumers.first?.growth)
        XCTAssertNil(history.record(sample(100, 12 * gib)).consumers.first?.growth)
    }

    func testSwapPeaksSurviveIdleSamplesAndKeepIndependentDirections() {
        var history = MemoryHistory()
        let first = history.record(sample(0, out: 100, inbound: 300))
        XCTAssertNil(first.swapInRate)
        XCTAssertNil(first.pressureHistory.last?.peakOut)
        let active = history.record(sample(2, out: 300, inbound: 1300))
        XCTAssertEqual(active.swapInRate, 500)
        XCTAssertEqual(active.swapOutRate, 100)
        _ = history.record(sample(4, out: 900, inbound: 1300))
        let quiet = history.record(sample(6, out: 900, inbound: 1300))
        XCTAssertEqual(quiet.swapInRate, 0)
        XCTAssertEqual(quiet.swapOutRate, 0)
        XCTAssertEqual(quiet.pressureHistory.count, 1)
        XCTAssertEqual(quiet.pressureHistory.first?.peakIn, 500)
        XCTAssertEqual(quiet.pressureHistory.first?.peakOut, 300)
        let next = history.record(sample(36, out: 900, inbound: 1330))
        XCTAssertEqual(next.pressureHistory.last?.peakIn, 1)
        XCTAssertEqual(next.pressureHistory.last?.peakOut, 0)
    }

    func testSwapCounterErrorsDoNotInventRates() {
        var history = MemoryHistory()
        _ = history.record(sample(0, out: 100, inbound: 100))
        let reset = history.record(sample(30, out: 400, inbound: 50))
        XCTAssertNil(reset.swapInRate)
        XCTAssertNil(reset.pressureHistory.last?.peakIn)
        XCTAssertEqual(reset.swapOutRate, 10)
        let missing = history.record(sample(60, inbound: 110))
        XCTAssertNil(missing.swapOutRate)
        XCTAssertEqual(missing.swapInRate, 2)
        XCTAssertNil(history.record(sample(60, out: 500, inbound: 120)).swapInRate)
        let wake = history.record(sample(160, out: 999, inbound: 999))
        XCTAssertEqual(wake.pressureHistory.count, 1)
        XCTAssertNil(wake.swapInRate)
        XCTAssertNil(wake.swapOutRate)
    }

    func testSwapHistoryStaysWithinThirtyMinutesOnBackgroundTicks() {
        var history = MemoryHistory()
        for i in 0...61 {
            let current = history.record(sample(Double(i * 30), out: UInt64(i * 60), inbound: 0))
            if i == 61 {
                XCTAssertEqual(current.pressureHistory.first?.time, 30)
                XCTAssertEqual(current.pressureHistory.count, 61)
                XCTAssertTrue(current.pressureHistory.allSatisfy { $0.peakIn == 0 && $0.peakOut == 2 })
            }
        }
        XCTAssertLessThanOrEqual(MemoryLayout<PressurePoint>.stride, 24)
    }

    func testFastRefreshDoesNotReplaceFiveMinuteBaselineOrGrowHistoryIndefinitely() {
        var history = MemoryHistory()
        for i in stride(from: 0, through: 3600, by: 2) {
            let result = history.record(sample(Double(i), gib + UInt64(i)))
            if i == 3600 {
                XCTAssertLessThanOrEqual(result.pressureHistory.count, 1 + 1800 / 25)
                XCTAssertGreaterThan(result.consumers[0].interval, 270)
                XCTAssertLessThanOrEqual(result.consumers[0].interval, 300)
                XCTAssertEqual(result.consumers[0].growth, UInt64(result.consumers[0].interval))
            }
        }
    }

    func testFreePagesExcludeSpeculativeReadsAndNeverUnderflow() {
        XCTAssertEqual(SystemMemory.freeBytes(free: 100, speculative: 40, pageSize: 16384), 983040)
        XCTAssertEqual(SystemMemory.freeBytes(free: 30, speculative: 32, pageSize: 4096), 0)
    }

    func testAvailableRAMIncludesFreeAndFileBackedPagesWithoutCountingReadAheadTwice() {
        var reading = sample(0)
        for size: UInt64 in [4096, 16384] {
            reading.free = SystemMemory.freeBytes(free: 100, speculative: 40, pageSize: size)
            reading.fileBackedPages = 250
            XCTAssertEqual(reading.availableBytes(pageSize: size), 310 * size)
            reading.fileBackedPages = 0
            XCTAssertEqual(reading.availableBytes(pageSize: size), reading.free)
        }
    }

    func testAvailableRAMDistinguishesFailedReadFromZeroFreePages() {
        var reading = sample(0)
        reading.fileBackedPages = 120_000
        XCTAssertNil(reading.availableBytes())
        reading.free = 0
        XCTAssertEqual(reading.availableBytes(pageSize: 16384), 1_966_080_000)
    }

    func testReadingAndFormatting() {
        XCTAssertEqual(MemoryPressure(level: 2), .warning)
        XCTAssertEqual(MemoryPressure(level: 4), .critical)
        XCTAssertEqual(MemoryPressure(level: 0), .unknown)
        XCTAssertEqual(MemoryFormat.bytes(gib), "1.0 GiB")
        XCTAssertEqual(MemoryFormat.duration(125), "2m 5s")
        XCTAssertEqual(MemoryFormat.bytes(1024), "<1 MiB")
    }
}

@MainActor
final class MemoryIntegrationTests: XCTestCase {
    func testTestAlertNeedsDeliveryEvidenceAndCannotReplaceRealAlerts() async {
        let notifications = MemoryNotifications()
        var sent: UNNotificationRequest?
        await notifications.testDelivery(authorize: { true }, send: { sent = $0 }, verify: { _ in false })
        XCTAssertEqual(notifications.result, .unconfirmed)
        XCTAssertNotEqual(sent?.identifier, "memory")
        XCTAssertTrue(sent?.content.title.contains("test") == true)
        let old = sent?.identifier
        await notifications.testDelivery(authorize: { true }, send: { sent = $0 }, verify: { id in
            XCTAssertNotEqual(old, id)
            return sent?.identifier == id
        })
        XCTAssertEqual(notifications.result, .delivered)
    }

    func testDeniedFailedAndClickedTestAlert() async {
        let notifications = MemoryNotifications()
        await notifications.testDelivery(authorize: { false }, send: { _ in XCTFail() }, verify: { _ in XCTFail(); return false })
        XCTAssertEqual(notifications.result, .denied)
        await notifications.testDelivery(authorize: { true }, send: { _ in throw CocoaError(.userCancelled) },
                                         verify: { _ in XCTFail(); return false })
        XCTAssertEqual(notifications.result, .failed)
        var opens = 0
        notifications.openMemory = { opens += 1 }
        await notifications.testDelivery(authorize: { true }, send: { _ in }, verify: { id in
            notifications.opened(id)
            return false
        })
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(notifications.result, .delivered)
    }

    func testRestoredMemorySkipsDiskScansUntilFirstDiskVisit() throws {
        let monitor = MemoryMonitor { sample(0) }
        var scans = 0
        let coordinator = VolumeListPopoverCoordinator(makeModel: {
            VolumeListViewModel(enumerate: {
                scans += 1
                return .init(internalVolumes: [], deferredVolumes: [])
            })
        }, memory: monitor)
        func open() throws -> PopoverTabsModel {
            let host = try XCTUnwrap(coordinator.makeContentViewController() as? NSHostingController<VolumeListView>)
            coordinator.popoverDidOpen()
            return host.rootView.tabs
        }
        let first = try open()
        XCTAssertEqual(first.selected, .disks)
        first.select(.memory)
        coordinator.popoverDidClose()
        XCTAssertFalse(monitor.isLive)
        let reopened = try open()
        XCTAssertEqual(reopened.selected, .memory)
        XCTAssertTrue(monitor.isLive)
        XCTAssertEqual(scans, 1)
        reopened.select(.disks)
        reopened.select(.memory)
        reopened.select(.disks)
        XCTAssertEqual(scans, 2)
        coordinator.popoverDidClose()
        coordinator.showMemory()
        XCTAssertEqual(try open().selected, .memory)
        XCTAssertEqual(scans, 2)
        coordinator.popoverDidClose()
    }

    func testRefreshBurstCoalescesAndCriticalAlertArrivesOnce() async {
        let monitor = MemoryMonitor { sample(10, pressure: .critical) }
        var snapshots = 0
        var alerts: [MemorySnapshot.Alert] = []
        let subscription = monitor.$snapshot.sink { if $0 != nil { snapshots += 1 } }
        monitor.onAlert = { alert, _ in alerts.append(alert) }
        monitor.refresh()
        monitor.backgroundTick()
        monitor.refresh()
        await waitUntil { snapshots >= 2 }
        subscription.cancel()
        XCTAssertEqual(snapshots, 2)
        XCTAssertEqual(alerts, [.critical])
        XCTAssertFalse(monitor.isLive)
    }

    func testCloseStopsFastTimerButBackgroundTicksStillWork() async throws {
        let monitor = MemoryMonitor { sample(0, pressure: .critical) }
        var alerts = 0
        monitor.onAlert = { _, _ in alerts += 1 }
        let coordinator = VolumeListPopoverCoordinator(makeModel: {
            VolumeListViewModel(enumerate: { .init(internalVolumes: [], deferredVolumes: []) })
        }, memory: monitor)
        let host = try XCTUnwrap(coordinator.makeContentViewController() as? NSHostingController<VolumeListView>)
        let tabs = host.rootView.tabs
        XCTAssertEqual(tabs.selected, .disks)
        XCTAssertFalse(monitor.isLive)
        XCTAssertNil(monitor.snapshot)
        monitor.backgroundTick()
        await waitUntil { monitor.snapshot != nil }
        XCTAssertEqual(alerts, 1)
        coordinator.showMemory()
        XCTAssertTrue(monitor.isLive)
        tabs.select(.disks)
        XCTAssertFalse(monitor.isLive)
        tabs.select(.memory)
        coordinator.popoverDidClose()
        XCTAssertFalse(monitor.isLive)
        tabs.select(.disks)
        tabs.select(.memory)
        XCTAssertFalse(monitor.isLive)
        XCTAssertEqual(alerts, 1)
    }

    func testRefusesUnknownHelperFinderAndOwnProcess() {
        XCTAssertFalse(MemoryApp.allowed(pid: 1, regular: true, bundle: "app"))
        XCTAssertFalse(MemoryApp.allowed(pid: getpid(), regular: true, bundle: "app"))
        XCTAssertFalse(MemoryApp.allowed(pid: 99, regular: false, bundle: "app"))
        XCTAssertFalse(MemoryApp.allowed(pid: 99, regular: true, bundle: nil))
        XCTAssertFalse(MemoryApp.allowed(pid: 99, regular: true, bundle: "com.apple.finder"))
        XCTAssertTrue(MemoryApp.allowed(pid: 99, regular: true, bundle: "example.editor"))
        let gone = MemoryApp(identity)
        XCTAssertNil(gone.app)
        XCTAssertFalse(gone.perform(.forceQuit))
    }

    func testBadgeRestoresDiskAndDoesNotRedrawOnSameLevel() {
        let button = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(button) }
        guard let view = button.button else { return XCTFail() }
        let controller = IconController(button: view)
        let original = view.image?.tiffRepresentation
        controller.setMemoryBadge(.warning)
        let warning = view.image
        XCTAssertNotEqual(warning?.tiffRepresentation, original)
        controller.setMemoryBadge(.warning)
        XCTAssertTrue(warning === view.image)
        controller.setMemoryBadge(.normal)
        XCTAssertEqual(view.image?.tiffRepresentation, original)
    }

    func testMemoryViewFitsPopover() async {
        let monitor = MemoryMonitor {
            var reading = sample(0, pressure: .warning)
            reading.free = 980 << 20
            reading.fileBackedPages = 500
            return reading
        }
        monitor.refresh()
        await waitUntil { monitor.snapshot != nil }
        let host = NSHostingView(rootView: MemorySectionView(monitor: monitor).frame(width: PopoverLayout.contentWidth - 24))
        XCTAssertEqual(host.fittingSize.width, PopoverLayout.contentWidth - 24, accuracy: 0.5)
        XCTAssertGreaterThan(host.fittingSize.height, 150)
    }
}
