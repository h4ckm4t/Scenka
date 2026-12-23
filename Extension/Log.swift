import Foundation
import os

private let logger = Logger(subsystem: "local.scenka.app", category: "extension")

/// Log line in the unified log (subsystem local.scenka.app, category extension).
func extLog(_ message: String) {
    logger.info("\(message, privacy: .public)")
}

/// `detail` (a video title, say) is redacted in shared log archives.
func extLog(_ message: String, private detail: String) {
    logger.info("\(message, privacy: .public) \(detail, privacy: .private)")
}
