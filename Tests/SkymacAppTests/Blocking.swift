import Foundation

/// Waits for another program on a thread of its own. Swift has only as many threads for tasks as the Mac has cores, three on
/// GitHub's. Tests that wait there for a program that needs an answer from here can take them all, and then nobody answers.
func blocking<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { done in Thread.detachNewThread { done.resume(returning: work()) } }
}
