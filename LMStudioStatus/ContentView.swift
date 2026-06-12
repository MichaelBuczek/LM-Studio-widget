import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: StatusViewModel

    var body: some View {
        let snapshot = viewModel.snapshot
        let model = snapshot.primaryModelStatus

        let dialSpacing = AppMetricDial.size / 6

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(nsImage: appIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                    Circle()
                        .fill(StatusPresentation.color(for: model?.status ?? "", reachable: snapshot.lmStudioReachable))
                        .frame(width: 10, height: 10)

                    Text("LM Studio Status")
                        .font(.title3.bold())
                    Spacer()
                    Text(snapshot.updatedAt, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if snapshot.lmStudioReachable, let model {
                    HStack(spacing: dialSpacing) {
                        AppMetricDial(
                            title: "Memory",
                            valueText: memoryDialValue(from: snapshot.memory),
                            detailText: memoryDialDetail(from: snapshot.memory),
                            progress: memoryProgress(from: snapshot.memory),
                            color: memoryDialColor(snapshot.memory)
                        )

                        AppMetricDial(
                            title: "Context",
                            valueText: contextDialValue(for: model),
                            detailText: "\(formatCompact(model.contextLength)) / \(formatCompact(model.maxContextLength))",
                            progress: contextProgress(for: model),
                            color: contextDialColor(for: model)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .center)

                    infoRow(label: "Model", value: model.displayName)
                    infoRow(label: "Status", value: StatusPresentation.label(for: model.status))
                    infoRow(label: "Queue", value: "\(model.queued)")
                    infoRow(label: "Parallel", value: "\(model.parallel)")
                    infoRow(label: "Format", value: model.format?.uppercased() ?? "Unknown")
                    infoRow(label: "Prompt", value: promptProgressLabel(for: model))
                } else if snapshot.lmStudioReachable {
                    HStack(spacing: dialSpacing) {
                        AppMetricDial(
                            title: "Memory",
                            valueText: memoryDialValue(from: snapshot.memory),
                            detailText: memoryDialDetail(from: snapshot.memory),
                            progress: memoryProgress(from: snapshot.memory),
                            color: memoryDialColor(snapshot.memory)
                        )

                        AppMetricDial(
                            title: "Context",
                            valueText: "--%",
                            detailText: "No model",
                            progress: 0,
                            color: .gray
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .center)

                    Text("LM Studio running")
                        .font(.headline)
                    Text("No model currently loaded")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("LM Studio unavailable")
                        .font(.headline)
                    Text(snapshot.error ?? "lms ps --json failed or returned invalid output.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                controlPanel(snapshot: snapshot, model: model)

                HStack {
                    Button("Refresh now") {
                        Task { await viewModel.refreshOnce() }
                    }
                    Text("Polling every 5 seconds while app is open")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(18)
        }
        .frame(minWidth: 312, minHeight: 300)
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
        }
    }

    private var appIconImage: NSImage {
        NSImage(named: "LMStudioWidget") ?? NSApplication.shared.applicationIconImage
    }

    private func controlPanel(snapshot: LMStatusSnapshot, model: LMModelStatus?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()

            Text("LM Studio Control")
                .font(.headline)

            ForEach(controlWarnings(snapshot: snapshot, model: model), id: \.self) { warning in
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("Verify Setup") {
                    Task { await viewModel.verifySetup() }
                }

                Button("Unload Duplicates") {
                    Task { await viewModel.unloadDuplicateModelInstances() }
                }
                .disabled(viewModel.isControlRunning || duplicateInstanceCount(in: snapshot) == 0)

                Button("Reset Qwen 64k", role: .destructive) {
                    Task { await viewModel.resetQwen64k() }
                }
            }
            .disabled(viewModel.isControlRunning)

            if viewModel.isControlRunning {
                ProgressView()
                    .controlSize(.small)
            }

            if let controlStatus = viewModel.controlStatus {
                Text(controlStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func controlWarnings(snapshot: LMStatusSnapshot, model: LMModelStatus?) -> [String] {
        var warnings: [String] = []

        if duplicateInstanceCount(in: snapshot) > 0 {
            warnings.append("Duplicate loaded instances detected.")
        }

        if let model, model.format?.lowercased() == "mlx", model.parallel > 1 {
            warnings.append("MLX model with parallel \(model.parallel): use one request at a time for best stability.")
        }

        return warnings
    }

    private func duplicateInstanceCount(in snapshot: LMStatusSnapshot) -> Int {
        Dictionary(grouping: snapshot.models, by: { $0.displayName })
            .values
            .map { max(0, $0.count - 1) }
            .reduce(0, +)
    }

    private func formatCompact(_ value: Int) -> String {
        if value >= 1024, value.isMultiple(of: 1024) {
            return "\(value / 1024)k"
        }
        if value >= 1000 {
            return "\(value / 1000)k"
        }
        return "\(value)"
    }

    private func promptProgressLabel(for model: LMModelStatus) -> String {
        if let progress = model.promptProgressPercent {
            return "\(progress)%"
        }
        if model.status == "processingPrompt" {
            return "In progress"
        }
        return "N/A"
    }

    private func memoryDialValue(from memory: MemoryStatus?) -> String {
        guard let memory, let free = memory.freePercent else { return "--%" }
        return "\(free)%"
    }

    private func memoryDialDetail(from memory: MemoryStatus?) -> String {
        guard let memory else { return "Unknown" }
        return pressureLabel(memory.pressure)
    }

    private func memoryProgress(from memory: MemoryStatus?) -> Double {
        Double(max(0, min(100, memory?.freePercent ?? 0))) / 100.0
    }

    private func pressureLabel(_ pressure: String) -> String {
        switch pressure {
        case "critical":
            return "Critical"
        case "warning":
            return "Warning"
        case "normal":
            return "Normal"
        default:
            return "Unknown"
        }
    }

    private func memoryDialColor(_ memory: MemoryStatus?) -> Color {
        switch memory?.pressure {
        case "critical":
            return .red
        case "warning":
            return .orange
        case "normal":
            return .green
        default:
            break
        }

        if let free = memory?.freePercent {
            switch free {
            case 40...:
                return .green
            case 20...:
                return .orange
            default:
                return .red
            }
        }

        return .gray
    }

    private func contextProgress(for model: LMModelStatus) -> Double {
        guard model.maxContextLength > 0 else { return 0 }
        return Double(max(0, min(model.contextLength, model.maxContextLength))) / Double(model.maxContextLength)
    }

    private func contextDialValue(for model: LMModelStatus) -> String {
        "\(Int((contextProgress(for: model) * 100).rounded()))%"
    }

    private func contextDialColor(for model: LMModelStatus) -> Color {
        switch contextProgress(for: model) {
        case 0.85...:
            return .red
        case 0.65...:
            return .orange
        default:
            return .blue
        }
    }
}

private struct AppMetricDial: View {
    static let size: CGFloat = 128

    let title: String
    let valueText: String
    let detailText: String
    let progress: Double
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black)
            Circle()
                .stroke(Color.white.opacity(0.12), lineWidth: 8)
            Circle()
                .trim(from: 0, to: max(0, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))

            VStack(spacing: 2) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.6))
                Text(valueText)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                Text(detailText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(14)
        }
        .frame(width: Self.size, height: Self.size)
    }
}
