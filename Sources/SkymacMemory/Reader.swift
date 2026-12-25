import Foundation
import RecorderDatabase
import SQLCipher

/// One short, read-only visit to the history's database.
///
/// The recorder writes to it all the time, so a visit opens its own connection, never holds a
/// transaction, gives up at a deadline and closes. The connection comes from the recorder's
/// read-only factory, which opens the file read-only and sets query_only as well.
struct Reader {
    enum Value { case int(Int64), text(String) }

    struct Row {
        fileprivate let statement: OpaquePointer?
        func int(_ column: Int32) -> Int64? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
        }
        func double(_ column: Int32) -> Double? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_double(statement, column)
        }
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
    }

    private final class Deadline {
        let end: ContinuousClock.Instant
        init(_ seconds: Double) { end = .now + .seconds(seconds) }
    }

    private let db: OpaquePointer

    static func visit<T>(_ path: String, seconds: Double, _ work: (Reader) throws -> T) throws -> T {
        guard FileManager.default.fileExists(atPath: path) else { throw HistoryError.missing }
        let connection: any DatabaseConnection
        do { connection = try SQLiteReadOnlyConnectionFactory.makeRecorderConnection(databasePath: path) } catch { throw HistoryError.unreadable }
        guard let db = connection.getConnection() else { throw HistoryError.unreadable }
        // The recorder's connection does not close itself.
        defer { sqlite3_close_v2(db) }
        let deadline = Deadline(seconds)
        sqlite3_progress_handler(db, 20_000, { context in
            Unmanaged<Deadline>.fromOpaque(context!).takeUnretainedValue().end < .now ? 1 : 0
        }, Unmanaged.passUnretained(deadline).toOpaque())
        defer { withExtendedLifetime(deadline) { sqlite3_progress_handler(db, 0, nil, nil) } }
        return try work(Reader(db: db))
    }

    /// Calls `each` for every row until it returns false.
    func each(_ sql: String, _ values: [Value] = [], _ each: (Row) throws -> Bool) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw problem() }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            switch value {
            case .int(let number): sqlite3_bind_int64(statement, Int32(index + 1), number)
            case .text(let text): sqlite3_bind_text(statement, Int32(index + 1), text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: if try !each(Row(statement: statement)) { return }
            case SQLITE_DONE: return
            default: throw problem()
            }
        }
    }

    func first<T>(_ sql: String, _ values: [Value] = [], _ read: (Row) -> T?) throws -> T? {
        var found: T?
        try each(sql, values) { found = read($0); return false }
        return found
    }

    private func problem() -> HistoryError {
        switch sqlite3_errcode(db) {
        case SQLITE_INTERRUPT: .slow
        case SQLITE_BUSY, SQLITE_LOCKED: .busy
        default: .database(String(cString: sqlite3_errmsg(db)))
        }
    }
}

public enum HistoryError: LocalizedError, Equatable {
    case missing, unreadable, busy, slow, notThere, off
    case rules(String)
    case notSafe(String)
    case database(String)

    public var errorDescription: String? {
        switch self {
        case .missing: "there is no screen history on this Mac. Start recording in skymac’s menu."
        case .unreadable: "the screen history cannot be opened."
        case .busy: "the screen history is busy. Try once more."
        case .slow: "that search took too long. Give a shorter time range, an app or rarer words."
        case .notThere: "there is no such moment, or its app is on the person's private list."
        case .off: "the person has turned screen history off for you."
        case .rules(let file): "the privacy rules in \(file) cannot be read, so the history stays closed."
        case .notSafe(let why): "there is no picture: \(why)."
        case .database(let why): "the screen history could not be searched (\(why))."
        }
    }
}
