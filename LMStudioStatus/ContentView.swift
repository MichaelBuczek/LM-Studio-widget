import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: StatusViewModel
    @State private var sshInput = ""

    var body: some View {
        let snapshot = viewModel.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(nsImage: appIconImage)
                        .resizable().scaledToFit()
                        .frame(width: 34, height: 34)
                    Text("LM Studio Status").font(.title3.bold())
                }

                hostPanel("128 GB MacBook Pro (local)", snapshot: snapshot)
                Divider()
                if let neural = viewModel.dashboard.neural {
                    hostPanel("Neural MacBook", snapshot: neural)
                } else {
                    Text("Neural MacBook").font(.headline)
                    Text(viewModel.neuralTarget.isEmpty ? "Not configured" : "Waiting for status…")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    TextField("SSH alias or user@hostname", text: $sshInput)
                        .onSubmit { Task { await viewModel.configureNeural(sshInput) } }
                    Button("Apply") {
                        Task { await viewModel.configureNeural(sshInput) }
                    }
                }
                Text("Uses existing SSH access; leave blank to disable. Remote monitoring is read-only.")
                    .font(.caption).foregroundStyle(.secondary)
                controlPanel(snapshot: snapshot, model: snapshot.primaryModelStatus)
                if let cacheError = viewModel.cacheError {
                    Text(cacheError).font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Button("Refresh now") { Task { await viewModel.refreshOnce() } }
                    Text("Polls while app is open").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(18)
        }
        .onAppear { sshInput = viewModel.neuralTarget }
        .frame(minWidth: 312, minHeight: 300)
    }

    private func hostPanel(_ name: String, snapshot: LMStatusSnapshot) -> some View {
        let model = snapshot.primaryModelStatus
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(StatusPresentation.color(for: model?.status ?? "", reachable: snapshot.lmStudioReachable))
                    .frame(width: 10, height: 10)
                Text(name).font(.headline)
                Spacer()
                Text(snapshot.updatedAt, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: AppMetricDial.size / 6) {
                AppMetricDial(
                    title: "Memory free",
                    valueText: memoryDialValue(from: snapshot.memory),
                    detailText: "Est. " + memoryDialDetail(from: snapshot.memory),
                    progress: memoryProgress(from: snapshot.memory),
                    color: memoryDialColor(snapshot.memory)
                )
                AppMetricDial(
                    title: "Context allocation",
                    valueText: model.map { contextDialValue(for: $0) } ?? "--%",
                    detailText: model?.contextLabel ?? "No data",
                    progress: model?.contextFraction ?? 0,
                    color: model.map { contextDialColor(for: $0) } ?? .gray
                )
            }
            .frame(maxWidth: .infinity, alignment: .center)

            if snapshot.lmStudioReachable {
                if snapshot.models.isEmpty {
                    Text("LM Studio running • No model loaded").foregroundStyle(.secondary)
                }
                ForEach(snapshot.models.indices, id: \.self) { index in
                    let model = snapshot.models[index]
                    VStack(alignment: .leading, spacing: 4) {
                        infoRow(label: "Model", value: model.displayName)
                        infoRow(label: "Status", value: StatusPresentation.label(for: model.status))
                        infoRow(label: "Queue", value: model.queueLabel)
                        infoRow(label: "Context window", value: model.contextLabel)
                        infoRow(label: "Parallel", value: "\(model.parallel)")
                        infoRow(label: "Format", value: model.format?.uppercased() ?? "Unknown")
                        infoRow(label: "Prompt", value: promptProgressLabel(for: model))
                    }
                }
            } else {
                Text("LM Studio unavailable").font(.headline)
                Text(snapshot.error ?? "Status unavailable").font(.caption).foregroundStyle(.secondary)
            }
        }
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

            Text("LM Studio Control (local only)")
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

    private func contextDialValue(for model: LMModelStatus) -> String {
        guard let fraction = model.contextFraction else { return "--%" }
        return "\(Int((fraction * 100).rounded()))%"
    }

    private func contextDialColor(for model: LMModelStatus) -> Color {
        guard let fraction = model.contextFraction else { return .gray }
        switch fraction {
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
