import AppKit
import SwiftUI

@main
struct LMStudioStatusApp: App {
    @StateObject private var viewModel = StatusViewModel()

    init() {
        if let icon = NSImage(named: "LMStudioWidget") {
            NSApplication.shared.applicationIconImage = icon
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 312, minHeight: 320)
                .task {
                    viewModel.startPolling()
                }
                .onDisappear {
                    viewModel.stopPolling()
                }
        }
    }
}
