import AppIntents
import Combine

// Retain a cold launch request until the root view consumes it.
@MainActor
final class BridgeLaunch: ObservableObject {
    static let shared = BridgeLaunch()
    @Published var pending: ToolDestination?
}

enum ToolDestination: String, AppEnum {
    case camera, find
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "WearBridge tool"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .camera: "Camera", .find: "Find Watch"
    ]
}

struct OpenBridgeTool: OpenIntent {
    static let title: LocalizedStringResource = "Open WearBridge tool"
    static var openAppWhenRun: Bool = true
    @Parameter(title: "Tool") var target: ToolDestination

    init() {}
    init(_ destination: ToolDestination) { target = destination }

    @MainActor func perform() async throws -> some IntentResult {
        BridgeLaunch.shared.pending = target
        return .result()
    }
}
