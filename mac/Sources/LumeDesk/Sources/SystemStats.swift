import Darwin
import Foundation

public struct SystemMetrics: Equatable {
    public let cpu: Int
    public let ram: Int
    public let disk: Int

    public init(cpu: Int, ram: Int, disk: Int) {
        self.cpu = cpu
        self.ram = ram
        self.disk = disk
    }
}

public final class SystemStats {
    private var prevCPU: (idle: UInt64, total: UInt64)?
    private let totalMemoryBytes: UInt64
    private let diskPath: String

    public init(diskPath: String = "/System/Volumes/Data") {
        self.diskPath = diskPath
        self.totalMemoryBytes = Self.readHardwareMemSize()
    }

    public func sample() -> SystemMetrics {
        SystemMetrics(
            cpu: readCPUPercent(),
            ram: readRAMPercent(),
            disk: readDiskPercent()
        )
    }

    public func readCPUPercent() -> Int {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let total = user &+ system &+ idle &+ nice

        let previous = prevCPU
        prevCPU = (idle: idle, total: total)

        guard let previous, total > previous.total else {
            return 0
        }
        let dIdle = idle &- previous.idle
        let dTotal = total &- previous.total
        guard dTotal > 0 else { return 0 }

        let pct = 100.0 * (1.0 - Double(dIdle) / Double(dTotal))
        return clampPercent(Int(pct.rounded(.toNearestOrEven)))
    }

    public func readRAMPercent() -> Int {
        guard totalMemoryBytes > 0 else { return 0 }
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }

        let pageSize = UInt64(vm_kernel_page_size)
        let internalPages = UInt64(stats.internal_page_count)
        let purgeablePages = UInt64(stats.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let wiredPages = UInt64(stats.wire_count)
        let compressedPages = UInt64(stats.compressor_page_count)

        let usedBytes = (appPages + wiredPages + compressedPages) * pageSize
        let pct = 100.0 * Double(usedBytes) / Double(totalMemoryBytes)
        return clampPercent(Int(pct.rounded(.toNearestOrEven)))
    }

    public func readDiskPercent() -> Int {
        var st = statfs()
        let path = FileManager.default.fileExists(atPath: diskPath) ? diskPath : "/"
        guard statfs(path, &st) == 0 else { return 0 }

        let bsize = UInt64(st.f_bsize)
        let used = (st.f_blocks > st.f_bfree ? (st.f_blocks - st.f_bfree) : 0) * bsize
        let avail = UInt64(st.f_bavail) * bsize
        let denom = used + avail
        guard denom > 0 else { return 0 }

        let pct = 100.0 * Double(used) / Double(denom)
        return clampPercent(Int(pct.rounded(.toNearestOrEven)))
    }

    private static func readHardwareMemSize() -> UInt64 {
        var memsize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.memsize", &memsize, &size, nil, 0) == 0 {
            return memsize
        }
        return ProcessInfo.processInfo.physicalMemory
    }

    private func clampPercent(_ value: Int) -> Int {
        min(100, max(0, value))
    }
}
