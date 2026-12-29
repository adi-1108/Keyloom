import AppKit

/// Same-login-session Mach messages. No TCP port, status file, script evaluation or remote client.
/// The GUI owns one port and receives requests on its main run loop.
final class AgentPort {
    struct Reply: Codable {
        var live: LiveStatus?
        var accepted: Bool?
        var error: String?
    }
    private var port: CFMessagePort?
    private var source: CFRunLoopSource?
    private var handler: (([String]) -> Reply)?
    static var bundleID: String {
        Bundle.main.bundleIdentifier ?? "org.keyloom.Keyloom"
    }
    static var applications: [NSRunningApplication] {
        guard ProcessInfo.processInfo.environment["KEYLOOM_HOME"] == nil else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
    }
    private static func name(_ pid: pid_t) -> CFString { "\(bundleID).\(getuid()).\(pid).agent.v1" as CFString }
    // A waiting replacement owns a private, single-use port, never a live control endpoint.
    private static func handoffName(_ ticket: UUID) -> CFString {
        "\(bundleID).\(getuid()).handoff.\(ticket.uuidString)" as CFString
    }
    static func handoffPort(_ ticket: UUID) -> CFMessagePort? {
        CFMessagePortCreateRemote(nil, handoffName(ticket))
    }
    static func authorize(_ port: CFMessagePort) -> Bool {
        (try? send(["begin"], to: port))?.accepted == true
    }
    func listen(ticket: UUID? = nil, _ handle: @escaping ([String]) -> Reply) throws {
        var context = CFMessagePortContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        guard
            let port = CFMessagePortCreateLocal(
                nil, ticket.map(Self.handoffName) ?? Self.name(getpid()),
                { _, _, raw, context in
                    guard let context, let raw, CFDataGetLength(raw) <= 2048,
                        let request = try? JSONDecoder().decode([String].self, from: raw as Data)
                    else { return nil }
                    let owner = Unmanaged<AgentPort>.fromOpaque(context).takeUnretainedValue()
                    guard let reply = owner.handler?(request), let data = try? JSONEncoder().encode(reply) else {
                        return nil
                    }
                    return Unmanaged.passRetained(data as CFData)
                }, &context, nil), let source = CFMessagePortCreateRunLoopSource(nil, port, 0)
        else {
            throw Problem("Local agent controls are unavailable. Reopen Keyloom.")
        }
        handler = handle
        self.port = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
    deinit {
        if let source { CFRunLoopSourceInvalidate(source) }
        if let port { CFMessagePortInvalidate(port) }
    }
    static func request(_ words: [String]) throws -> Reply {
        guard ProcessInfo.processInfo.environment["KEYLOOM_HOME"] == nil else {
            throw Problem("Live commands are disabled with KEYLOOM_HOME.")
        }
        let apps = applications
        guard apps.count == 1, let app = apps.first,
            let remote = CFMessagePortCreateRemote(nil, name(app.processIdentifier))
        else {
            throw Problem("Open one copy of the current Keyloom app first.")
        }
        let reply = try send(words, to: remote)
        guard reply.live?.pid == app.processIdentifier else {
            throw Problem("The running copy changed. Read status again.")
        }
        return reply
    }
    private static func send(_ words: [String], to remote: CFMessagePort) throws -> Reply {
        let data = try JSONEncoder().encode(words)
        guard data.count <= 2048 else { throw Problem("Command arguments are too long.") }
        var result: Unmanaged<CFData>?
        let code = CFMessagePortSendRequest(
            remote, 1, data as CFData, 0.5, 2, CFRunLoopMode.defaultMode.rawValue, &result)
        guard code == kCFMessagePortSuccess, let raw = result?.takeRetainedValue() else {
            throw Problem("Keyloom did not reply. Inspect status before retrying.")
        }
        let reply = try JSONDecoder().decode(Reply.self, from: raw as Data)
        if let error = reply.error { throw Problem(error) }
        return reply
    }
}
