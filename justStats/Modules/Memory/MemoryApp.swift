import AppKit

/// Offer actions only on the exact regular application shown in the menu.
@MainActor
struct MemoryApp: Identifiable {
    let id: MemoryIdentity
    let name: String
    let app: NSRunningApplication?

    init(_ id: MemoryIdentity) {
        self.id = id
        let running = NSRunningApplication(processIdentifier: id.pid)
        if let label = running?.localizedName {
            name = label
        } else {
            var buffer = [CChar](repeating: 0, count: 256)
            let size = UInt32(buffer.count)
            name = proc_name(id.pid, &buffer, size) > 0 ? String(cString: buffer) : "Process \(id.pid)"
        }
        if let running, Self.allowed(pid: id.pid, regular: running.activationPolicy == .regular,
                                     bundle: running.bundleIdentifier), !running.isTerminated,
           SystemMemory.usage(id.pid)?.id == id {
            app = running
        } else {
            app = nil
        }
    }

    static func allowed(pid: pid_t, regular: Bool, bundle: String?) -> Bool {
        guard let bundle, !bundle.isEmpty else { return false }
        return pid > 1 && pid != getpid() && regular && bundle != "com.apple.finder"
            && bundle != Bundle.main.bundleIdentifier
    }

    enum Action { case activate, quit, forceQuit }

    func perform(_ action: Action) -> Bool {
        guard let app, !app.isTerminated, app.processIdentifier == id.pid,
              Self.allowed(pid: id.pid, regular: app.activationPolicy == .regular, bundle: app.bundleIdentifier),
              SystemMemory.usage(id.pid)?.id == id else { return false }
        switch action {
        case .activate: return app.activate()
        case .quit: return app.terminate()
        case .forceQuit: return app.forceTerminate()
        }
    }
}
