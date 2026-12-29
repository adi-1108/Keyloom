import AppKit

/// Only the operating system knows which objects their owners marked volatile.
/// The session tests substitute all three operations and never purge the Mac.
struct MemoryBackend: Sendable {
    let purgeableBytes: @Sendable () -> UInt64
    let isCritical: @Sendable () -> Bool
    let releaseVolatile: @Sendable () -> kern_return_t

    static let system = MemoryBackend(
        purgeableBytes: {
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            var stats = vm_statistics64_data_t()
            let words = MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.stride
            var count = mach_msg_type_number_t(words)
            let result = withUnsafeMutablePointer(to: &stats) {
                $0.withMemoryRebound(to: integer_t.self, capacity: words) {
                    host_statistics64(host, HOST_VM_INFO64, $0, &count)
                }
            }
            // Older kernels can return fewer trailing fields. Unwritten fields stay zero.
            guard result == KERN_SUCCESS else { return 0 }
            return UInt64(stats.purgeable_count) * UInt64(getpagesize())
        },
        isCritical: {
            // Recheck at execution time. Missing or unfamiliar readings fail closed.
            var level: UInt32 = 0
            var size = MemoryLayout.size(ofValue: level)
            return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
                && size == MemoryLayout<UInt32>.size && level == DispatchSource.MemoryPressureEvent.critical.rawValue
        },
        releaseVolatile: {
            // Despite the task argument, this operation covers ALL volatile objects system-wide.
            var state: Int32 = 0
            return vm_purgable_control(mach_task_self_, 0, VM_PURGABLE_PURGE_ALL, &state)
        })
}

@MainActor final class MemoryCleanup: ObservableObject {
    enum Scope: UInt64 {
        case off = 0
        case keyloom = 1
        case mac = 2
    }
    private static let preference = "memoryCleanupScope"
    private static let lastRequest = "lastVolatileMemoryRequest"
    private let backend: MemoryBackend
    private let palette: Palette
    private var source: DispatchSourceMemoryPressure?
    private var worker: Task<Void, Never>?
    private var macPending = false
    private var lastTrim: TimeInterval?
    var busy: Bool { worker != nil || macPending }
    @Published private(set) var requestFailed = false
    @Published var scope: Scope {
        didSet {
            UserDefaults.standard.set(scope.rawValue, forKey: Self.preference)
            cancel()
            requestFailed = false
            if scope == .off { palette.conserveMemory = false }
        }
    }

    init(palette: Palette, backend: MemoryBackend = .system) {
        self.palette = palette
        self.backend = backend
        let saved = UserDefaults.standard.object(forKey: Self.preference) as? UInt64
        scope = saved.flatMap(Scope.init(rawValue:)) ?? .keyloom
    }

    func start() {
        guard source == nil else { return }
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source = pressure
        pressure.setEventHandler { [weak self] in
            guard let self, let source = self.source else { return }
            self.respond(to: source.data)
        }
        pressure.activate()
    }

    func stop() {
        source?.cancel()
        source = nil
        cancel()
        palette.conserveMemory = false
    }

    private func cancel() {
        worker?.cancel()
        worker = nil
    }

    func respond(to event: DispatchSource.MemoryPressureEvent) {
        guard scope != .off, event == .warning || event == .critical else {
            cancel()
            palette.conserveMemory = false
            return
        }
        palette.conserveMemory = true
        if macPending {
            if event == .warning { cancel() }
            return
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        let elapsed = lastTrim.map { UInt64(max(0, uptime - $0)) } ?? UInt64.max
        // Keep the Mac-wide cooldown across the editor's automatic menu-bar restart.
        let previous = UserDefaults.standard.object(forKey: Self.lastRequest) as? Date
        let age = previous.map { UInt64(max(0, -$0.timeIntervalSinceNow)) } ?? UInt64.max
        let bytes = scope == .mac && event == .critical ? backend.purgeableBytes() : 0
        let plan = kl_memory_plan(scope.rawValue, UInt64(event.rawValue), elapsed, age, bytes)
        guard plan == 1 || plan == 2 else { return }

        lastTrim = uptime
        refreshAppNames()
        cancel()
        macPending = plan == 2
        worker = Task.detached(priority: .utility) { [weak self, backend, macPending] in
            if !Task.isCancelled { _ = malloc_zone_pressure_relief(nil, 0) }
            var failure: Bool?
            if macPending && !Task.isCancelled && backend.isCritical() && !Task.isCancelled {
                failure = backend.releaseVolatile() != KERN_SUCCESS
            }
            await self?.finished(mac: macPending, failure: failure)
        }
    }

    private func finished(mac: Bool, failure: Bool?) {
        if mac { macPending = false }
        // A downgrade can race the kernel call. Only an actual attempt starts the cooldown.
        if failure != nil { UserDefaults.standard.set(Date(), forKey: Self.lastRequest) }
        guard !Task.isCancelled else { return }
        if let failure { requestFailed = failure }
        worker = nil
    }
}
