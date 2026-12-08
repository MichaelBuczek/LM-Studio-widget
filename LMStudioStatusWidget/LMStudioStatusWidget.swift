import SwiftUI
import WidgetKit
import OSLog

struct LMStudioEntry: TimelineEntry {
    let date: Date
    let snapshot: LMStatusDashboard
    let diagnostics: StatusCacheDiagnostics
}

struct LMStudioProvider: TimelineProvider {
    private let cacheStore = StatusCacheStore(appGroupID: AppConstants.appGroupID)
    private let logger = Logger(subsystem: "com.brainless.LMStudioStatus.widget", category: "timeline")

    func placeholder(in context: Context) -> LMStudioEntry {
        LMStudioEntry(
            date: Date(),
            snapshot: .placeholder,
            diagnostics: .unavailable(appGroupID: AppConstants.appGroupID, error: "Placeholder")
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (LMStudioEntry) -> Void) {
        let result = cacheStore.readWithDiagnostics()
        let snapshot = result.snapshot ?? .init(local: .unavailable(error: "No cached data"), neural: nil)
        completion(LMStudioEntry(date: Date(), snapshot: snapshot, diagnostics: result.diagnostics))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LMStudioEntry>) -> Void) {
        let result = cacheStore.readWithDiagnostics()
        let snapshot: LMStatusDashboard
        let refreshDate: Date

        // Zero-byte file can occur briefly during file replacement; retry quickly.
        if result.snapshot == nil, result.diagnostics.fileExists, result.diagnostics.fileSize == 0 {
            snapshot = .init(local: .unavailable(error: "Cache temporarily empty"), neural: nil)
            refreshDate = Date().addingTimeInterval(2)
        } else {
            snapshot = result.snapshot ?? .init(local: .unavailable(error: result.diagnostics.error ?? "No cached data"), neural: nil)
            refreshDate = Date().addingTimeInterval(30)
        }

        let entry = LMStudioEntry(date: Date(), snapshot: snapshot, diagnostics: result.diagnostics)
        logger.info("WidgetTimeline \(result.diagnostics.shortLabel, privacy: .public) path=\(result.diagnostics.cachePath ?? "nil", privacy: .public)")
        completion(Timeline(entries: [entry], policy: .after(refreshDate)))
    }
}

struct LMStudioStatusWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: LMStudioProvider.Entry

    var body: some View {
        Group {
            if family == .systemMedium {
                HStack(alignment: .top, spacing: 12) {
                    hostSummary("128 GB MacBook Pro", snapshot: entry.snapshot.local)
                    Divider().overlay(.white.opacity(0.15))
                    hostSummary("Neural MacBook", snapshot: entry.snapshot.neural)
                }
                .padding(8)
            } else {
                localDial
            }
        }
        .containerBackground(Color.black, for: .widget)
    }

    private func hostSummary(_ name: String, snapshot: LMStatusSnapshot?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption.bold()).foregroundStyle(.white).lineLimit(1)
            if let snapshot {
                if let model = snapshot.primaryModelStatus, snapshot.lmStudioReachable {
                    Text(model.displayName).font(.caption.weight(.semibold)).lineLimit(2)
                    Text(StatusPresentation.label(for: model.status)).font(.caption2)
                    Text("Queue: \(model.queueLabel)").font(.caption2)
                    Text("Window: \(model.contextLabel)").font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                    if snapshot.models.count > 1 {
                        Text("+\(snapshot.models.count - 1) loaded").font(.caption2)
                    }
                } else {
                    Text(snapshot.lmStudioReachable ? "No model" : "Unavailable").font(.caption)
                }
                Text("Mem: \(memoryLabel(snapshot.memory)) free").font(.caption2)
                    .foregroundStyle(memoryDialColor(snapshot.memory))
                HStack(spacing: 2) {
                    Text("Sample:")
                    Text(snapshot.updatedAt, style: .relative)
                }
                .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(entry.snapshot.neuralTarget == nil ? "Not configured" : "Waiting for status")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var localDial: some View {
        let snapshot = entry.snapshot.local
        let model = snapshot.primaryModelStatus
        let memProgress = Double(max(0, min(100, snapshot.memory?.freePercent ?? 0))) / 100.0
        let statusColor = StatusPresentation.color(for: model?.status ?? "", reachable: snapshot.lmStudioReachable)

        return GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let stroke: CGFloat = size * 0.09

            ZStack {
                // Track ring
                Circle()
                    .stroke(Color.white.opacity(0.12), lineWidth: stroke)

                // Memory fill ring
                Circle()
                    .trim(from: 0, to: memProgress)
                    .stroke(
                        memoryDialColor(snapshot.memory),
                        style: StrokeStyle(lineWidth: stroke, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                // Content inside dial
                VStack(spacing: 3) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)

                    Text("Local • MacBook Pro")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                    if snapshot.lmStudioReachable, let model {
                        Text(model.displayName)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)

                        Text(StatusPresentation.label(for: model.status))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)

                        if model.status == "processingPrompt" || model.promptProgressPercent != nil {
                            HStack(spacing: 3) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.orange)
                                Text(promptProgressLabel(for: model))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.white)
                                    .monospacedDigit()
                            }
                        }

                        HStack(spacing: 3) {
                            Image(systemName: "memorychip")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.white.opacity(0.6))
                            Text(memoryLabel(snapshot.memory))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .monospacedDigit()
                        }

                    } else if snapshot.lmStudioReachable {
                        Text("No model")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                        Text("LM Studio on")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.75))

                    } else {
                        Text("Offline")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white.opacity(0.85))
                        Text("LM Studio")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.5))
                    }
                }
                .frame(width: size * 0.62)
            }
            .frame(width: size, height: size)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .padding(0)
    }

    private func promptProgressLabel(for model: LMModelStatus) -> String {
        if let progress = model.promptProgressPercent {
            return "\(progress)%"
        }
        if model.status == "processingPrompt" {
            return "Pending"
        }
        return "N/A"
    }

    private func memoryLabel(_ memory: MemoryStatus?) -> String {
        guard let memory else { return "--"  }
        if let free = memory.freePercent {
            return "\(free)% \(pressureLabel(memory.pressure))"
        }
        return pressureLabel(memory.pressure)
    }

    private func pressureLabel(_ pressure: String) -> String {
        switch pressure {
        case "critical":
            return "CRIT"
        case "warning":
            return "WARN"
        case "normal":
            return "OK"
        default:
            return "UNK"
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

        guard let freePercent = memory?.freePercent else { return .gray }
        switch freePercent {
        case 40...:
            return .green
        case 20...:
            return .orange
        default:
            return .red
        }
    }
}

struct LMStudioStatusWidget: Widget {
    let kind: String
    let displayName: String

    init() {
        self.kind = "LMStudioStatusWidget"
        self.displayName = "LM Studio Status"
    }

    init(kind: String, displayName: String) {
        self.kind = kind
        self.displayName = displayName
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LMStudioProvider()) { entry in
            LMStudioStatusWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(displayName)
        .description("Shows local LM Studio status; the medium widget also shows the neural MacBook.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct LMStudioStatusWidgetBundle: WidgetBundle {
    var body: some Widget {
        LMStudioStatusWidget(kind: "LMStudioStatusWidget", displayName: "LM Studio Status")
    }
}
