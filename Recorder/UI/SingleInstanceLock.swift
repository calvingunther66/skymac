import Darwin
import Foundation

/// Held by the one program that writes the history.
enum SingleInstanceLock {
    enum AcquireResult {
        case alreadyHeld(descriptor: CInt)
        case acquired(descriptor: CInt)
        case heldByAnotherProcess
        case error(code: Int32)
    }

    static func acquire(
        atPath path: String,
        existingDescriptor: CInt = -1,
        processID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> AcquireResult {
        if existingDescriptor >= 0 {
            return .alreadyHeld(descriptor: existingDescriptor)
        }

        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        if fd == -1 {
            return .error(code: errno)
        }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let lockError = errno
            close(fd)

            if lockError == EWOULDBLOCK {
                return .heldByAnotherProcess
            }

            return .error(code: lockError)
        }

        _ = ftruncate(fd, 0)
        _ = lseek(fd, 0, SEEK_SET)
        let pidString = "\(processID)\n"
        pidString.withCString { pidCString in
            _ = write(fd, pidCString, strlen(pidCString))
        }

        return .acquired(descriptor: fd)
    }

    static func release(descriptor: inout CInt) {
        guard descriptor >= 0 else { return }

        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}

enum SingleInstanceLockRetryResult: Equatable {
    case acquired(descriptor: CInt, attempts: Int)
    case failedHeldByAnotherProcess(attempts: Int)
    case failedError(code: Int32, attempts: Int)
}

enum SingleInstanceLockRetrier {
    static func acquire(
        maxAttempts: Int,
        retryDelay: Duration,
        existingDescriptor: CInt = -1,
        acquire: (CInt) -> SingleInstanceLock.AcquireResult,
        sleep: (Duration) async -> Void = { duration in
            try? await Task.sleep(for: duration, clock: .continuous)
        }
    ) async -> SingleInstanceLockRetryResult {
        let attempts = max(maxAttempts, 1)

        for attempt in 1...attempts {
            switch acquire(existingDescriptor) {
            case .alreadyHeld(let descriptor), .acquired(let descriptor):
                return .acquired(descriptor: descriptor, attempts: attempt)

            case .heldByAnotherProcess:
                if attempt == attempts {
                    return .failedHeldByAnotherProcess(attempts: attempt)
                }

            case .error(let code):
                if attempt == attempts {
                    return .failedError(code: code, attempts: attempt)
                }
            }

            await sleep(retryDelay)
        }

        return .failedHeldByAnotherProcess(attempts: attempts)
    }
}
