import Foundation
import Synchronization
import VisorProtocol

/// An agent's models as it lists them, and which is its default.
package struct ModelList: Sendable, Equatable, Codable {
    package var models: [AgentModel]
    package var defaultModel: String?
}
