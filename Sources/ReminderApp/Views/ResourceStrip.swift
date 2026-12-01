import SwiftUI

struct ResourceStrip: View {
    @State private var readings = ResourceReadings()

    var body: some View {
        HStack(spacing: 20) {
            metric("CPU", value: percent(readings.cpu))
            metric("Memory", value: readings.memoryUsed.map { bytes(Double($0)) })
            metric("GPU", value: percent(readings.gpu))
            metric("Network", value: transfers(readings.network, first: "↓", second: "↑"))
                .help("Wi-Fi and Ethernet download and upload rates")
            metric("Disk", value: transfers(readings.disk, first: "R", second: "W"))
                .help("Disk read and write rates")
            metric("Power", value: readings.power)
            metric("Thermal", value: readings.temperature.map { "\(Int($0.rounded())) °C" } ?? readings.thermalState)
                .help("Average CPU temperature when available. Thermal pressure: \(readings.thermalState ?? "Unavailable")")
        }
        .fixedSize()
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
        .task {
            let sampler = ResourceSampler()
            while !Task.isCancelled {
                let next = await sampler.sample()
                guard !Task.isCancelled else { return }
                readings = next
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private func metric(_ label: String, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.72))
            Text(value ?? "—")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "Reading unavailable")
    }

    private func percent(_ fraction: Double?) -> String? {
        fraction?.formatted(.percent.precision(.fractionLength(0)))
    }

    private func transfers(_ rate: TransferRate?, first: String, second: String) -> String? {
        guard let rate else { return nil }
        return "\(first) \(bytes(rate.incoming))/s  \(second) \(bytes(rate.outgoing))/s"
    }

    private func bytes(_ amount: Double) -> String {
        Int64(amount.rounded()).formatted(.byteCount(style: .decimal, allowedUnits: [.bytes, .kb, .mb, .gb, .tb],
                                    spellsOutZero: false))
    }
}
