import Foundation

struct MemoryConsumer: Identifiable, Equatable, Sendable {
    let id: MemoryIdentity
    let bytes: UInt64
    let growth: UInt64?
    let interval: TimeInterval

    var highlighted: Bool { (growth ?? 0) >= 1 << 30 }
    var rapid: Bool { (growth ?? 0) >= 2 << 30 }
}

struct PressurePoint: Sendable {
    let time: TimeInterval
    // Keep both peaks in the pressure bucket so an idle live sample cannot erase a burst.
    var peakIn: Float?
    var peakOut: Float?
    var pressure: MemoryPressure

    mutating func record(inbound: Double?, outbound: Double?) {
        if let inbound { peakIn = max(peakIn ?? 0, Float(inbound)) }
        if let outbound { peakOut = max(peakOut ?? 0, Float(outbound)) }
    }
}

struct MemorySnapshot: Sendable {
    let current: MemoryReading
    let pressureHistory: [PressurePoint]
    let swapInRate: Double?
    let swapOutRate: Double?
    let consumers: [MemoryConsumer]
    let growing: [MemoryConsumer]
    let alert: Alert?

    enum Alert: Equatable, Sendable {
        case critical, growth(MemoryConsumer)
    }

    var badge: MemoryPressure {
        if current.pressure == .critical { return .critical }
        if current.pressure == .warning || growing.first?.rapid == true { return .warning }
        return .normal
    }
}

/// Keep half-hour pressure history and only the five minutes of footprints needed
/// for growth. Extra live and pressure samples must not shorten either window.
struct MemoryHistory {
    private var points: [PressurePoint] = []
    private var history: [MemoryReading] = []
    private var previous: MemoryReading?
    private var rapidSince: [MemoryIdentity: TimeInterval] = [:]
    private var lastGrowthAlert: TimeInterval?
    private var critical = false

    mutating func record(_ sample: MemoryReading) -> MemorySnapshot {
        let now = sample.time
        if let previous, now < previous.time || now - previous.time > 90 {
            self = MemoryHistory()
        }
        func rate(_ old: UInt64?, _ new: UInt64?) -> Double? {
            guard let previous, let old, let new, new >= old, now > previous.time else { return nil }
            return Double(new - old) / (now - previous.time)
        }
        let inbound = rate(previous?.swapIn, sample.swapIn)
        let outbound = rate(previous?.swapOut, sample.swapOut)
        previous = sample
        points.removeAll { now - $0.time > 1800 }
        history.removeAll { now - $0.time > 300 }
        if let last = points.last, now - last.time < 25 {
            points[points.count - 1].pressure = sample.pressure
        } else {
            points.append(PressurePoint(time: now, pressure: sample.pressure))
        }
        points[points.count - 1].record(inbound: inbound, outbound: outbound)
        if history.last.map({ now - $0.time >= 25 }) ?? true {
            history.append(sample)
        }

        var consumers: [MemoryConsumer] = sample.footprints.map { id, bytes -> MemoryConsumer in
            let first = history.first { $0.time < now && $0.footprints[id] != nil }
            let baseline = first?.footprints[id]
            return MemoryConsumer(id: id, bytes: bytes,
                                  growth: baseline.map { bytes > $0 ? bytes - $0 : 0 },
                                  interval: now - (first?.time ?? now))
        }
        consumers.sort { $0.bytes == $1.bytes ? $0.id.pid < $1.id.pid : $0.bytes > $1.bytes }
        var growing = consumers.filter { ($0.growth ?? 0) > 0 }
        growing.sort { ($0.growth ?? 0) > ($1.growth ?? 0) }
        var sustained: MemoryConsumer?
        var rapid: [MemoryIdentity: TimeInterval] = [:]
        for row in growing where row.rapid {
            let start = rapidSince[row.id] ?? now
            rapid[row.id] = start
            if now - start >= 25, sustained == nil { sustained = row }
        }
        rapidSince = rapid
        var alert: MemorySnapshot.Alert?
        if sample.pressure == .critical {
            if !critical { alert = .critical }
            critical = true
        } else if sample.pressure != .unknown {
            critical = false
        }
        if !critical, let sustained, lastGrowthAlert.map({ now - $0 >= 300 }) ?? true {
            alert = .growth(sustained)
            lastGrowthAlert = now
        }
        return MemorySnapshot(current: sample, pressureHistory: points,
                              swapInRate: inbound, swapOutRate: outbound,
                              consumers: consumers, growing: growing, alert: alert)
    }
}
