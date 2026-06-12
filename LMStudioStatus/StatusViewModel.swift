import Foundation
import WidgetKit

@MainActor
final class StatusViewModel: ObservableObject {
    @Published var snapshot: LMStatusSnapshot
    @Published var controlStatus: String?
    @Published var isControlRunning = false

    private let collector = LMStatusCollector()
    private let cacheStore = StatusCacheStore(appGroupID: AppConstants.appGroupID)
    private var pollTask: Task<Void, Never>?

    init() {
        snapshot = cacheStore.read() ?? .unavailable(error: "No cached LM Studio status yet")
    }

    func startPolling(intervalSeconds: UInt64 = 5) {
        guard pollTask == nil else { return }

        pollTask = Task {
            await refreshOnce()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalSeconds * 1_000_000_000)
                await refreshOnce()
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refreshOnce() async {
        let next = await collector.collect()

        snapshot = next

        do {
            try cacheStore.write(next)
        } catch {
            snapshot = .unavailable(error: "Failed to write cache: \(error.localizedDescription)")
        }

        // Always request refresh so stale "offline" timeline entries are replaced quickly.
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
            parts.append("context is \(model.contextLength)")
        }

        parts.append("status \(StatusPresentation.label(for: model.status).lowercased())")
        parts.append("queued \(model.queued)")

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
                if $0.contextLength != $1.contextLength {
                    return $0.contextLength > $1.contextLength
                }
                return $0.maxContextLength > $1.maxContextLength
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
