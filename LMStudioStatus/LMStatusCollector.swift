import Foundation
import Darwin

actor LMStatusCollector {
    private let sshTarget: String?
    private let commandRunner: (@Sendable (String, [String]) throws -> Data)?

    init(sshTarget: String? = nil, commandRunner: (@Sendable (String, [String]) throws -> Data)? = nil) {
        self.sshTarget = sshTarget
        self.commandRunner = commandRunner
    }

    func collect() async -> LMStatusSnapshot {
        if let sshTarget, !Self.validSSHTarget(sshTarget) {
            return .unavailable(error: "Invalid SSH host or alias")
        }
        let memory = collectMemoryStatus()
        do {
            let data = try runLMSPSJSON()
            let decoded = try decodeLMPSModels(from: data)

            let models = decoded
                .filter { $0.type == "llm" }
                .map { model in
                    LMModelStatus(
                        modelKey: model.identifier ?? model.modelKey,
                        displayName: model.displayName,
                        status: model.status ?? "unknown",
                        queued: model.queued,
                        contextLength: model.contextLength,
                        maxContextLength: model.maxContextLength,
                        parallel: model.parallel ?? 0,
                        promptProgressPercent: model.promptProgressPercent,
                        format: model.format,
                        quantization: model.quantization?.name,
                        paramsString: model.paramsString,
                        trainedForToolUse: model.trainedForToolUse,
                        vision: model.vision
                    )
                }

            let primaryModel = models
                .sorted {
                    if ($0.contextLength ?? 0) != ($1.contextLength ?? 0) {
                        return ($0.contextLength ?? 0) > ($1.contextLength ?? 0)
                    }
                    return ($0.maxContextLength ?? 0) > ($1.maxContextLength ?? 0)
                }
                .first?.modelKey

            return LMStatusSnapshot(
                updatedAt: Date(),
                lmStudioReachable: true,
                models: models,
                primaryModel: primaryModel,
                memory: memory,
                error: nil
            )
        } catch {
            return LMStatusSnapshot(
                updatedAt: Date(), lmStudioReachable: false, models: [],
                primaryModel: nil, memory: memory, error: error.localizedDescription
            )
        }
    }

    private func decodeLMPSModels(from data: Data) throws -> [LMPSModel] {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CollectorError.invalidOutput
        }
        return raw.map { LMPSModel(raw: $0) }
    }

    static func validSSHTarget(_ target: String) -> Bool {
        target.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*(?:@[A-Za-z0-9_][A-Za-z0-9_.-]*)?$"#,
                     options: .regularExpression) != nil
    }

    private func runLMSPSJSON() throws -> Data {
        if sshTarget != nil {
            return try runRemote(#"if [ -x "$HOME/.lmstudio/bin/lms" ]; then exec "$HOME/.lmstudio/bin/lms" ps --json; elif [ -x /opt/homebrew/bin/lms ]; then exec /opt/homebrew/bin/lms ps --json; elif [ -x /usr/local/bin/lms ]; then exec /usr/local/bin/lms ps --json; else exec lms ps --json; fi"#)
        }
        if let lmsPath = resolveLMSPath() {
            return try runProcess(lmsPath, ["ps", "--json"])
        }
        return try runProcess("/usr/bin/env", ["lms", "ps", "--json"])
    }

    private func runRemote(_ command: String) throws -> Data {
        guard let sshTarget else { throw CollectorError.commandFailed("No SSH host") }
        return try runProcess("/usr/bin/ssh", [
            "-n", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
            "-o", "ConnectTimeout=3", "-o", "ClearAllForwardings=yes",
            "-o", "ForwardAgent=no", "-o", "ForwardX11=no", sshTarget, command
        ])
    }

    // Files avoid pipe-buffer deadlocks; a deadline covers hung commands.
    private func runProcess(_ path: String, _ arguments: [String]) throws -> Data {
        if let commandRunner { return try commandRunner(path, arguments) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outURL = directory.appendingPathComponent("stdout")
        let errURL = directory.appendingPathComponent("stderr")
        try Data().write(to: outURL)
        try Data().write(to: errURL)
        let stdout = try FileHandle(forWritingTo: outURL)
        defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: errURL)
        defer { try? stderr.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + 4) == .success else {
            if process.isRunning { process.terminate() }
            if finished.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            throw CollectorError.commandFailed("Status command timed out")
        }

        guard process.terminationStatus == 0 else {
            let message = ((try? String(contentsOf: errURL, encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw CollectorError.commandFailed(message.isEmpty ? "Status command failed" : String(message.prefix(300)))
        }
        let data = try Data(contentsOf: outURL)
        guard !data.isEmpty else { throw CollectorError.emptyOutput }
        return data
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
            let pathCandidates = path
                .split(separator: ":")
                .map { String($0) + "/lms" }
            candidates.append(contentsOf: pathCandidates)
        }

        for candidate in candidates {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }

        return nil
    }

    private func collectMemoryStatus() -> MemoryStatus? {
        let data: Data?
        if sshTarget != nil {
            data = try? runRemote("/usr/bin/memory_pressure")
        } else {
            data = try? runProcess("/usr/bin/memory_pressure", [])
        }
        guard let data, let text = String(data: data, encoding: .utf8),
              let freePercent = parseFreePercent(from: text), (0...100).contains(freePercent) else {
            return nil
        }
        return MemoryStatus(pressure: mapPressure(fromFreePercent: freePercent), freePercent: freePercent)
    }

    private func parseFreePercent(from text: String) -> Int? {
        // Example line: "System-wide memory free percentage: 32%"
        let marker = "System-wide memory free percentage:"
        guard let range = text.range(of: marker) else { return nil }
        let suffix = text[range.upperBound...]
        let trimmed = suffix.drop { $0.isWhitespace }
        let digits = trimmed.prefix { $0.isNumber }
        return Int(digits)
    }

    private func mapPressure(fromFreePercent freePercent: Int?) -> String {
        guard let freePercent else { return "unknown" }
        switch freePercent {
        case ..<10:
            return "critical"
        case ..<20:
            return "warning"
        default:
            return "normal"
        }
    }
}

private extension LMStatusCollector {
    struct LMPSModel {
        let type: String
        let modelKey: String
        let identifier: String?
        let displayName: String
        let format: String?
        let paramsString: String?
        let quantization: Quantization?
        let contextLength: Int?
        let maxContextLength: Int?
        let status: String?
        let queued: Int?
        let parallel: Int?
        let vision: Bool?
        let trainedForToolUse: Bool?
        let promptProgressPercent: Int?

        init(raw: [String: Any]) {
            type = raw.string("type") ?? ""
            modelKey = raw.string("modelKey") ?? raw.string("key") ?? "unknown"
            identifier = raw.string("identifier")
            displayName = raw.string("displayName") ?? raw.string("display_name") ?? modelKey
            format = raw.string("format")
            paramsString = raw.string("paramsString") ?? raw.string("params_string")
            contextLength = raw.int("contextLength") ?? raw.int("context_length")
            maxContextLength = raw.int("maxContextLength") ?? raw.int("max_context_length")
            status = raw.string("status")
            queued = raw.int("queued")
            parallel = raw.int("parallel")
            vision = raw.bool("vision")
            trainedForToolUse = raw.bool("trainedForToolUse") ?? raw.bool("trained_for_tool_use")
            quantization = Quantization(raw: raw.dictionary("quantization"))
            promptProgressPercent = LMPSModel.extractPromptProgressPercent(from: raw)
        }

        private static func extractPromptProgressPercent(from raw: [String: Any]) -> Int? {
            let directKeys = [
                "promptProgressPercent",
                "prompt_progress_percent",
                "promptProgress",
                "processingProgress",
                "processing_progress"
            ]

            for key in directKeys {
                if let intValue = raw.int(key) {
                    return max(0, min(100, intValue))
                }
                if let doubleValue = raw.double(key) {
                    return max(0, min(100, Int(doubleValue.rounded())))
                }
            }

            let processedCandidates = ["promptTokensProcessed", "prompt_tokens_processed", "processedPromptTokens"]
            let totalCandidates = ["promptTokensTotal", "prompt_tokens_total", "totalPromptTokens"]

            let processed = processedCandidates.compactMap { raw.int($0) }.first
            let total = totalCandidates.compactMap { raw.int($0) }.first

            if let processed, let total, total > 0 {
                return max(0, min(100, Int((Double(processed) / Double(total) * 100).rounded())))
            }

            return nil
        }

        struct Quantization {
            let name: String?
            let bits: Int?

            init(raw: [String: Any]?) {
                name = raw?.string("name")
                bits = raw?.int("bits") ?? raw?.int("bits_per_weight")
            }
        }
    }

    enum CollectorError: LocalizedError {
        case commandFailed(String)
        case emptyOutput
        case invalidOutput

        var errorDescription: String? {
            switch self {
            case .commandFailed(let message):
                return message
            case .emptyOutput:
                return "lms ps --json returned no data"
            case .invalidOutput:
                return "lms ps --json returned invalid JSON"
            }
        }
    }
}

private extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        self[key] as? String
    }

    func int(_ key: String) -> Int? {
        if let value = self[key] as? Int {
            return value
        }
        if let value = self[key] as? NSNumber {
            return value.intValue
        }
        return nil
    }

    func double(_ key: String) -> Double? {
        if let value = self[key] as? Double {
            return value
        }
        if let value = self[key] as? NSNumber {
            return value.doubleValue
        }
        return nil
    }

    func bool(_ key: String) -> Bool? {
        if let value = self[key] as? Bool {
            return value
        }
        if let value = self[key] as? NSNumber {
            return value.boolValue
        }
        return nil
    }

    func dictionary(_ key: String) -> [String: Any]? {
        self[key] as? [String: Any]
    }
}
