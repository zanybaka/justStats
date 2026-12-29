import AppKit
import UserNotifications

/// ADR-008. The disk timer supplies background ticks. Only the visible tab owns
/// a fast timer. Coalesce requests and keep the system calls off the main actor.
@MainActor
final class MemoryMonitor: ObservableObject {
    @Published private(set) var snapshot: MemorySnapshot?
    let notifications = MemoryNotifications()
    /// Nil in tests that do not need it, so they never start `top`.
    let systemProcesses: SystemProcessModel?
    private var history = MemoryHistory()
    private var timer: Timer?
    private var events: DispatchSourceMemoryPressure?
    private var sampling = false
    private var pending = false
    private let read: @Sendable () -> MemoryReading
    var onBadge: (MemoryPressure) -> Void = { _ in }
    var onAlert: (MemorySnapshot.Alert, [MemoryConsumer]) -> Void = { _, _ in }
    var isLive: Bool { timer != nil }

    init(systemProcesses: SystemProcessModel? = nil,
         read: @escaping @Sendable () -> MemoryReading = { SystemMemory.read() }) {
        self.systemProcesses = systemProcesses
        self.read = read
    }

    func listen() {
        guard events == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in self?.refresh() }
        events = source
        source.activate()
    }

    func setLive(_ live: Bool) {
        guard live != isLive else { return }
        timer?.invalidate()
        timer = nil
        guard live else {
            systemProcesses?.stop()
            return
        }
        systemProcesses?.start()
        refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func backgroundTick() {
        if !isLive { refresh() }
    }

    func refresh() {
        guard !sampling else { pending = true; return }
        sampling = true
        Task { [weak self, read] in
            let sample = await Task.detached(priority: .utility, operation: read).value
            guard let self else { return }
            let result = history.record(sample)
            if snapshot?.badge != result.badge { onBadge(result.badge) }
            snapshot = result
            if let alert = result.alert { onAlert(alert, result.consumers) }
            sampling = false
            if pending {
                pending = false
                refresh()
            }
        }
    }

    deinit {
        timer?.invalidate()
        events?.cancel()
    }
}

enum MemoryFormat {
    static func bytes(_ value: UInt64) -> String {
        if value < 1 << 20 { return value == 0 ? "0 MiB" : "<1 MiB" }
        if value < 1 << 30 { return "\(value >> 20) MiB" }
        return String(format: "%.1f GiB", Double(value) / 1073741824)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let seconds = Int(seconds)
        if seconds < 60 { return "\(seconds)s" }
        return seconds % 60 == 0 ? "\(seconds / 60)m" : "\(seconds / 60)m \(seconds % 60)s"
    }
}

final class MemoryNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    enum TestResult: Equatable {
        case idle, checking, delivered, unconfirmed, denied, failed

        var message: String? {
            switch self {
            case .idle: nil
            case .checking: "Checking delivery…"
            case .delivered: "Test delivered. Focus or notification settings may hide the banner."
            case .unconfirmed: "Delivery not confirmed. Check Notification Center and System Settings."
            case .denied: "Allow notifications in System Settings to test alerts."
            case .failed: "Could not send the test alert. Try again."
            }
        }
    }

    @MainActor @Published private(set) var result: TestResult = .idle
    @MainActor private var testID: String?

    static func testRequest() -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Memory alert test"
        content.body = "This is a test. Click to open Memory in justStats."
        return UNNotificationRequest(identifier: "memory.test." + UUID().uuidString, content: content, trigger: nil)
    }

    @MainActor
    func testDelivery() async {
        let center = UNUserNotificationCenter.current()
        await testDelivery(
            authorize: { try await center.requestAuthorization(options: [.alert]) },
            send: { try await center.add($0) },
            verify: { id in
                try? await Task.sleep(for: .seconds(2))
                return await center.deliveredNotifications().contains { $0.request.identifier == id }
            }
        )
    }

    @MainActor
    func testDelivery(authorize: () async throws -> Bool,
                      send: (UNNotificationRequest) async throws -> Void,
                      verify: (String) async -> Bool) async {
        guard result != .checking else { return }
        result = .checking
        testID = nil
        do {
            guard try await authorize() else { result = .denied; return }
            let request = Self.testRequest()
            testID = request.identifier
            try await send(request)
            let delivered = await verify(request.identifier)
            // A click removes the notification from the delivered list.
            if result == .checking { result = delivered ? .delivered : .unconfirmed }
        } catch { result = .failed }
    }

    @MainActor
    func opened(_ identifier: String) {
        if identifier == testID { result = .delivered }
        openMemory()
    }

    var openMemory: @MainActor () -> Void = {}

    @MainActor
    func post(_ alert: MemorySnapshot.Alert, consumers: [MemoryConsumer]) {
        let content = UNMutableNotificationContent()
        switch alert {
        case .critical:
            content.title = "Critical memory pressure"
            let names = consumers.prefix(3).map { MemoryApp($0.id).name }
            content.body = names.isEmpty ? "Open Memory to check usage." : "Largest consumers: " + names.joined(separator: ", ")
        case .growth(let row):
            content.title = "\(MemoryApp(row.id).name) is using more memory"
            content.body = "Up \(MemoryFormat.bytes(row.growth ?? 0)) in \(MemoryFormat.duration(row.interval)). Open Memory to review."
        }
        let request = UNNotificationRequest(identifier: "memory", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                opened(response.notification.request.identifier)
            }
            completionHandler()
        }
    }
}
