import Foundation

/// Owns the Network tab's lifecycle and the two disclosures' expansion state
/// (NET-002…004). One instance per popover open; the long-lived `NetSampler` is shared.
///
/// Nothing network-related runs until the Network tab is selected (`activate()`): the
/// default Disks tab never touches it. While active, the sampler ticks; the Interfaces
/// disclosure adds one metadata read + ICMP echo per expand/Refresh; the Top processes
/// disclosure adds the `nettop` loop. Leaving the tab or closing the popover stops all of it.
@MainActor
final class NetworkSectionViewModel: ObservableObject {
    /// True while the Network tab is the one shown (and the popover is open).
    @Published private(set) var isActive = false
    @Published private(set) var isInterfacesExpanded = false
    @Published private(set) var isProcessesExpanded = false

    let sampler: NetSampler
    let details: NetworkDetailsModel
    let processes: ProcessTrafficModel
    private let sampling: NetworkSampling
    private var isInvalidated = false

    /// `sampling` defaults to the sampler itself; tests inject a lifecycle spy.
    init(sampler: NetSampler, details: NetworkDetailsModel, processes: ProcessTrafficModel,
         sampling: NetworkSampling? = nil) {
        self.sampler = sampler
        self.details = details
        self.processes = processes
        self.sampling = sampling ?? sampler
    }

    /// Production wiring around the shared sampler.
    static func makeProduction(sampler: NetSampler) -> NetworkSectionViewModel {
        NetworkSectionViewModel(
            sampler: sampler,
            details: NetworkDetailsModel(
                metadata: SystemNetworkMetadataProvider(),
                prober: ICMPLatencyProbe(),
                location: SystemLocationAuthorizer()
            ),
            processes: ProcessTrafficModel()
        )
    }

    // MARK: Tab lifecycle

    /// The Network tab was selected: start sampling.
    func activate() {
        guard !isInvalidated, !isActive else { return }
        isActive = true
        sampling.start()
    }

    /// Another tab was selected: collapse everything and stop sampling.
    func deactivate() {
        guard isActive else { return }
        collapseInterfaces()
        collapseProcesses()
        isActive = false
        sampling.stop()
    }

    /// Popover closed: stop everything and refuse further activation.
    func invalidate() {
        isInvalidated = true
        deactivate()
    }

    // MARK: Interfaces disclosure (NET-003)

    func toggleInterfaces() {
        isInterfacesExpanded ? collapseInterfaces() : expandInterfaces()
    }

    func expandInterfaces() {
        guard isActive, !isInterfacesExpanded else { return }
        isInterfacesExpanded = true
        details.begin()
    }

    func collapseInterfaces() {
        isInterfacesExpanded = false
        details.cancel()
    }

    /// Manual Refresh inside the Interfaces disclosure: one more metadata read and one ICMP echo.
    func refreshDetails() {
        guard isInterfacesExpanded else { return }
        details.begin()
    }

    // MARK: Top processes disclosure (NET-004)

    func toggleProcesses() {
        isProcessesExpanded ? collapseProcesses() : expandProcesses()
    }

    func expandProcesses() {
        guard isActive, !isProcessesExpanded else { return }
        isProcessesExpanded = true
        processes.start()
    }

    func collapseProcesses() {
        isProcessesExpanded = false
        processes.stop()
    }

    func resetTotals() {
        sampler.resetTotals()
    }
}

enum PopoverTab: String, CaseIterable, Identifiable {
    case disks = "Disks"
    case network = "Network"
    case memory = "Memory"
    var id: String { rawValue }
}

/// Each open gets a new model. The coordinator restores only the tab selection.
@MainActor
final class PopoverTabsModel: ObservableObject {
    @Published private(set) var selected: PopoverTab = .disks
    let network: NetworkSectionViewModel?

    let memory: MemoryMonitor?
    private var closed = false
    var loadDisks: (() -> Void)?

    func loadDisksIfNeeded() {
        guard !closed, selected == .disks else { return }
        let load = loadDisks
        loadDisks = nil
        load?()
    }

    init(network: NetworkSectionViewModel?, memory: MemoryMonitor? = nil) {
        self.memory = memory
        self.network = network
    }

    var available: [PopoverTab] {
        PopoverTab.allCases.filter { ($0 != .network || network != nil) && ($0 != .memory || memory != nil) }
    }
    var showsTabs: Bool { available.count > 1 }

    func invalidate() {
        closed = true
        if selected == .memory { memory?.setLive(false) }
    }

    func select(_ tab: PopoverTab) {
        guard !closed, tab != selected, available.contains(tab) else { return }
        memory?.setLive(tab == .memory)
        selected = tab
        loadDisksIfNeeded()
        if tab == .network { network?.activate() } else { network?.deactivate() }
    }
}
