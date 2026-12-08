import Darwin
import Foundation

struct StatusCacheDiagnostics {
    let appGroupID: String?
    let containerPath: String?
    let cachePath: String?
    let fileExists: Bool
    let fileSize: Int
    let decodeMode: String
    let snapshotReachable: Bool?
    let ageSeconds: Int?
    let error: String?

    static func unavailable(appGroupID: String?, error: String) -> StatusCacheDiagnostics {
        StatusCacheDiagnostics(
            appGroupID: appGroupID,
            containerPath: nil,
            cachePath: nil,
            fileExists: false,
            fileSize: 0,
            decodeMode: "none",
            snapshotReachable: nil,
            ageSeconds: nil,
            error: error
        )
    }

    var shortLabel: String {
        let groupLabel: String
        if let appGroupID {
            groupLabel = appGroupID == "group.com.brainless.LMStudioStatus" ? "group:ok" : "group:bad"
        } else {
            groupLabel = "group:nil"
        }

        let existsLabel = fileExists ? "file:1" : "file:0"
        let sizeLabel = "sz:\(fileSize)"
        let decodeLabel = "dec:\(decodeMode)"
        let ageLabel = ageSeconds.map { "age:\($0)s" } ?? "age:?"
        let reachLabel = snapshotReachable.map { "reach:\($0 ? 1 : 0)" } ?? "reach:?"

        return [groupLabel, existsLabel, sizeLabel, decodeLabel, ageLabel, reachLabel].joined(separator: " ")
    }
}

struct StatusCacheStore {
    let appGroupID: String?
    private let defaultsCacheKey = "lmstudio-status-snapshot-v2"

    func write(_ snapshot: LMStatusDashboard) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        guard !data.isEmpty else {
            throw CacheWriteError.emptyPayload
        }

        if let defaults = sharedDefaults() {
            defaults.set(data, forKey: defaultsCacheKey)
            defaults.synchronize()
        }

        for candidate in try candidateCacheLocations() {
            try writeAtomically(data, to: candidate.url)
        }
    }

    func read() -> LMStatusDashboard? {
        readWithDiagnostics().snapshot
    }

    func readWithDiagnostics(now: Date = Date()) -> (snapshot: LMStatusDashboard?, diagnostics: StatusCacheDiagnostics) {
        if let defaultsResult = readFromSharedDefaults(now: now) {
            return defaultsResult
        }

        let candidates: [CacheLocation]
        do {
            candidates = try candidateCacheLocations()
        } catch {
            return (nil, .unavailable(appGroupID: appGroupID, error: "Unable to resolve cache paths: \(error.localizedDescription)"))
        }

        let fm = FileManager.default
        var bestSnapshot: LMStatusDashboard?
        var bestDiagnostics: StatusCacheDiagnostics?
        var firstObservedDiagnostics: StatusCacheDiagnostics?

        for candidate in candidates {
            let path = candidate.url.path
            let exists = fm.fileExists(atPath: path)

            guard let data = try? Data(contentsOf: candidate.url) else {
                if firstObservedDiagnostics == nil {
                    firstObservedDiagnostics = StatusCacheDiagnostics(
                        appGroupID: appGroupID,
                        containerPath: candidate.containerURL?.path,
                        cachePath: path,
                        fileExists: exists,
                        fileSize: 0,
                        decodeMode: "none",
                        snapshotReachable: nil,
                        ageSeconds: nil,
                        error: "Cache read failed"
                    )
                }
                continue
            }

            if firstObservedDiagnostics == nil {
                firstObservedDiagnostics = StatusCacheDiagnostics(
                    appGroupID: appGroupID,
                    containerPath: candidate.containerURL?.path,
                    cachePath: path,
                    fileExists: true,
                    fileSize: data.count,
                    decodeMode: "none",
                    snapshotReachable: nil,
                    ageSeconds: nil,
                    error: "Decode pending"
                )
            }

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode(LMStatusDashboard.self, from: data) {
                let diagnostics = StatusCacheDiagnostics(
                    appGroupID: appGroupID,
                    containerPath: candidate.containerURL?.path,
                    cachePath: path,
                    fileExists: true,
                    fileSize: data.count,
                    decodeMode: "strict",
                    snapshotReachable: decoded.local.lmStudioReachable,
                    ageSeconds: max(0, Int(now.timeIntervalSince(decoded.local.updatedAt))),
                    error: nil
                )
                if bestSnapshot == nil || decoded.local.updatedAt > bestSnapshot!.local.updatedAt {
                    bestSnapshot = decoded
                    bestDiagnostics = diagnostics
                }
                continue
            }

            if let fallback = fallbackParse(data) {
                let diagnostics = StatusCacheDiagnostics(
                    appGroupID: appGroupID,
                    containerPath: candidate.containerURL?.path,
                    cachePath: path,
                    fileExists: true,
                    fileSize: data.count,
                    decodeMode: "fallback",
                    snapshotReachable: fallback.local.lmStudioReachable,
                    ageSeconds: max(0, Int(now.timeIntervalSince(fallback.local.updatedAt))),
                    error: nil
                )
                if bestSnapshot == nil || fallback.local.updatedAt > bestSnapshot!.local.updatedAt {
                    bestSnapshot = fallback
                    bestDiagnostics = diagnostics
                }
            }
        }

        if let bestSnapshot, let bestDiagnostics {
            return (bestSnapshot, bestDiagnostics)
        }

        if let firstObservedDiagnostics {
            return (nil, firstObservedDiagnostics)
        }

        return (nil, .unavailable(appGroupID: appGroupID, error: "No cache locations available"))
    }

    private func readFromSharedDefaults(now: Date) -> (snapshot: LMStatusDashboard?, diagnostics: StatusCacheDiagnostics)? {
        guard let defaults = sharedDefaults(), let data = defaults.data(forKey: defaultsCacheKey) else {
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(LMStatusDashboard.self, from: data) {
            let diag = StatusCacheDiagnostics(
                appGroupID: appGroupID,
                containerPath: "UserDefaults",
                cachePath: "suite:\(appGroupID ?? "nil") key:\(defaultsCacheKey)",
                fileExists: true,
                fileSize: data.count,
                decodeMode: "defaults",
                snapshotReachable: decoded.local.lmStudioReachable,
                ageSeconds: max(0, Int(now.timeIntervalSince(decoded.local.updatedAt))),
                error: nil
            )
            return (decoded, diag)
        }

        if let fallback = fallbackParse(data) {
            let diag = StatusCacheDiagnostics(
                appGroupID: appGroupID,
                containerPath: "UserDefaults",
                cachePath: "suite:\(appGroupID ?? "nil") key:\(defaultsCacheKey)",
                fileExists: true,
                fileSize: data.count,
                decodeMode: "defaults-fallback",
                snapshotReachable: fallback.local.lmStudioReachable,
                ageSeconds: max(0, Int(now.timeIntervalSince(fallback.local.updatedAt))),
                error: nil
            )
            return (fallback, diag)
        }

        let diag = StatusCacheDiagnostics(
            appGroupID: appGroupID,
            containerPath: "UserDefaults",
            cachePath: "suite:\(appGroupID ?? "nil") key:\(defaultsCacheKey)",
            fileExists: true,
            fileSize: data.count,
            decodeMode: "defaults-none",
            snapshotReachable: nil,
            ageSeconds: nil,
            error: "Shared defaults decode failed"
        )
        return (nil, diag)
    }

    private func fallbackParse(_ data: Data) -> LMStatusDashboard? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let legacy = try? decoder.decode(LMStatusSnapshot.self, from: data) {
            return .init(local: legacy, neural: nil)
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], root["lmStudioReachable"] != nil else {
            return nil
        }

        let updatedAt = parseDate(root["updatedAt"] as? String) ?? Date()
        let reachable = root["lmStudioReachable"] as? Bool ?? false
        let primaryModel = root["primaryModel"] as? String
        let error = root["error"] as? String

        let memory: MemoryStatus?
        if let memoryDict = root["memory"] as? [String: Any] {
            memory = MemoryStatus(
                pressure: memoryDict["pressure"] as? String ?? "unknown",
                freePercent: memoryDict["freePercent"] as? Int
            )
        } else {
            memory = nil
        }

        let models: [LMModelStatus]
        if let rawModels = root["models"] as? [[String: Any]] {
            models = rawModels.map {
                LMModelStatus(
                    modelKey: $0["modelKey"] as? String ?? "unknown",
                    displayName: $0["displayName"] as? String ?? "Unknown",
                    status: $0["status"] as? String ?? "unknown",
                    queued: $0["queued"] as? Int,
                    contextLength: $0["contextLength"] as? Int,
                    maxContextLength: $0["maxContextLength"] as? Int,
                    parallel: $0["parallel"] as? Int ?? 0,
                    promptProgressPercent: $0["promptProgressPercent"] as? Int,
                    format: $0["format"] as? String,
                    quantization: $0["quantization"] as? String,
                    paramsString: $0["paramsString"] as? String,
                    trainedForToolUse: $0["trainedForToolUse"] as? Bool,
                    vision: $0["vision"] as? Bool
                )
            }
        } else {
            models = []
        }

        return .init(local: LMStatusSnapshot(
            updatedAt: updatedAt,
            lmStudioReachable: reachable,
            models: models,
            primaryModel: primaryModel,
            memory: memory,
            error: error
        ), neural: nil)
    }

    private func parseDate(_ string: String?) -> Date? {
        guard let string else { return nil }

        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: string) {
            return date
        }

        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: string)
    }

    private struct CacheLocation {
        let url: URL
        let containerURL: URL?
    }

    private func sharedDefaults() -> UserDefaults? {
        guard let appGroupID else { return nil }
        return UserDefaults(suiteName: appGroupID)
    }

    private enum CacheWriteError: Error {
        case emptyPayload
        case emptyTemporaryFile(URL)
        case atomicRenameFailed(source: URL, destination: URL, errno: Int32)
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let tempURL = directory.appendingPathComponent(".\(AppConstants.cacheFileName).\(UUID().uuidString).tmp")
        try data.write(to: tempURL, options: [])

        let handle = try FileHandle(forWritingTo: tempURL)
        try handle.synchronize()
        try handle.close()

        let size = (try fm.attributesOfItem(atPath: tempURL.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else {
            try? fm.removeItem(at: tempURL)
            throw CacheWriteError.emptyTemporaryFile(tempURL)
        }

        if rename(tempURL.path, url.path) != 0 {
            let renameErrno = errno
            try? fm.removeItem(at: tempURL)
            throw CacheWriteError.atomicRenameFailed(source: tempURL, destination: url, errno: renameErrno)
        }
    }

    private func candidateCacheLocations() throws -> [CacheLocation] {
        var out: [CacheLocation] = []

        if let appGroupID,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
            out.append(
                CacheLocation(
                    url: container.appendingPathComponent(AppConstants.cacheFileName),
                    containerURL: container
                )
            )
        }

        if let appGroupID {
            let homeGroup = homeGroupContainerURL(appGroupID: appGroupID)
            try FileManager.default.createDirectory(at: homeGroup, withIntermediateDirectories: true)
            out.append(
                CacheLocation(
                    url: homeGroup.appendingPathComponent(AppConstants.cacheFileName),
                    containerURL: nil
                )
            )
        }

        let widgetSupport = widgetContainerSupportURL()
        try FileManager.default.createDirectory(at: widgetSupport, withIntermediateDirectories: true)
        out.append(
            CacheLocation(
                url: widgetSupport.appendingPathComponent(AppConstants.cacheFileName),
                containerURL: widgetSupport
            )
        )

        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let fallbackDir = appSupport.appendingPathComponent("LMStudioStatus", isDirectory: true)
        try FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
        out.append(
            CacheLocation(
                url: fallbackDir.appendingPathComponent(AppConstants.cacheFileName),
                containerURL: nil
            )
        )

        // Deduplicate equivalent paths while preserving order.
        var seen = Set<String>()
        return out.filter { candidate in
            let key = candidate.url.standardizedFileURL.path
            if seen.contains(key) {
                return false
            }
            seen.insert(key)
            return true
        }
    }

    private func homeGroupContainerURL(appGroupID: String) -> URL {
        var dir = FileManager.default.homeDirectoryForCurrentUser
        dir.appendPathComponent("Library")
        dir.appendPathComponent("Group Containers")
        dir.appendPathComponent(appGroupID)
        return dir
    }

    private func widgetContainerSupportURL() -> URL {
        var dir = FileManager.default.homeDirectoryForCurrentUser
        dir.appendPathComponent("Library")
        dir.appendPathComponent("Containers")
        dir.appendPathComponent("com.brainless.LMStudioStatus.widget")
        dir.appendPathComponent("Data")
        dir.appendPathComponent("Library")
        dir.appendPathComponent("Application Support")
        dir.appendPathComponent("LMStudioStatus")
        return dir
    }

    private func cacheURL() throws -> URL {
        try candidateCacheLocations().first?.url ?? {
            throw NSError(domain: "StatusCacheStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "No cache URL available"])
        }()
    }
}
