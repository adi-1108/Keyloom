import Darwin
import Foundation

/// Standalone local sampler. The app itself never gathers or writes usage data.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
let args = Array(CommandLine.arguments.dropFirst())
guard (1...2).contains(args.count), let pid = pid_t(args[0]), pid > 1,
    let count = Int(args.count == 2 ? args[1] : "11"), (1...120).contains(count)
else {
    fail("Usage: swift Tests/IdleMemory.swift PID [1-120 samples]")
}
struct Sample: Encodable {
    let residentBytes: UInt64
    let physicalFootprintBytes: UInt64
}
var samples = [Sample]()
var startTime: UInt64?
for index in 0..<count {
    if index > 0 { Thread.sleep(forTimeInterval: 1) }
    var usage = rusage_info_v2()
    let result = withUnsafeMutablePointer(to: &usage) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
        }
    }
    guard result == 0, usage.ri_phys_footprint > 0, usage.ri_resident_size > 0 else {
        fail("Cannot read memory for that process.")
    }
    if let startTime, startTime != usage.ri_proc_start_abstime { fail("Process changed.") }
    startTime = usage.ri_proc_start_abstime
    samples.append(Sample(residentBytes: usage.ri_resident_size, physicalFootprintBytes: usage.ri_phys_footprint))
}
print(String(decoding: try JSONEncoder().encode(samples), as: UTF8.self))
