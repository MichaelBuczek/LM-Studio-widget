import Foundation

// Keep the original per-host schema; an optional second host preserves old caches.
struct LMStatusDashboard: Codable, Equatable {
    let local: LMStatusSnapshot
    let neural: LMStatusSnapshot?
    var neuralTarget: String? = nil

    static var placeholder: LMStatusDashboard {
        .init(local: .placeholder, neural: .placeholder)
    }
}

struct LMStatusSnapshot: Codable, Equatable {
    let updatedAt: Date
    let lmStudioReachable: Bool
    let models: [LMModelStatus]
    let primaryModel: String?
    let memory: MemoryStatus?
    let error: String?

    static func unavailable(error: String) -> LMStatusSnapshot {
        LMStatusSnapshot(
            updatedAt: Date(),
            lmStudioReachable: false,
            models: [],
            primaryModel: nil,
            memory: nil,
            error: error
        )
    }

    static var placeholder: LMStatusSnapshot {
        LMStatusSnapshot(
            updatedAt: Date(),
            lmStudioReachable: true,
            models: [
                LMModelStatus(
                    modelKey: "qwen/qwen3.6-27b",
                    displayName: "Qwen3.6 27B",
                    status: "processingPrompt",
                    queued: 0,
                    contextLength: 65_536,
                    maxContextLength: 262_144,
                    parallel: 4,
                    promptProgressPercent: 42,
                    format: "mlx",
                    quantization: "4bit",
                    paramsString: "27B",
                    trainedForToolUse: true,
                    vision: true
                )
            ],
            primaryModel: "qwen/qwen3.6-27b",
            memory: MemoryStatus(pressure: "normal", freePercent: 32),
            error: nil
        )
    }

    var primaryModelStatus: LMModelStatus? {
        guard let primaryModel else { return models.first }
        return models.first(where: { $0.modelKey == primaryModel }) ?? models.first
    }

    // Used to avoid unnecessary widget reload calls.
    var contentFingerprint: String {
        let modelPart = models.map {
            "\($0.modelKey)|\($0.status)|\($0.queued ?? -1)|\($0.contextLength ?? -1)|\($0.maxContextLength ?? -1)|\($0.parallel)|\($0.promptProgressPercent ?? -1)|\($0.format ?? "")"
        }
            .joined(separator: ";")
        let memoryPart = "\(memory?.pressure ?? "")|\(memory?.freePercent ?? -1)"
        return "\(lmStudioReachable)|\(primaryModel ?? "")|\(memoryPart)|\(error ?? "")|\(modelPart)"
    }
}

struct LMModelStatus: Codable, Equatable {
    let modelKey: String
    let displayName: String
    let status: String
    let queued: Int?
    let contextLength: Int?
    let maxContextLength: Int?
    let parallel: Int
    let promptProgressPercent: Int?
    let format: String?
    let quantization: String?
    let paramsString: String?
    let trainedForToolUse: Bool?
    let vision: Bool?
}

struct MemoryStatus: Codable, Equatable {
    let pressure: String
    let freePercent: Int?
}

extension LMModelStatus {
    // lms reports the configured window, not live KV/token occupancy.
    var contextFraction: Double? {
        guard let contextLength, let maxContextLength, maxContextLength > 0, contextLength > 0 else { return nil }
        return min(1, Double(contextLength) / Double(maxContextLength))
    }

    var contextLabel: String {
        guard let contextLength, let maxContextLength, contextLength > 0, maxContextLength > 0 else { return "Unknown" }
        return "\(contextLength.formatted()) / \(maxContextLength.formatted())"
    }

    var queueLabel: String { queued.map { String($0) } ?? "Unknown" }
}
