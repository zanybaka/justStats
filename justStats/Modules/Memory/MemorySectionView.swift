import SwiftUI
import UserNotifications

struct MemorySectionView: View {
    @ObservedObject var monitor: MemoryMonitor
    @State private var message: String?
    @State private var expanded = false
    @State private var confirmation: MemoryApp?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let snapshot = monitor.snapshot {
                summary(snapshot)
                if snapshot.consumers.isEmpty {
                    Text("Process data unavailable").foregroundStyle(.secondary)
                } else {
                    heading("Fastest growing", detail: "Up to 5 min")
                    let changes = snapshot.growing.prefix(3).filter { ($0.growth ?? 0) >= 1 << 20 }
                    if changes.isEmpty {
                        Text(snapshot.consumers.first?.growth == nil ? "Measuring changes…" : "No increase of 1 MiB or more")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(changes) { consumer in
                        row(consumer, growth: true)
                    }
                    Divider()
                    heading("Top consumers", detail: "Footprint")
                    ForEach(snapshot.consumers.prefix(expanded ? 20 : 5)) { consumer in
                        row(consumer, growth: false)
                    }
                    if snapshot.consumers.count > 5 {
                        Button(expanded ? "Show fewer" : "Show top \(min(20, snapshot.consumers.count))") { expanded.toggle() }
                            .hoverIconButtonStyle()
                            .foregroundStyle(Color.accentColor)
                            .font(.caption)
                    }
                }
                if let model = monitor.systemProcesses {
                    SystemProcessesView(model: model, now: snapshot.current.time)
                }
            } else {
                Text("Reading memory usage…").foregroundStyle(.secondary)
            }
            if let message {
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                MemoryNotificationControl(notifications: monitor.notifications)
                    .hoverIconButtonStyle()
                Spacer()
                Button("Activity Monitor") {
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor"),
                          NSWorkspace.shared.open(url) else {
                        message = "Could not open Activity Monitor."
                        return
                    }
                }
                .hoverIconButtonStyle()
            }
            .font(.callout)
            .foregroundStyle(Color.accentColor)
            MemoryDeliveryStatus(notifications: monitor.notifications)
        }
        .padding(DiskMetrics.cardPadding)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: DiskMetrics.cardCornerRadius))
        .alert("Force quit \(confirmation?.name ?? "app")?", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { target in
            Button("Cancel", role: .cancel) {}
            Button("Force Quit", role: .destructive) { act(.forceQuit, on: target) }
        } message: { _ in
            Text("You will lose any unsaved changes in this app.")
        }
    }

    private func heading(_ title: String, detail: String) -> some View {
        HStack {
            Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func summary(_ snapshot: MemorySnapshot) -> some View {
        let reading = snapshot.current
        return VStack(spacing: 8) {
            HStack {
                Label("Memory pressure", systemImage: "memorychip").fontWeight(.semibold)
                Spacer()
                Text(reading.pressure.rawValue).fontWeight(.medium)
                    .foregroundStyle(color(reading.pressure))
            }
            Canvas { context, size in
                let history = snapshot.pressureHistory
                let step = size.width / 60
                for point in history {
                    let pressure = point.pressure
                    let fraction: CGFloat = switch pressure {
                    case .normal: 0.3
                    case .warning: 0.63
                    case .critical: 1
                    case .unknown: 0.08
                    }
                    let height = size.height * fraction
                    let age = reading.time - point.time
                    let x = (size.width - step) * (1 - age / 1800)
                    let rect = CGRect(x: x, y: size.height - height,
                                      width: max(1, step - 1), height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color(pressure)))
                }
            }
            .frame(height: 26)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 3))
            .help("Memory pressure over the last 30 minutes or since launch")
            .accessibilityHidden(true)
            HStack {
                Text("30 min ago")
                Spacer()
                Text("Now")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.top, -5)
            Grid(horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    metric("Physical RAM", MemoryFormat.bytes(ProcessInfo.processInfo.physicalMemory))
                        .gridCellColumns(2)
                }
                GridRow {
                    metric("Free RAM", reading.free.map(MemoryFormat.bytes))
                        .help("Unused physical memory, already included in Available RAM.")
                    metric("Available RAM", reading.availableBytes().map { "≈ " + MemoryFormat.bytes($0) })
                        .help("Estimated free RAM plus file-backed memory macOS can reclaim. Some pages may need to be written or read again. Check memory pressure for signs of a shortage.")
                }
                GridRow {
                    metric("Wired", reading.wired.map(MemoryFormat.bytes))
                        .help("Memory that must stay in RAM.")
                    metric("Compressed", reading.compressed.map(MemoryFormat.bytes))
                }
            }
            Divider()
            SwapActivityView(points: snapshot.pressureHistory, now: reading.time, used: reading.swap,
                             inbound: snapshot.swapInRate, outbound: snapshot.swapOutRate)
        }
        .padding(.bottom, 2)
    }

    private func color(_ pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        case .unknown: .secondary
        }
    }

    private func metric(_ label: String, _ value: String?) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value ?? "—").monospacedDigit()
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    private func row(_ consumer: MemoryConsumer, growth: Bool) -> some View {
        let target = MemoryApp(consumer.id)
        return HStack(spacing: 6) {
            if let icon = target.app?.icon {
                Image(nsImage: icon).resizable().frame(width: 17, height: 17).accessibilityHidden(true)
            } else {
                Image(systemName: "gearshape.2").frame(width: 17).foregroundStyle(.secondary)
            }
            Text(target.name).lineLimit(1).truncationMode(.middle)
                .help("\(target.name) (PID \(target.id.pid))")
            Spacer(minLength: 0)
            if growth, let gain = consumer.growth {
                Text("+\(MemoryFormat.bytes(gain))")
                    .foregroundStyle(consumer.rapid ? Color.red : consumer.highlighted ? .orange : .primary)
                    .fontWeight(consumer.highlighted ? .bold : .regular)
                    .help("Increase in \(MemoryFormat.duration(consumer.interval))")
            }
            Text(MemoryFormat.bytes(consumer.bytes)).foregroundStyle(growth ? .secondary : .primary)
            if target.app != nil {
                Menu {
                    Button("Show \(target.name)") { act(.activate, on: target) }
                    Divider()
                    Button("Quit \(target.name)") { act(.quit, on: target) }
                    Button("Force Quit…", role: .destructive) { confirmation = target }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .modifier(MemoryMenuHover())
                .accessibilityLabel("Actions for \(target.name)")
            } else {
                Color.clear.frame(width: 24, height: 1)
            }
        }
        .font(.callout)
        .monospacedDigit()
    }

    private func act(_ action: MemoryApp.Action, on target: MemoryApp) {
        message = target.perform(action) ? nil : "Could not contact \(target.name). It may have quit."
        monitor.refresh()
    }
}

/// Largest processes of other users. They are read less often than the rows above,
/// so the header says how old the numbers are.
struct SystemProcessesView: View {
    @ObservedObject var model: SystemProcessModel
    let now: TimeInterval

    var body: some View {
        if let reading = model.reading, !reading.processes.isEmpty {
            Divider()
            HStack {
                Text("System processes").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(Self.updated(now - reading.time)).font(.caption).foregroundStyle(.secondary)
            }
            .help("Largest processes outside your account, such as macOS services. Read once a minute with the top tool. justStats cannot quit them.")
            ForEach(reading.processes) { process in
                HStack(spacing: 6) {
                    Image(systemName: "gearshape.2").frame(width: 17).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(process.name).lineLimit(1).truncationMode(.middle)
                        .help("\(process.name) (PID \(process.pid))")
                    Spacer(minLength: 0)
                    Text(MemoryFormat.bytes(process.bytes))
                    Color.clear.frame(width: 24, height: 1)
                }
                .font(.callout)
                .monospacedDigit()
                .accessibilityElement(children: .combine)
            }
        }
    }

    static func updated(_ age: TimeInterval) -> String {
        age < 5 ? "Updated just now" : "Updated \(MemoryFormat.duration(age)) ago"
    }
}

private struct MemoryMenuHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .frame(width: 24, height: 20)
            .contentShape(Rectangle())
            .rowHoverHighlight(hovering, cornerRadius: 5)
            .onHover { hovering = $0 }
            .clickableCursor()
    }
}

private struct MemoryDeliveryStatus: View {
    @ObservedObject var notifications: MemoryNotifications

    var body: some View {
        if let message = notifications.result.message {
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MemoryNotificationControl: View {
    @ObservedObject var notifications: MemoryNotifications
    @State private var status: UNAuthorizationStatus?

    var body: some View {
        Group {
            if status == .denied {
                Button("Notifications off") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .help("Open Notifications in System Settings")
            } else if let status {
                Button(status == .notDetermined ? "Enable & test" : "Test alert") {
                    Task {
                        await notifications.testDelivery()
                        await update()
                    }
                }
                .disabled(notifications.result == .checking)
                .help("Send a real test notification without changing memory pressure.")
            } else {
                Text("Checking alerts…").foregroundStyle(.secondary)
            }
        }
        .task { await update() }
    }

    private func update() async {
        status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}

private struct SwapActivityView: View {
    let points: [PressurePoint]
    let now: TimeInterval
    let used: UInt64?
    let inbound: Double?
    let outbound: Double?
    @State private var hoverAge: TimeInterval?

    private var selected: PressurePoint? {
        guard let hoverAge, let nearest = points.min(by: {
            abs(now - $0.time - hoverAge) < abs(now - $1.time - hoverAge)
        }), abs(now - nearest.time - hoverAge) <= 16 else { return nil }
        return nearest
    }

    var body: some View {
        let point = selected
        let peak = points.reduce(Float.zero) { max($0, $1.peakIn ?? 0, $1.peakOut ?? 0) }
        VStack(spacing: 4) {
            HStack {
                Text("Swap activity").fontWeight(.semibold)
                Spacer()
                Text("Swap used  \(used.map(MemoryFormat.bytes) ?? "—")")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Disk space currently occupied by swap.")
            }
            HStack {
                rate("Swap in", symbol: "arrow.up", color: .blue,
                     value: point == nil ? inbound : point?.peakIn.map(Double.init))
                    .help("Pages brought back from swap into memory. Blue bars above the line show interval peaks.")
                Spacer(minLength: 4)
                rate("Swap out", symbol: "arrow.down", color: .orange,
                     value: point == nil ? outbound : point?.peakOut.map(Double.init))
                    .help("Pages moved to swap. Orange bars below the line show interval peaks. Zero means no new writes.")
            }
            .font(.caption)
            GeometryReader { proxy in
                Canvas { context, size in
                    let mid = size.height / 2
                    let width = size.width / 60
                    let scale = mid / CGFloat(max(1, peak))
                    for bucket in points {
                        let x = (size.width - width) * (1 - (now - bucket.time) / 1800)
                        if bucket.time == point?.time {
                            context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)),
                                         with: .color(.primary.opacity(0.18)))
                        }
                        if bucket.peakIn != nil || bucket.peakOut != nil {
                            context.fill(Path(CGRect(x: x, y: mid - 0.5, width: width, height: 1)),
                                         with: .color(.secondary))
                        }
                        func bar(_ rate: Float?, above: Bool, color: Color) {
                            guard let rate, rate > 0 else { return }
                            let height = max(1.5, CGFloat(rate) * scale)
                            let rect = CGRect(x: x, y: above ? mid - height : mid,
                                              width: max(1, width - 1), height: height)
                            context.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(color))
                        }
                        bar(bucket.peakIn, above: true, color: .blue)
                        bar(bucket.peakOut, above: false, color: .orange)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let location) = phase, proxy.size.width > 0 {
                        let column = proxy.size.width / 60
                        let fraction = Double((location.x - column / 2) / (proxy.size.width - column))
                        hoverAge = min(1800, max(0, (1 - fraction) * 1800))
                    } else { hoverAge = nil }
                }
            }
            .frame(height: 44)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 3))
            .help("Hover to see peak swap rates for each interval over the last 30 minutes. Both directions use the same scale.")
            HStack {
                Text("30 min ago")
                Spacer()
                if let point {
                    Text("Peaks · \(MemoryFormat.duration(now - point.time)) ago")
                } else if peak > 0 {
                    Text("Peak \(RateFormat.text(bytesPerSecond: Double(peak)))")
                } else if inbound == nil && outbound == nil {
                    Text("Collecting…")
                }
                Spacer()
                Text("Now")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func rate(_ title: String, symbol: String, color: Color, value: Double?) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).fontWeight(.bold).foregroundStyle(color).accessibilityHidden(true)
            Text(title).foregroundStyle(.secondary)
            Text(value.map { RateFormat.text(bytesPerSecond: $0) } ?? "—").monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
