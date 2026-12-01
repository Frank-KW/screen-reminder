// Adapted from AirStats' ThermalCollector. See AirStats-LICENSE.txt.
import Foundation
import IOKit

/// One read-only SMC connection for the lifetime of a full-screen sampling session.
final class CPUTemperatureReader {
    private struct Sensor {
        let key: UInt32
        let size: UInt32
        let type: UInt32
    }

    private var connection: io_connect_t = 0
    private var sensors: [Sensor] = []
    private let request = UnsafeMutableRawPointer.allocate(byteCount: Layout.size, alignment: 16)
    private let reply = UnsafeMutableRawPointer.allocate(byteCount: Layout.size, alignment: 16)

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS,
              let count = keyCount(), count <= 16_384 else { return }

        let intel = ["TC0P", "TC0D", "TC0E", "TC0F"]
        let keys = (0..<count).compactMap(keyName).filter {
            $0.hasPrefix("Tp") || $0.hasPrefix("Te") || intel.contains($0)
        }.sorted()
        sensors = Self.evenlySampled(keys, cap: 7).compactMap { name in
            guard let key = Self.fourCharCode(name), let info = keyInfo(for: key) else { return nil }
            return Sensor(key: key, size: info.size, type: info.type)
        }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
        request.deallocate()
        reply.deallocate()
    }

    func averageCelsius() -> Double? {
        let values = sensors.compactMap { read(key: $0.key, dataSize: $0.size, dataType: $0.type) }
            .filter { (10...130).contains($0) }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Picks `cap` items spread across `items`, keeping the first and last.
    private static func evenlySampled<T>(_ items: [T], cap: Int) -> [T] {
        guard cap > 0 else { return [] }
        guard items.count > cap else { return items }
        guard cap > 1 else { return [items[items.count / 2]] }
        let stride = Double(items.count - 1) / Double(cap - 1)
        return (0..<cap).map { items[Int((Double($0) * stride).rounded())] }
    }

    // MARK: SMC transport

    /// Byte offsets into the 80-byte `AppleSMC` request/reply struct. Expressed as raw
    /// offsets rather than a Swift struct because Swift makes no guarantee that its
    /// field layout matches the C one the kernel expects, and getting that wrong would
    /// silently read the wrong bytes instead of failing.
    private enum Layout {
        static let size = 80
        static let key = 0
        static let dataSize = 28
        static let dataType = 32
        static let result = 40
        static let command = 42
        static let index = 44
        static let payload = 48
        static let payloadCapacity = 32
    }

    private enum Command {
        static let read: UInt8 = 5
        static let keyByIndex: UInt8 = 8
        static let keyInfo: UInt8 = 9
    }

    /// Issues one SMC transaction. Returns false when the kernel call fails or the SMC
    /// itself reports a non-zero result — an unknown key lands here, which is exactly
    /// how this degrades on hardware whose key set differs.
    @discardableResult
    private func transact(key: UInt32, command: UInt8,
                          dataSize: UInt32 = 0, dataType: UInt32 = 0, index: UInt32 = 0) -> Bool {
        guard connection != 0 else { return false }

        memset(request, 0, Layout.size)
        request.storeBytes(of: key, toByteOffset: Layout.key, as: UInt32.self)
        request.storeBytes(of: dataSize, toByteOffset: Layout.dataSize, as: UInt32.self)
        request.storeBytes(of: dataType, toByteOffset: Layout.dataType, as: UInt32.self)
        request.storeBytes(of: command, toByteOffset: Layout.command, as: UInt8.self)
        request.storeBytes(of: index, toByteOffset: Layout.index, as: UInt32.self)

        var replySize = Layout.size
        let kr = IOConnectCallStructMethod(connection, 2, request, Layout.size, reply, &replySize)
        guard kr == kIOReturnSuccess, replySize == Layout.size else { return false }
        return reply.loadUnaligned(fromByteOffset: Layout.result, as: UInt8.self) == 0
    }

    private func keyCount() -> UInt32? {
        guard let key = Self.fourCharCode("#KEY"), let info = keyInfo(for: key),
              transact(key: key, command: Command.read, dataSize: info.size, dataType: info.type),
              info.size == 4 else { return nil }
        // The directory size is one of the few big-endian payloads the SMC returns.
        return UInt32(bigEndian: reply.loadUnaligned(fromByteOffset: Layout.payload, as: UInt32.self))
    }

    private func keyName(at index: UInt32) -> String? {
        guard transact(key: 0, command: Command.keyByIndex, index: index) else { return nil }
        return Self.string(from: reply.loadUnaligned(fromByteOffset: Layout.key, as: UInt32.self))
    }

    private func keyInfo(for key: UInt32) -> (size: UInt32, type: UInt32)? {
        guard transact(key: key, command: Command.keyInfo) else { return nil }
        let size = reply.loadUnaligned(fromByteOffset: Layout.dataSize, as: UInt32.self)
        let type = reply.loadUnaligned(fromByteOffset: Layout.dataType, as: UInt32.self)
        guard size > 0, size <= UInt32(Layout.payloadCapacity) else { return nil }
        return (size, type)
    }

    private func read(key: UInt32, dataSize: UInt32, dataType: UInt32) -> Double? {
        guard transact(key: key, command: Command.read, dataSize: dataSize, dataType: dataType) else { return nil }
        let payload = reply.advanced(by: Layout.payload)

        switch Self.string(from: dataType) {
        case "flt ":
            guard dataSize == 4 else { return nil }
            let value = Double(Float(bitPattern: UInt32(littleEndian:
                payload.loadUnaligned(as: UInt32.self))))
            return value.isFinite ? value : nil
        case "ui8 ", "ui8":
            guard dataSize == 1 else { return nil }
            return Double(payload.loadUnaligned(as: UInt8.self))
        case "ui16":
            guard dataSize == 2 else { return nil }
            return Double(UInt16(bigEndian: payload.loadUnaligned(as: UInt16.self)))
        case "sp78":
            // Intel-era signed 8.8 fixed point, kept so legacy CPU/GPU keys decode.
            guard dataSize == 2 else { return nil }
            return Double(Int16(bigEndian: payload.loadUnaligned(as: Int16.self))) / 256.0
        default:
            return nil
        }
    }

    private static func fourCharCode(_ name: String) -> UInt32? {
        let bytes = Array(name.utf8)
        guard bytes.count == 4 else { return nil }
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func string(from code: UInt32) -> String {
        let bytes = [UInt8(truncatingIfNeeded: code >> 24), UInt8(truncatingIfNeeded: code >> 16),
                     UInt8(truncatingIfNeeded: code >> 8), UInt8(truncatingIfNeeded: code)]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7f }) else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }
}
