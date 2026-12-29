import Darwin
import Foundation

/// A process of another user, such as WindowServer. macOS refuses its footprint to
/// this app, so the size comes from `top` (ADR-008). It is information only: the app
/// cannot quit these processes and never offers to.
struct SystemProcess: Identifiable, Equatable, Sendable {
    let pid: pid_t
    let name: String
    let bytes: UInt64
    var id: pid_t { pid }
}

/// Parser for `top -l 1 -stats pid,mem,uid,command`. The summary lines above the table
/// are skipped. An unexpected header means the output changed, so the parser gives up
/// instead of guessing the columns.
enum TopParser {
    static let columns = ["PID", "MEM", "UID", "COMMAND"]

    static func parse(_ output: String, excluding user: uid_t) -> [SystemProcess]? {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let header = lines.lastIndex(where: { $0.split(separator: " ").map(String.init) == columns }) else { return nil }
        var parsed = false
        let rows = lines[(header + 1)...].compactMap { line -> SystemProcess? in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = pid_t(fields[0]), let bytes = bytes(fields[1]),
                  let owner = uid_t(fields[2]) else { return nil }
            parsed = true
            guard owner != user else { return nil }
            return SystemProcess(pid: pid, name: fields[3].trimmingCharacters(in: .whitespaces), bytes: bytes)
        }
        return parsed ? rows : nil
    }

    /// "8982M", "10G" or "1280K+". The sign marks a change since the previous sample.
    static func bytes(_ text: Substring) -> UInt64? {
        var text = text
        if let last = text.last, last == "+" || last == "-" { text.removeLast() }
        let shift: Double? = switch text.last {
        case "B": 0
        case "K": 10
        case "M": 20
        case "G": 30
        case "T": 40
        default: nil
        }
        guard let shift, let value = Double(text.dropLast()), value >= 0, value < 1_048_576 else { return nil }
        return UInt64(value * exp2(shift))
    }
}

/// Runs `/usr/bin/top` once. It is Apple's setuid tool and prints sizes that any user
/// may see in Terminal. A pass takes about 1.5 s, so it never runs in the background.
/// It keeps the default priority: at utility QoS a busy Mac stretched a pass to 9 s.
enum TopRunner {
    static let executable = "/usr/bin/top"
    static let arguments = ["-l", "1", "-F", "-R", "-o", "mem", "-stats", "pid,mem,uid,command"]
    static let timeoutSeconds: TimeInterval = 20

    static func run() async throws -> String {
        try await ToolInvocation.run(executable, arguments: arguments, timeout: timeoutSeconds)
    }
}

/// Reads the largest system processes when Memory opens and once a minute while it stays
/// visible. Any failure hides the section until the next pass.
@MainActor
final class SystemProcessModel: ObservableObject {
    struct Reading: Equatable {
        let time: TimeInterval
        let processes: [SystemProcess]
    }

    static let interval: TimeInterval = 60
    static let limit = 3
    static let minimumBytes: UInt64 = 256 << 20

    @Published private(set) var reading: Reading?

    private let run: () async throws -> String
    private let resolveName: (pid_t) -> String?
    private let now: () -> TimeInterval
    private let sleep: (TimeInterval) async throws -> Void
    private var task: Task<Void, Never>?

    var isRunning: Bool { task != nil }

    init(run: @escaping () async throws -> String = { try await TopRunner.run() },
         resolveName: @escaping (pid_t) -> String? = SystemProcessModel.executableName,
         now: @escaping () -> TimeInterval = { Date.timeIntervalSinceReferenceDate },
         sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.run = run
        self.resolveName = resolveName
        self.now = now
        self.sleep = sleep
    }

    func start() {
        guard task == nil else { return }
        // Reopening within a minute keeps the last reading and its schedule.
        let age = reading.map { now() - $0.time } ?? Self.interval
        let fresh = age >= 0 && age < Self.interval
        if !fresh { reading = nil }
        task = Task { [weak self, sleep] in
            if fresh { try? await sleep(Self.interval - age) }
            while !Task.isCancelled {
                await self?.pass()
                if self == nil || Task.isCancelled { return }
                try? await sleep(Self.interval)
            }
        }
    }

    /// Cancelling also terminates a running `top`.
    func stop() {
        task?.cancel()
        task = nil
    }

    /// One run and publish. Internal so tests can step it without the loop.
    func pass() async {
        let output = try? await run()
        guard !Task.isCancelled else { return }
        guard let output, let rows = TopParser.parse(output, excluding: getuid()) else {
            reading = nil
            return
        }
        let largest = rows.filter { $0.bytes >= Self.minimumBytes }
            .sorted { $0.bytes == $1.bytes ? $0.pid < $1.pid : $0.bytes > $1.bytes }
            .prefix(Self.limit)
            // `top` cuts names at 16 characters.
            .map { SystemProcess(pid: $0.pid, name: resolveName($0.pid) ?? $0.name, bytes: $0.bytes) }
        reading = Reading(time: now(), processes: largest)
    }

    nonisolated static func executableName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).lastPathComponent
    }

    deinit { task?.cancel() }
}
