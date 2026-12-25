import Foundation
import RecorderShared

/// Storage-local errors not covered by Shared StorageError.
public enum StorageModuleError: RecorderError {
    case encodingFailed(underlying: String)

    public var errorCode: String {
        switch self {
        case .encodingFailed:
            return "STORAGE_LOCAL_001"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .encodingFailed(let underlying):
            return "Video encoding failed: \(underlying)"
        }
    }
}

