import Foundation
import Darwin

enum MemoryPressure: String, Sendable {
    case normal = "Normal", warning = "Warning", critical = "Critical", unknown = "Unavailable"

    init(level: Int32) {
        switch level {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }
}

/// A PID alone can refer to an entirely different app by the next sample.
struct MemoryIdentity: Hashable, Sendable {
    let pid: pid_t
    let start: UInt64
}

struct MemoryReading: Sendable {
    let time: TimeInterval
    let pressure: MemoryPressure
    let compressed: UInt64?
    let swap: UInt64?
    let swapOut: UInt64?
    let footprints: [MemoryIdentity: UInt64]
    var free: UInt64?
    var wired: UInt64?
    var swapIn: UInt64?
    var fileBackedPages: UInt32 = 0

    /// File-backed pages already include read-ahead. Free RAM excludes it.
    /// Only the visible panel needs the estimate.
    func availableBytes(pageSize: UInt64 = UInt64(vm_page_size)) -> UInt64? {
        free.map { $0 + UInt64(fileBackedPages) * pageSize }
    }
}

enum SystemMemory {
    // Like ADR-007, resolve this optional symbol at runtime. It is an attribution
    // hint only. The UI never sends a signal to a process via this API.
    private typealias Owner = @convention(c) (pid_t) -> pid_t
    private static let owner: Owner? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: Owner.self)
    }()

    static func usage(_ pid: pid_t) -> (id: MemoryIdentity, bytes: UInt64)? {
        var info = rusage_info_v0()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        guard status == 0, info.ri_proc_start_abstime != 0 else { return nil }
        return (MemoryIdentity(pid: pid, start: info.ri_proc_start_abstime), info.ri_phys_footprint)
    }

    static func group(_ processes: [pid_t: (id: MemoryIdentity, bytes: UInt64)],
                      responsible: (pid_t) -> pid_t?) -> [MemoryIdentity: UInt64] {
        var result: [MemoryIdentity: UInt64] = [:]
        for (pid, process) in processes {
            let parent = responsible(pid).flatMap { processes[$0]?.id }
            let key = parent.flatMap { $0.start <= process.id.start ? $0 : nil } ?? process.id
            result[key, default: 0] += process.bytes
        }
        return result
    }

    private static func footprints() -> [MemoryIdentity: UInt64] {
        let type = UInt32(PROC_UID_ONLY)
        let size = proc_listpids(type, getuid(), nil, 0)
        guard size > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.stride + 64)
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpids(type, getuid(), $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0 else { return [:] }
        var processes: [pid_t: (id: MemoryIdentity, bytes: UInt64)] = [:]
        for pid in pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride) where pid > 1 {
            processes[pid] = usage(pid)
        }
        return group(processes) { owner?($0) }
    }

    /// The kernel includes speculative reads in free_count. Match vm_stat's
    /// "Pages free" and exclude pages that still contain read-ahead data.
    static func freeBytes(free: UInt32, speculative: UInt32, pageSize: UInt64) -> UInt64 {
        UInt64(free - min(free, speculative)) * pageSize
    }

    static func read() -> MemoryReading {
        var pressure: Int32 = 0
        var length = MemoryLayout.size(ofValue: pressure)
        let pressureOK = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &length, nil, 0) == 0
        var swap = xsw_usage()
        length = MemoryLayout.size(ofValue: swap)
        let swapOK = sysctlbyname("vm.swapusage", &swap, &length, nil, 0) == 0
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        return MemoryReading(
            time: Date.timeIntervalSinceReferenceDate,
            pressure: pressureOK ? MemoryPressure(level: pressure) : .unknown,
            compressed: status == KERN_SUCCESS ? UInt64(vm.compressor_page_count) * UInt64(vm_page_size) : nil,
            swap: swapOK ? swap.xsu_used : nil,
            swapOut: status == KERN_SUCCESS ? vm.swapouts * UInt64(vm_page_size) : nil,
            footprints: footprints(),
            free: status == KERN_SUCCESS ? freeBytes(free: vm.free_count, speculative: vm.speculative_count,
                                                       pageSize: UInt64(vm_page_size)) : nil,
            wired: status == KERN_SUCCESS ? UInt64(vm.wire_count) * UInt64(vm_page_size) : nil,
            swapIn: status == KERN_SUCCESS ? vm.swapins * UInt64(vm_page_size) : nil,
            fileBackedPages: vm.external_page_count
        )
    }
}
