import Foundation

/// A plain request for one file: no cookies, nothing kept, and no header of skymac's own.
final class VoiceFetch: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int) -> Void
    // Only the session's own queue touches these, one call at a time.
    private var done: CheckedContinuation<URL, any Error>?
    private var result: Result<URL, any Error> = .failure(URLError(.badServerResponse))

    private init(_ progress: @escaping @Sendable (Int) -> Void) { self.progress = progress }

    static let fetch: VoiceFiles.Fetch = { url, progress in
        let watcher = VoiceFetch(progress)
        let session = URLSession(configuration: .ephemeral, delegate: watcher, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                watcher.done = $0
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
        progress(Int(totalBytesWritten))
    }

    /// The file is gone once this returns.
    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
        let kept = FileManager.default.temporaryDirectory.appending(path: "skymac-voice-\(UUID().uuidString)")
        result = Result {
            try FileManager.default.moveItem(at: location, to: kept)
            return kept
        }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
        done?.resume(with: error.map { .failure($0) } ?? result)
        done = nil
    }
}
