import Foundation
import GRDB
import LibGit2

/// One stored LFS call. The columns are the inputs to a later
/// `AVG` / `GROUP BY`, not a summary computed on the way in.
struct LFSRequestLogRow: Equatable {
    var id: Int64
    var recordedAtMs: Int64
    var operation: String
    var server: String
    var connection: String
    var isExpensive: Bool
    var isConstrained: Bool
    var priority: Int?
    var objectBytes: Int64
    var transferredBytes: Int64
    var ttfbMs: Int?
    var totalMs: Int
    var httpStatus: Int?
    var urlErrorCode: Int?
    var waitMs: Int?
    var inflight: Int?
    var reused: Bool?
    var networkProtocol: String?
    var oid: String
}

extension LFSRequestLogRow: FetchableRecord {
    /// Reads one stored call back out for tests. Nulls stay null so a
    /// missing TTFB is not turned into zero.
    init(row: Row) {
        id = row["id"]
        recordedAtMs = row["recorded_at_ms"]
        operation = row["operation"]
        server = row["server"]
        connection = row["connection"]
        isExpensive = row["is_expensive"]
        isConstrained = row["is_constrained"]
        priority = row["priority"]
        objectBytes = row["object_bytes"]
        transferredBytes = row["transferred_bytes"]
        ttfbMs = row["ttfb_ms"]
        totalMs = row["total_ms"]
        httpStatus = row["http_status"]
        urlErrorCode = row["url_error_code"]
        waitMs = row["wait_ms"]
        inflight = row["inflight"]
        reused = row["reused"]
        networkProtocol = row["protocol"]
        oid = row["oid"]
    }
}

/// Writes finished LFS calls to their own sqlite file so the numbers
/// survive for averages. This is not the manifest cache: that file is
/// wiped when its schema version changes, and it is the library index.
enum LFSRequestLog {
    static let fileName = "lfs-request-log.sqlite"
    static let maxRows = 10_000
    /// Bumped when the column set changes. An older file is erased
    /// because this log is disposable.
    static let schemaVersion = 2

    static let shared = LFSRequestLogStore(
        directory: applicationSupportDirectory(),
        maxRows: maxRows
    )

    /// Wall clock of the first install. Since-app-start timings use
    /// it so an earlier launch stays in the long-term window only.
    private(set) static var appStartedAtMs: Int64 = 0

    /// Points the LibGit2 sink at the shared store. Opening the file
    /// waits for the first call, so launch does not pay for sqlite.
    static func install() {
        if appStartedAtMs == 0 {
            appStartedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        }
        let store = shared
        LFSRequestRecording.setHandler { sample in
            store.record(sample)
        }
    }

    private static func applicationSupportDirectory() -> URL {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
    }
}

/// One capped `lfs_request` table. Tests build their own store so a
/// tiny cap and a temp directory cannot race the app's file.
final class LFSRequestLogStore {
    private let directory: URL
    private let maxRows: Int
    private let writeQueue = DispatchQueue(label: "LFSRequestLog")
    private var database: DatabaseQueue?

    /// A temp directory and a tiny cap let tests prove retention
    /// without touching the app's log.
    init(directory: URL, maxRows: Int) {
        self.directory = directory
        self.maxRows = max(1, maxRows)
    }

    /// Queues the insert and returns immediately. The download that
    /// just finished must not wait on sqlite. The snapshot is taken
    /// here, at completion, rather than when the write later runs.
    func record(
        _ sample: LFSRequestSample,
        snapshot: NetworkPathSnapshot? = nil,
        recordedAtMs: Int64? = nil
    ) {
        let snapshot = snapshot ?? NetworkCostMonitor.shared.currentPathSnapshot
        let recordedAtMs = recordedAtMs
            ?? Int64(Date().timeIntervalSince1970 * 1000)
        writeQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.insert(
                    sample,
                    snapshot: snapshot,
                    recordedAtMs: recordedAtMs
                )
            } catch {
                // The transfer already finished. A full disk must not
                // become an error the caller can see.
            }
        }
    }

    /// Blocks until queued inserts have run so a test can read
    /// without racing the writer.
    func waitForIdle() {
        writeQueue.sync {}
    }

    /// Drops the connection before a test deletes the directory.
    /// An open sqlite file would otherwise keep the temp folder busy.
    func close() {
        writeQueue.sync {
            database = nil
        }
    }

    /// The rows in id order, after any insert already queued, so a
    /// test sees the cap's result rather than a partial write.
    func rows() throws -> [LFSRequestLogRow] {
        try writeQueue.sync {
            let database = try openIfNeeded()
            return try database.read { db in
                try LFSRequestLogRow.fetchAll(db, sql: Self.selectSQL)
            }
        }
    }

    /// Inserts one row and drops ids older than the cap in the same
    /// write, so a crash cannot leave the table over the cap by one
    /// without the new row.
    private func insert(
        _ sample: LFSRequestSample,
        snapshot: NetworkPathSnapshot,
        recordedAtMs: Int64
    ) throws {
        let database = try openIfNeeded()
        let connection = NetworkCostMonitor.connectionKind(for: snapshot)
        let arguments: [DatabaseValueConvertible?] = [
            recordedAtMs,
            sample.operation,
            sample.server,
            connection,
            snapshot.isExpensive,
            snapshot.isConstrained,
            sample.priority,
            sample.objectBytes,
            sample.transferredBytes,
            sample.ttfbMs,
            sample.totalMs,
            sample.httpStatus,
            sample.urlErrorCode,
            sample.waitMs,
            sample.inflight,
            sample.reusedConnection,
            sample.networkProtocol,
            sample.oid
        ]
        try database.write { db in
            try db.execute(
                sql: Self.insertSQL,
                arguments: StatementArguments(arguments)
            )
            try db.execute(
                sql: Self.trimSQL,
                arguments: [self.maxRows - 1]
            )
        }
    }

    /// Opens the file on the writer queue. The first call is the one
    /// that creates it, so a launch with no LFS traffic creates nothing.
    private func openIfNeeded() throws -> DatabaseQueue {
        if let database { return database }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let url = directory.appendingPathComponent(LFSRequestLog.fileName)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            _ = try Row.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
            _ = try Row.fetchOne(db, sql: "PRAGMA synchronous = NORMAL")
        }
        let database = try DatabaseQueue(
            path: url.path,
            configuration: configuration
        )
        try prepareSchema(database)
        excludeFromBackup(url)
        self.database = database
        return database
    }

    /// Recreates the table when the column set changes. The log is
    /// disposable, so there is no migration. `user_version` cannot be
    /// set inside a transaction.
    private func prepareSchema(_ database: DatabaseQueue) throws {
        let current = try database.read { db in
            try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        }
        if current != LFSRequestLog.schemaVersion {
            if current != 0 {
                try database.erase()
            }
            try database.writeWithoutTransaction { db in
                try db.execute(
                    sql: "PRAGMA user_version = \(LFSRequestLog.schemaVersion)"
                )
            }
        }
        try database.write { db in
            try db.execute(sql: Self.createSQL)
        }
    }

    /// A debug log should not ride along in an iCloud backup. The wal
    /// file appears as soon as the first write is journaled.
    private func excludeFromBackup(_ url: URL) {
        for suffix in ["", "-wal", "-shm"] {
            var file = URL(fileURLWithPath: url.path + suffix)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
        }
    }

    private static let createSQL = """
        CREATE TABLE IF NOT EXISTS lfs_request (
            id INTEGER PRIMARY KEY,
            recorded_at_ms INTEGER NOT NULL,
            operation TEXT NOT NULL,
            server TEXT NOT NULL,
            connection TEXT NOT NULL,
            is_expensive INTEGER NOT NULL,
            is_constrained INTEGER NOT NULL,
            priority INTEGER,
            object_bytes INTEGER NOT NULL,
            transferred_bytes INTEGER NOT NULL,
            ttfb_ms INTEGER,
            total_ms INTEGER NOT NULL,
            http_status INTEGER,
            url_error_code INTEGER,
            wait_ms INTEGER,
            inflight INTEGER,
            reused INTEGER,
            "protocol" TEXT,
            oid TEXT NOT NULL
        )
        """

    private static let insertSQL = """
        INSERT INTO lfs_request (
            recorded_at_ms, operation, server, connection, is_expensive,
            is_constrained, priority, object_bytes, transferred_bytes,
            ttfb_ms, total_ms, http_status, url_error_code, wait_ms,
            inflight, reused, "protocol", oid
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """

    private static let trimSQL = """
        DELETE FROM lfs_request
        WHERE id < (
            SELECT id FROM lfs_request
            ORDER BY id DESC
            LIMIT 1 OFFSET ?
        )
        """

    private static let selectSQL = """
        SELECT id, recorded_at_ms, operation, server, connection,
               is_expensive, is_constrained, priority,
               object_bytes, transferred_bytes, ttfb_ms, total_ms,
               http_status, url_error_code, wait_ms, inflight,
               reused, "protocol", oid
        FROM lfs_request
        ORDER BY id
        """
}
