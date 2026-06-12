import Foundation

actor LMStatusCollector {
    func collect() async -> LMStatusSnapshot {
        do {
            let data = try runLMSPSJSON()
            let decoded = try decodeLMPSModels(from: data)
            let memory = collectMemoryStatus()

            let models = decoded
                .filter { $0.type == "llm" }
                .map { model in
                    LMModelStatus(
                        modelKey: model.identifier ?? model.modelKey,
                        displayName: model.displayName,
                        status: model.status ?? "unknown",
                        queued: model.queued ?? 0,
                        contextLength: model.contextLength ?? 0,
                        maxContextLength: model.maxContextLength ?? 0,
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
                    if $0.contextLength != $1.contextLength {
                        return $0.contextLength > $1.contextLength
                    }
                    return $0.maxContextLength > $1.maxContextLength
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
            return LMStatusSnapshot.unavailable(error: error.localizedDescription)
        }
    }

    private func decodeLMPSModels(from data: Data) throws -> [LMPSModel] {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CollectorError.invalidOutput
        }
        return raw.map { LMPSModel(raw: $0) }
    }

    private func runLMSPSJSON() throws -> Data {
        let process = Process()
        if let lmsPath = resolveLMSPath() {
            process.executableURL = URL(fileURLWithPath: lmsPath)
            process.arguments = ["ps", "--json"]
        } else {
            // Fallback for environments where lms is discoverable via PATH.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["lms", "ps", "--json"]
        }

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        process.waitUntilExit()

        let outputData = stdout.fileHandleForReading.readDataToEndOfFile()

        guard process.terminationStatus == 0 else {
            let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
            let errorText = String(data: errorData, encoding: .utf8) ?? "lms command failed"
            throw CollectorError.commandFailed(errorText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        guard !outputData.isEmpty else {
            throw CollectorError.emptyOutput
        }

        return outputData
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
        let freePercent = runCommand("/usr/bin/memory_pressure")
            .flatMap(parseFreePercent(from:))
            ?? runCommand("/usr/bin/vm_stat").flatMap(parseFreePercentFromVMStat(from:))
        let pressure = mapPressure(fromFreePercent: freePercent)
        return MemoryStatus(pressure: pressure, freePercent: freePercent)
    }

    private func runCommand(_ path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return nil
        }

        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }

        return String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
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

    private func parseFreePercentFromVMStat(from text: String) -> Int? {
        let pageSize = parsePageSize(from: text) ?? 16_384
        var pageCounts: [String: Int] = [:]

        for line in text.split(separator: "\n") {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<separator])
            let valueText = line[line.index(after: separator)...]
                .filter { $0.isNumber }
            if let value = Int(valueText) {
                pageCounts[key] = value
            }
        }

        let freePages = (pageCounts["Pages free"] ?? 0) + (pageCounts["Pages speculative"] ?? 0)
        let countedPages = pageCounts
            .filter { $0.key.hasPrefix("Pages ") }
            .map(\.value)
            .reduce(0, +)
        guard countedPages > 0, pageSize > 0 else { return nil }

        return max(0, min(100, Int((Double(freePages) / Double(countedPages) * 100).rounded())))
    }

    private func parsePageSize(from text: String) -> Int? {
        guard let line = text.split(separator: "\n").first(where: { $0.contains("page size of") }) else {
            return nil
        }
        let digits = line.split(separator: " ").compactMap { Int($0) }
        return digits.last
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
