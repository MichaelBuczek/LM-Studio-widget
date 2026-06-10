import SwiftUI

enum StatusPresentation {
    static func label(for rawStatus: String) -> String {
        switch rawStatus {
        case "processingPrompt":
            return "Processing prompt"
        case "generating":
            return "Generating"
        case "idle":
            return "Idle"
        case "loading":
            return "Loading model"
        case "unloading":
            return "Unloading model"
        case "error":
            return "Error"
        default:
            return rawStatus.isEmpty ? "Unknown" : rawStatus
        }
    }

    static func color(for rawStatus: String, reachable: Bool) -> Color {
        guard reachable else { return .gray }

        switch rawStatus {
        case "processingPrompt":
            return .blue
        case "generating":
            return .green
        case "idle":
            return .secondary
        case "loading", "unloading":
            return .orange
        case "error":
            return .red
        default:
            return .secondary
        }
    }
}
