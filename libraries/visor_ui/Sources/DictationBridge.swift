import AgentUI
import VisorServices

/// The host's dictation service as the composer's `Dictation`
/// (push-to-talk): the one the chat screen hands AgentUI, when the host
/// installed one. Its properties read the service's, so an `@Observable`
/// service redraws the composer through it.
@MainActor
final class DictationBridge: Dictation {
    private let service: any VisorDictationService

    init(_ service: any VisorDictationService) { self.service = service }

    /// The bridge over the installed service, or nil where there is none.
    static var installed: DictationBridge? {
        VisorHost.dictation.map(DictationBridge.init)
    }

    var readiness: DictationReadiness {
        switch service.readiness {
        case .ready: .ready
        case .needsDownload: .needsDownload
        case .downloading(let fraction): .downloading(fraction: fraction)
        case .unavailable(let why): .unavailable(why)
        }
    }

    var level: Double { service.level }

    var downloads: [DictationDownload] {
        service.downloads.map { DictationDownload(id: $0.id, title: $0.title, detail: $0.detail) }
    }

    func download(_ choice: DictationDownload) { service.download(choice.id) }

    func start() async throws { try await service.start() }

    func finish() async throws -> DictationResult {
        let result = try await service.finish()
        return DictationResult(text: result.text, original: result.original)
    }

    func cancel() { service.cancel() }
}
