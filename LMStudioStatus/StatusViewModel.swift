import Foundation
import WidgetKit

@MainActor
final class StatusViewModel: ObservableObject {
    @Published var snapshot: LMStatusSnapshot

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
}
