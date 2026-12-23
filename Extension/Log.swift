import Foundation
import os

private let logger = Logger(subsystem: "local.scenka.app", category: "extension")

/// Log line in the unified log (subsystem local.scenka.app, category extension).
func extLog(_ message: String) {
    logger.info("\(message, privacy: .public)")
}
