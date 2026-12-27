import Foundation
import Vision

/// The inside of the `skymac-read` helper. Requests come in on standard input and replies go out on standard output:
/// four bytes of length, then JSON; a request's pixels follow its JSON. Nothing is written to a file or a log.
///
/// It ends when the app closes the pipe or dies, also while Vision hangs, and after a while without work.
public enum ReadingHost {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var busy = false
    nonisolated(unsafe) private static var lastDone = DispatchTime.now()

    public static func run(idleSeconds: Double) -> Never {
        // Keep the reply pipe to ourselves: a framework that prints must not break it.
        let replies = dup(1), nowhere = open("/dev/null", O_WRONLY)
        dup2(nowhere, 1)
        dup2(nowhere, 2)
        signal(SIGPIPE, SIG_IGN)

        let parent = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .global())
        parent.setEventHandler { _exit(0) }
        parent.resume()
        // Set before the timer looks: it is made when first used, and that was later than the "now" it is taken from.
        lock.withLock { lastDone = .now() }
        let idle = DispatchSource.makeTimerSource(queue: .global())
        idle.schedule(deadline: .now() + min(idleSeconds, 5), repeating: min(idleSeconds, 5))
        idle.setEventHandler {
            let quiet = lock.withLock { !busy && Double(DispatchTime.now().uptimeNanoseconds - lastDone.uptimeNanoseconds) / 1e9 >= idleSeconds }
            if quiet { _exit(0) }
        }
        idle.resume()

        // This thread only reads, so that the end of the pipe is seen whatever Vision does.
        let work = DispatchQueue(label: "skymac.read", qos: .utility)
        while true {
            guard let length = read(4) else { _exit(0) }
            let size = length.reduce(0) { $0 << 8 | Int($1) }
            guard size > 0, size < 1 << 16, let header = read(size),
                let request = try? JSONDecoder().decode(ReadRequest.self, from: header),
                request.bytes > 0, request.bytes <= 1 << 28, let pixels = read(request.bytes)
            else { _exit(1) }
            lock.withLock { busy = true }
            work.async {
                let reply = autoreleasepool { answer(request, pixels) }
                send(reply, to: replies)
                lock.withLock { (busy, lastDone) = (false, .now()) }
            }
        }
    }

    private static func answer(_ request: ReadRequest, _ pixels: Data) -> ReadReply {
        guard request.width > 0, request.height > 0, request.bytesPerRow >= request.width * 4,
            pixels.count >= request.bytesPerRow * request.height,
            let image = ReadImage.make(from: pixels, width: request.width, height: request.height, bytesPerRow: request.bytesPerRow)
        else { return ReadReply(error: "image conversion failed") }
        let text = request.visionRequest()
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([text])
        } catch {
            return ReadReply(error: "\((error as NSError).domain) \((error as NSError).code)")
        }
        return ReadReply(lines: request.lines(of: text))
    }

    private static func read(_ count: Int) -> Data? {
        var data = Data(count: count), done = 0
        while done < count {
            let n = data.withUnsafeMutableBytes { Darwin.read(0, $0.baseAddress! + done, count - done) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return nil }
            done += n
        }
        return data
    }

    private static func send(_ reply: ReadReply, to descriptor: Int32) {
        guard let body = try? JSONEncoder().encode(reply) else { _exit(1) }
        var data = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        data.append(body)
        data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let n = write(descriptor, bytes.baseAddress! + done, bytes.count - done)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { _exit(0) }
                done += n
            }
        }
    }
}
