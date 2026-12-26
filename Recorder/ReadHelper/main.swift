import Foundation
import RecorderRead

// Reads the text in pictures for skymac, in a process that can be ended. See ReadingHost.
let idle = CommandLine.arguments.dropFirst().first.flatMap(Double.init) ?? 60
ReadingHost.run(idleSeconds: idle)
