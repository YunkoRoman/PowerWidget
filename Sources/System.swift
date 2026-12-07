import Foundation
import IOKit.pwr_mgt

struct SysSnapshot {
    var cpu: Double?      // percent
    var mem: Double?      // percent
    var disk: Double?     // percent
}

enum SystemStats {
    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks   // user, system, idle, nice
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
        return CPUTicks(busy: busy, total: busy + UInt64(t.2))
    }

    /// Like Activity Monitor's "Memory Used": app memory + wired + compressed.
    static func memoryPercent() -> Double? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        // the counters are not read atomically, so purgeable can briefly exceed internal: compute signed and clamp
        let pages = max(Int64(vm.internal_page_count) - Int64(vm.purgeable_count), 0) + Int64(vm.wire_count) + Int64(vm.compressor_page_count)
        let used = Double(pages) * Double(vm_kernel_page_size)
        return min(100, used / Double(ProcessInfo.processInfo.physicalMemory) * 100)
    }

    /// Used share of the startup volume; purgeable space counts as free, like Finder.
    static func diskPercent() -> Double? {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = v.volumeTotalCapacity, total > 0, let free = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return max(0, min(100, (1 - Double(free) / Double(total)) * 100))
    }
}

/// "Prevent sleep": a power assertion that keeps the display and the Mac awake. Released when switched off or when the app quits.
final class SleepGuard {
    private var id: IOPMAssertionID = 0
    private(set) var isOn = false

    @discardableResult
    func set(_ on: Bool) -> Bool {
        if on == isOn { return true }
        if on {
            let r = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "PowerWidget: prevent sleep" as CFString, &id)
            isOn = r == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(id)
            id = 0
            isOn = false
        }
        return isOn == on
    }
}
