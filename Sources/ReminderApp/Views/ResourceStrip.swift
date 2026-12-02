import SwiftUI

struct ResourceStrip: View {
    @State private var readings = ResourceReadings()
    @ScaledMetric(relativeTo: .callout) private var columnWidth = 56.0
    @ScaledMetric(relativeTo: .callout) private var rowHeight = 36.0

    var body: some View {
        HStack(spacing: 14) {
            metric("CPU", value: percent(readings.cpu))
            metric("Memory", value: readings.memoryUsed.map { bytes(Double($0)) })
            metric("GPU", value: percent(readings.gpu))
            metric("Thermal", value: readings.temperature.map { "\(Int($0.rounded())) °C" } ?? readings.thermalState)
                .help("Average CPU temperature when available. Thermal pressure: \(readings.thermalState ?? "Unavailable")")
            metric("Power", value: readings.power)
        }
        .frame(height: rowHeight)
        .fixedSize()
        .padding(.horizontal, 14)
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
        VStack(spacing: 3) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.72))
                .frame(maxWidth: .infinity, alignment: .center)
            Text(value ?? "—")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.white)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .lineLimit(1)
        .frame(width: columnWidth)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "Reading unavailable")
    }

    private func percent(_ fraction: Double?) -> String? {
        fraction?.formatted(.percent.precision(.fractionLength(0)))
    }

    private func bytes(_ amount: Double) -> String {
        Int64(amount.rounded()).formatted(.byteCount(style: .decimal, allowedUnits: [.bytes, .kb, .mb, .gb, .tb],
                                    spellsOutZero: false))
    }
}
