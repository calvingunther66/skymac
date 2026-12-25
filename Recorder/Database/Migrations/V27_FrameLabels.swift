import Foundation
import RecorderShared
import SQLCipher

/// V27 Migration: what the on-device classifier says about a frame. One new table, nothing else changes.
/// A label goes with its frame.
struct V27_FrameLabels: Migration {
    let version = 27

    func migrate(db: OpaquePointer) async throws {
        let sql = """
            CREATE TABLE IF NOT EXISTS frame_label (
                frameId INTEGER PRIMARY KEY REFERENCES frame(id) ON DELETE CASCADE,
                activity TEXT,
                guess TEXT NOT NULL,
                confidence REAL NOT NULL,
                sensitive REAL NOT NULL,
                sameTask REAL,
                previousFrameId INTEGER,
                model TEXT NOT NULL,
                labelledAt INTEGER NOT NULL
            );
            """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.migrationFailed(version: version, underlying: String(cString: sqlite3_errmsg(db)))
        }
        Log.info("✅ V27 migration completed: frame_label", category: .database)
    }
}
