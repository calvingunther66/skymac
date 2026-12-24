import Foundation
import Testing

/// Tests that act on skymac's own test app, one after another. They need Accessibility for
/// whatever runs them, so they only run with SKYMAC_LIVE_TEST=1.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_LIVE_TEST"] == "1"))
enum LiveTests {}
