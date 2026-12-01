// Network counters and GPU driver keys adapted from AirStats. See AirStats-LICENSE.txt.
import CoreGraphics
import Darwin
import Foundation
import IOKit.ps
import IOKit.storage
import Metal

struct BytePair: Equatable, Sendable {
    let incoming: UInt64
    let outgoing: UInt64
}

struct TransferRate: Equatable, Sendable {
    var incoming: Double = 0
    var outgoing: Double = 0

    // Difference matching devices individually. A newly attached device can already
    // have gigabytes on its counters, which must never enter the current interval.
    static func between<Key>(_ previous: [Key: BytePair]?, _ current: [Key: BytePair]?,
                             seconds: Double) -> Self? {
        guard let previous, let current, seconds > 0 else { return nil }
        var rate = Self()
        var comparable = false
        for (id, now) in current {
            guard let old = previous[id], now.incoming >= old.incoming,
                  now.outgoing >= old.outgoing else { continue }
            comparable = true
            rate.incoming += Double(now.incoming - old.incoming) / seconds
            rate.outgoing += Double(now.outgoing - old.outgoing) / seconds
        }
        return comparable || current.isEmpty ? rate : nil
    }
}

struct ResourceReadings: Sendable {
    var cpu: Double?
    var gpu: Double?
    var memoryUsed: UInt64?
    var network: TransferRate?
    var disk: TransferRate?
    var power: String?
    var temperature: Double?
    var thermalState: String?
}

actor ResourceSampler {
    private var previousTime: ContinuousClock.Instant?
    private var previousCPU: [UInt32]?
    private var previousNetwork: [String: BytePair]?
    private var previousDisk: [UInt64: BytePair]?
    private var previousGPU: UInt64?
    private lazy var temperatureReader = CPUTemperatureReader()

    func sample() -> ResourceReadings {
        let now = ContinuousClock.now
        let interval = previousTime.map { $0.duration(to: now).components }
        let seconds = interval.map { Double($0.seconds) + Double($0.attoseconds) * 1e-18 } ?? 0
        // Discard the interval after sleep or a long scheduling pause.
        let continuous = seconds > 0 && seconds < 15
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        let cpu = cpuTicks(host)
        let network = networkBytes()
        let disk = diskBytes()
        let gpu = gpuLoad()
        defer {
            previousTime = now
            previousCPU = cpu
            previousNetwork = network
            previousDisk = disk
            previousGPU = gpu?.id
        }

        return ResourceReadings(
            cpu: continuous ? cpuLoad(cpu) : nil,
            gpu: continuous && previousGPU == gpu?.id ? gpu?.fraction : nil,
            memoryUsed: memoryUsed(host),
            network: TransferRate.between(previousNetwork, network, seconds: continuous ? seconds : 0),
            disk: TransferRate.between(previousDisk, disk, seconds: continuous ? seconds : 0),
            power: batteryStatus(),
            temperature: temperatureReader.averageCelsius(),
            thermalState: thermalState()
        )
    }

    private func cpuTicks(_ host: mach_port_t) -> [UInt32]? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return [ticks.0, ticks.1, ticks.2, ticks.3]
    }

    private func cpuLoad(_ ticks: [UInt32]?) -> Double? {
        guard let previousCPU, let ticks else { return nil }
        let deltas = zip(ticks, previousCPU).map { Double($0 &- $1) }
        let total = deltas.reduce(0, +)
        return total > 0 ? 1 - deltas[Int(CPU_STATE_IDLE)] / total : nil
    }

    private func memoryUsed(_ host: mach_port_t) -> UInt64? {
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let free = vm.free_count - min(vm.free_count, vm.speculative_count)
        let reclaimable = (UInt64(free) + UInt64(vm.external_page_count)) * UInt64(vm_page_size)
        let physical = ProcessInfo.processInfo.physicalMemory
        return physical - min(physical, reclaimable)
    }

    private func networkBytes() -> [String: BytePair]? {
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFALLDATA, 0, IFDATA_GENERAL]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        return bytes.withUnsafeMutableBytes { buffer in
            let stride = MemoryLayout<ifmibdata>.size
            guard sysctl(&mib, 6, buffer.baseAddress, &size, nil, 0) == 0,
                  size % stride == 0 else { return nil }
            var result: [String: BytePair] = [:]
            for offset in Swift.stride(from: 0, to: size, by: stride) {
                let record = buffer.loadUnaligned(fromByteOffset: offset, as: ifmibdata.self)
                let name = withUnsafeBytes(of: record.ifmd_name) {
                    String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
                }
                // macOS Ethernet and Wi-Fi ports use enN. Omit tunnels, bridges and
                // loopback to avoid counting one transfer on multiple interfaces.
                guard name.hasPrefix("en"), record.ifmd_flags & UInt32(IFF_UP) != 0 else { continue }
                result[name] = BytePair(incoming: record.ifmd_data.ifi_ibytes,
                                        outgoing: record.ifmd_data.ifi_obytes)
            }
            return result
        }
    }

    private func diskBytes() -> [UInt64: BytePair]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: [UInt64: BytePair] = [:]
        while case let drive = IOIteratorNext(iterator), drive != 0 {
            defer { IOObjectRelease(drive) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(drive, &id) == KERN_SUCCESS,
                  let stats = IORegistryEntryCreateCFProperty(drive, kIOBlockStorageDriverStatisticsKey as CFString,
                                                              nil, 0)?.takeRetainedValue() as? [String: Any],
                  let read = stats[kIOBlockStorageDriverStatisticsBytesReadKey] as? NSNumber,
                  let written = stats[kIOBlockStorageDriverStatisticsBytesWrittenKey] as? NSNumber else { continue }
            result[id] = BytePair(incoming: read.uint64Value, outgoing: written.uint64Value)
        }
        return result.isEmpty ? nil : result
    }

    private func gpuLoad() -> (id: UInt64, fraction: Double?)? {
        guard let device = CGDirectDisplayCopyCurrentMetalDevice(CGMainDisplayID()) ?? MTLCreateSystemDefaultDevice(),
              let matching = IORegistryEntryIDMatching(device.registryID) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString,
                                                          nil, 0)?.takeRetainedValue() as? [String: Any] else { return nil }
        let keys = ["Device Utilization %", "Device Utilization", "GPU Activity(%)", "GPU Core Utilization"]
        let value = keys.lazy.compactMap { stats[$0] as? NSNumber }.first
        return (device.registryID, value.map { max(0, min(1, $0.doubleValue / 100)) })
    }

    private func batteryStatus() -> String? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            guard let level = info[kIOPSCurrentCapacityKey] as? Double,
                  let full = info[kIOPSMaxCapacityKey] as? Double, full > 0 else { return nil }
            let percent = (level / full).formatted(.percent.precision(.fractionLength(0)))
            return info[kIOPSIsChargingKey] as? Bool == true ? "\(percent) ↑" : percent
        }
        return "AC power"
    }

    private func thermalState() -> String? {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return nil
        }
    }
}
