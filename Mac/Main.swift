import AppKit

@main
enum Keyloom {
    static func main() {
        umask(0o077)
        _ = blood_thread_enter()
        guard blood_last_trap_code() == 0 else { exit(1) }
        defer { blood_thread_leave() }
        var args = Array(CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn_") })
        #if CAPTURE
            if args == ["--benchmark"] || args == ["--benchmark", "smoke"] {
                do { try PanelChecks.benchmark(smoke: args.count == 2) } catch {
                    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                    exit(1)
                }
                return
            }
            if args.count == 2 && args[0] == "--capture" {
                do { try CaptureWindows.write(args[1]) } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
                return
            }
        #endif
        let isolated = ProcessInfo.processInfo.environment["KEYLOOM_HOME"] != nil
        if !isolated, args.count == 2, args[0] == "--after-quit", let pid = pid_t(args[1]), pid > 1 {
            if let previous = NSRunningApplication(processIdentifier: pid) {
                guard previous.bundleURL == Bundle.main.bundleURL else { return }
                let limit = ProcessInfo.processInfo.systemUptime + 10
                while kill(pid, 0) == 0 {
                    if ProcessInfo.processInfo.systemUptime >= limit { return }
                    usleep(50_000)
                }
            }
            args = []
        }
        if isolated || (!args.isEmpty && args != ["--live-check"]) {
            let result = CLI.run(args)
            if result != 0 { exit(result) }
            return
        }
        #if !CLI_ONLY
            let application = NSApplication.shared
            let delegate = AppDelegate()
            application.delegate = delegate
            application.setActivationPolicy(.regular)
            withExtendedLifetime(delegate) { application.run() }
        #endif
    }
}
