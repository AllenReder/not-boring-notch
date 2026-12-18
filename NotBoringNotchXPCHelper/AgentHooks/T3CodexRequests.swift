//
//  T3CodexRequests.swift
//  NotBoringNotchXPCHelper
//

import Foundation
import SQLite3

/// A shared Codex app-server can run hooks without the shell's T3CODE_THREAD_ID.
/// Match the native Codex IDs against T3's local projection, never a PID or working directory.
enum T3CodexRequests {
    static func hasPendingRequests(sessionID: String, turnID: String?, home: URL) -> Bool? {
        let file = home.appendingPathComponent(".t3/userdata/statev2.sqlite")
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(connection) }
        guard result == SQLITE_OK, let connection else { return nil }

        // Return no answer for unmatched, stale or ambiguous sessions. Read the mapping and
        // the same pending status counted by 't3 thread show' in one consistent snapshot.
        // Keep the native ID predicate indexable. Some hooks omit turn_id.
        let turnFilter = turnID == nil ? "" : "AND json_extract(t.payload_json, '$.nativeTurnRef.nativeId') = ?2"
        let query = """
            SELECT EXISTS (
                SELECT 1 FROM orchestration_v2_projection_runtime_requests r
                WHERE r.thread_id = p.thread_id AND r.status = 'pending'
            )
            FROM orchestration_v2_projection_provider_threads p
            JOIN orchestration_v2_projection_provider_turns t
              ON t.provider_thread_id = p.provider_thread_id AND t.thread_id = p.thread_id
            WHERE p.driver = 'codex' AND p.status = 'active'
              AND json_extract(p.payload_json, '$.nativeThreadRef.nativeId') = ?1
              AND t.status = 'running'
              AND json_extract(t.payload_json, '$.nativeTurnRef.driver') = 'codex'
              \(turnFilter)
            LIMIT 2
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, 1, sessionID, -1, transient) == SQLITE_OK else { return nil }
        if let turnID, sqlite3_bind_text(statement, 2, turnID, -1, transient) != SQLITE_OK { return nil }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        let pending = sqlite3_column_int(statement, 0) != 0
        return sqlite3_step(statement) == SQLITE_DONE ? pending : nil
    }
}
