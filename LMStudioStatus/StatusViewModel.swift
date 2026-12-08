import Foundation
import Combine
import WidgetKit

@MainActor
final class StatusViewModel: ObservableObject {
    @Published private(set) var dashboard: LMStatusDashboard
    @Published private(set) var neuralTarget: String
    @Published private(set) var cacheError: String?
    var snapshot: LMStatusSnapshot { dashboard.local }
    private var refreshing = false
    @Published var controlStatus: String?
    @Published var isControlRunning = false

    private let collector = LMStatusCollector()
    private let cacheStore = StatusCacheStore(appGroupID: AppConstants.appGroupID)
    private var pollTask: Task<Void, Never>?

    init() {
        let target = UserDefaults.standard.string(forKey: "neuralSSHTarget") ?? ""
        neuralTarget = target
        let cached = cacheStore.read()
        dashboard = .init(
            local: cached?.local ?? .unavailable(error: "No cached LM Studio status yet"),
            neural: cached?.neuralTarget == target ? cached?.neural : nil,
            neuralTarget: target.isEmpty ? nil : target
        )
    }

    func startPolling(intervalSeconds: UInt64 = 5) {
        guard pollTask == nil else { return }

        pollTask = Task {
            await refreshOnce()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalSeconds * 1_000_000_000)
                if !Task.isCancelled { await refreshOnce() }
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func configureNeural(_ target: String) async {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target.isEmpty || LMStatusCollector.validSSHTarget(target) else {
            controlStatus = "Use an SSH alias or user@hostname."
            return
        }
        neuralTarget = target
        UserDefaults.standard.set(target, forKey: "neuralSSHTarget")
        dashboard = .init(local: snapshot, neural: nil, neuralTarget: target.isEmpty ? nil : target)
        // Invalidate old host data immediately, even if a poll is in flight.
        persistDashboard()
        await refreshOnce()
    }

    func refreshOnce() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let target = neuralTarget
        async let local = collector.collect()
        async let neural = collectNeural(target)
        let nextLocal = await local
        // Update the local view without waiting for the remote connection.
        dashboard = .init(local: nextLocal, neural: dashboard.neural, neuralTarget: dashboard.neuralTarget)
        let nextNeural = await neural
        guard !Task.isCancelled else { return }
        if target == neuralTarget {
            dashboard = .init(local: nextLocal, neural: nextNeural, neuralTarget: target.isEmpty ? nil : target)
        }
        persistDashboard()
    }

    private func collectNeural(_ target: String) async -> LMStatusSnapshot? {
        guard !target.isEmpty else { return nil }
        return await LMStatusCollector(sshTarget: target).collect()
    }

    private func persistDashboard() {
        do {
            try cacheStore.write(dashboard)
            cacheError = nil
        } catch {
            cacheError = "Failed to write widget cache: \(error.localizedDescription)"
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func verifySetup() async {
        await runControlAction {
            await refreshOnce()
            controlStatus = setupSummary(for: snapshot)
        }
    }

    func unloadDuplicateModelInstances() async {
        await runControlAction {
            let duplicateIdentifiers = duplicateModelIdentifiersToUnload(in: snapshot)
            guard !duplicateIdentifiers.isEmpty else {
                controlStatus = "No duplicate loaded model instances found."
                return
            }

            for identifier in duplicateIdentifiers {
                try runLMS(arguments: ["unload", identifier])
            }

            await refreshOnce()
            controlStatus = "Unloaded duplicate instance(s): \(duplicateIdentifiers.joined(separator: ", "))"
        }
    }

    func resetQwen64k() async {
        await runControlAction {
            try runLMS(arguments: ["unload", "--all"])
            try runLMS(arguments: ["load", "qwen/qwen3.6-27b", "--context-length", "65536"])
            await refreshOnce()
            controlStatus = setupSummary(for: snapshot)
        }
    }

    private func runControlAction(_ action: () async throws -> Void) async {
        guard !isControlRunning else { return }
        isControlRunning = true
        defer { isControlRunning = false }

        do {
            try await action()
        } catch {
            controlStatus = "LM Studio command failed: \(error.localizedDescription)"
        }
    }

    private func setupSummary(for snapshot: LMStatusSnapshot) -> String {
        guard snapshot.lmStudioReachable else {
            return "LM Studio unavailable: \(snapshot.error ?? "unknown error")"
        }

        guard let model = snapshot.primaryModelStatus else {
            return "LM Studio is running, but no LLM is loaded."
        }

        var parts: [String] = []
        if model.contextLength == 65_536 {
            parts.append("64k context active")
        } else {
            parts.append("configured context \(model.contextLength.map { String($0) } ?? "unknown")")
        }

        parts.append("status \(StatusPresentation.label(for: model.status).lowercased())")
        parts.append("queued \(model.queueLabel)")

        if let format = model.format, format.lowercased() == "mlx", model.parallel > 1 {
            parts.append("MLX + parallel \(model.parallel): use one request at a time for best stability")
        }

        let duplicateCount = duplicateModelIdentifiersToUnload(in: snapshot).count
        if duplicateCount > 0 {
            parts.append("\(duplicateCount) duplicate instance(s) can be unloaded")
        }

        return parts.joined(separator: "; ")
    }

    private func duplicateModelIdentifiersToUnload(in snapshot: LMStatusSnapshot) -> [String] {
        let grouped = Dictionary(grouping: snapshot.models, by: { $0.displayName })
        return grouped.values.flatMap { models -> [String] in
            guard models.count > 1 else { return [] }
            let keep = models.sorted {
                if ($0.contextLength ?? 0) != ($1.contextLength ?? 0) {
                    return ($0.contextLength ?? 0) > ($1.contextLength ?? 0)
                }
                return ($0.maxContextLength ?? 0) > ($1.maxContextLength ?? 0)
            }.first?.modelKey
            return models
                .map(\.modelKey)
                .filter { $0 != keep }
        }
    }

    private func runLMS(arguments: [String]) throws {
        let process = Process()
        if let lmsPath = resolveLMSPath() {
            process.executableURL = URL(fileURLWithPath: lmsPath)
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["lms"] + arguments
        }

        let stderr = Pipe()
        process.standardOutput = Pipe()
        process.standardError = stderr

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
            let errorText = String(data: errorData, encoding: .utf8) ?? "lms command failed"
            throw ControlError.commandFailed(errorText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func resolveLMSPath() -> String? {
        let env = ProcessInfo.processInfo.environment
        var candidates: [String] = []

        if let home = env["HOME"] {
            candidates.append("\(home)/.lmstudio/bin/lms")
        }

        candidates.append(contentsOf: [
            "/opt/homebrew/bin/lms",
            "/usr/local/bin/lms",
            "/usr/bin/lms"
        ])

        if let path = env["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { String($0) + "/lms" })
        }

        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private enum ControlError: LocalizedError {
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .commandFailed(let message):
                return message.isEmpty ? "lms command failed" : message
            }
        }
    }
}
