import Foundation
import GRDB
import os

enum AppDatabase {
    private static let directory: URL = {
        #if os(iOS)
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #else
        AppDirectory.group
        #endif
    }()

    private static let url = directory.appendingPathComponent("Screen Sharing.sqlite")

    private struct State {
        var queue: DatabaseQueue
        var isFallback: Bool
        var generation: Int
    }

    private static var state: State = {
        if let demo = Demo.current {
            return State(queue: demo.database, isFallback: false, generation: 0)
        }
        if let opened = attemptOpen(reporting: true) {
            return State(queue: opened, isFallback: false, generation: 0)
        }
        return State(queue: inMemory, isFallback: true, generation: 0)
    }()

    /// The live connection. `reopen()` swaps it out when the file layer stalls.
    static var shared: DatabaseQueue {
        state.queue
    }

    /// True while the app is running on the throwaway in-memory database.
    static var isUsingMemoryFallback: Bool {
        state.isFallback
    }

    /// Builds a fresh set of SQLite connections, replacing a possibly wedged one.
    /// Single attempt on purpose: it runs on the main actor, so it must not sleep.
    /// Returns nil when the file layer is still unusable, in which case the current connection is kept.
    @discardableResult
    static func reopen() -> DatabaseQueue? {
        let previous = state
        if previous.isFallback {
            // Only swap away the throwaway database when it holds nothing the user added.
            let isEmpty = (try? previous.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM computers") == 0 }) ?? false
            guard isEmpty else { return nil }
        }

        do {
            let opened = try load()
            state.queue = opened
            state.generation += 1
            StorageNotice.logger.notice("reopened \(url.lastPathComponent, privacy: .public) generation \(state.generation)")
            // The previous queue is released by ARC once in-flight work finishes; closing it
            // here could abort a read that another store is still using.
            return opened
        } catch {
            StorageNotice.logger.error(
                "reopen \(url.lastPathComponent, privacy: .public) still failing: \(error, privacy: .public), free \(freeSpaceDescription(), privacy: .public)")
            return nil
        }
    }

    private struct SchemaMismatch: Error {}

    private static let inMemory: DatabaseQueue = {
        let database = try! DatabaseQueue()
        try! migrator.migrate(database)
        return database
    }()

    private static func attemptOpen(reporting: Bool) -> DatabaseQueue? {
        var resetAttempted = false
        var lastError: (any Error)?
        for attempt in 0 ..< 6 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.2 * Double(attempt)) }
            do {
                return try load()
            } catch {
                lastError = error
                StorageNotice.logger.error(
                    "open \(url.lastPathComponent, privacy: .public) attempt \(attempt): \(error, privacy: .public)")
                if isCorruption(error) || error is SchemaMismatch {
                    guard !resetAttempted else { continue }
                    resetAttempted = true
                    setAsideDatabase()
                } else if !isTransient(error) {
                    break
                }
            }
        }
        StorageNotice.logger.fault(
            "cannot open \(url.lastPathComponent, privacy: .public): \(String(describing: lastError), privacy: .public), free \(freeSpaceDescription(), privacy: .public)")
        if reporting, let lastError {
            StorageNotice.shared.report("Couldn’t Open Connections", error: lastError)
        }
        return nil
    }

    private static func freeSpaceDescription() -> String {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values?.volumeAvailableCapacityForImportantUsage else { return "unknown" }
        return ByteCountFormatter.string(fromByteCount: capacity, countStyle: .file)
    }

    private static func load() throws -> DatabaseQueue {
        try prepareDirectory()
        let database = try DatabaseQueue(path: url.path)
        do {
            protectDatabaseFiles()
            let expected = try DatabaseQueue()
            try migrator.migrate(expected)
            try migrator.migrate(database)
            // WAL/SHM are recreated by SQLite; reapply the protection class so a
            // locked or backgrounded device can still read them.
            protectDatabaseFiles()
            #if os(iOS)
            logProtectionClass()
            #endif
            if try database.read(schema) != expected.read(schema) {
                StorageNotice.logger.error("set aside \(url.lastPathComponent, privacy: .public) saved with a different schema")
                try? database.close()
                throw SchemaMismatch()
            }
            try database.write { db in
                for row in try Row.fetchAll(db, sql: "SELECT * FROM computers") {
                    do {
                        _ = try Computer(row: row)
                    } catch {
                        let name: String = row["name"] ?? ""
                        StorageNotice.logger.error("remove unreadable computer \(name, privacy: .public): \(error, privacy: .public)")
                        try db.execute(sql: "DELETE FROM computers WHERE id = ?", arguments: [row["id"] as DatabaseValue])
                    }
                }
            }
            return database
        } catch {
            try? database.close()
            throw error
        }
    }

    private static func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        protect(directory)
        #endif
    }

    private static func protectDatabaseFiles() {
        #if os(iOS)
        for path in [url.path, url.path + "-wal", url.path + "-shm", url.path + "-journal"] {
            protect(URL(fileURLWithPath: path))
        }
        #endif
    }

    #if os(iOS)
    private static func protect(_ file: URL) {
        do {
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        } catch {
            // Locked devices refuse the change; log it instead of failing silently.
            StorageNotice.logger.error(
                "protect \(file.lastPathComponent, privacy: .public) failed: \(error, privacy: .public)")
        }
    }

    private static func logProtectionClass() {
        func protectionClass(_ path: String) -> String {
            (try? FileManager.default.attributesOfItem(atPath: path))?[.protectionKey] as? String ?? "unknown"
        }
        StorageNotice.logger.notice(
            "protection db=\(protectionClass(url.path), privacy: .public) dir=\(protectionClass(directory.path), privacy: .public), free \(freeSpaceDescription(), privacy: .public)")
    }
    #endif

    private static func setAsideDatabase() {
        if let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let prefix = url.lastPathComponent + "-broken-"
            for item in items where item.lastPathComponent.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: item)
            }
        }
        let suffix = "-broken-\(Int(Date().timeIntervalSince1970))"
        for path in [url.path, url.path + "-journal", url.path + "-wal", url.path + "-shm"]
        where FileManager.default.fileExists(atPath: path)
        {
            do {
                try FileManager.default.moveItem(atPath: path, toPath: path + suffix)
            } catch {
                StorageNotice.logger.error("set aside \(path, privacy: .public): \(error, privacy: .public)")
            }
        }
    }

    private static func isCorruption(_ error: any Error) -> Bool {
        guard let error = error as? DatabaseError else { return false }
        return error.resultCode == .SQLITE_CORRUPT || error.resultCode == .SQLITE_NOTADB
    }

    private static func isTransient(_ error: any Error) -> Bool {
        guard let error = error as? DatabaseError else { return false }
        switch error.resultCode {
        case .SQLITE_IOERR, .SQLITE_PERM, .SQLITE_BUSY, .SQLITE_LOCKED, .SQLITE_PROTOCOL, .SQLITE_CANTOPEN:
            return true
        default:
            return false
        }
    }

    private nonisolated static func schema(_ db: Database) throws -> [String] {
        try String.fetchAll(db, sql: "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL AND name != 'grdb_migrations' ORDER BY name")
    }

    static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()
        let usesNativeTouch = SessionMemory.defaultUsesNativeTouch
        migrator.registerMigration("1.0.0", migrate: createTables)
        migrator.registerMigration("1.0.2") { db in
            try db.alter(table: "computers") { t in
                t.add(column: "locksPointer", .boolean).notNull().defaults(to: false)
                t.add(column: "usesNativeTouch", .boolean).notNull().defaults(to: usesNativeTouch)
                t.add(column: "keepsAlive", .boolean).notNull().defaults(to: false)
                t.add(column: "disablesUDP", .boolean).notNull().defaults(to: false)
                t.add(column: "receivesAudio", .boolean).notNull().defaults(to: true)
                t.add(column: "sendsAudio", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "UPDATE computers SET receivesAudio = remoteAudio = 'fromMac'")
            try db.alter(table: "computers") { t in
                t.drop(column: "supportsHighPerformance")
                t.drop(column: "usesDynamicResolution")
                t.drop(column: "remoteAudio")
            }
        }
        migrator.registerMigration("1.1.0") { db in
            try db.alter(table: "computers") { t in
                t.add(column: "wakeMAC", .text).notNull().defaults(to: "")
                t.add(column: "wakesBeforeConnecting", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("1.2.0") { db in
            // High Performance used to be implied by the old Apple VNC server type.
            // It is now an explicit option that defaults to the standard picture.
            try db.execute(sql: "UPDATE computers SET usesHighPerformance = 0")
        }
        migrator.registerMigration("1.3.0") { db in
            // Apple VNC is the high-performance server type again.
            try db.execute(sql: "UPDATE computers SET usesHighPerformance = 1 WHERE remoteProtocol = 'vnc'")
        }
        return migrator
    }()

    private nonisolated static func createTables(_ db: Database) throws {
        try db.create(table: "computers", options: .ifNotExists) { t in
            t.primaryKey("id", .blob)
            t.column("name", .text).notNull()
            t.column("host", .text).notNull()
            t.column("port", .integer).notNull()
            t.column("username", .text).notNull()
            t.column("password", .text).notNull()
            t.column("authenticates", .boolean).notNull()
            t.column("model", .text).notNull()
            t.column("enclosureColor", .text).notNull()
            t.column("lastConnected", .datetime)
            t.column("thumbnail", .blob)
            t.column("createdAt", .datetime).notNull()
            t.column("supportsHighPerformance", .boolean).notNull()
            t.column("usesHighPerformance", .boolean).notNull()
            t.column("networkQuality", .text).notNull()
            t.column("internetMaximumFrameRate", .integer).notNull()
            t.column("remoteProtocol", .text).notNull()
            t.column("trustedFingerprint", .text).notNull()
            t.column("quality", .text).notNull()
            t.column("observes", .boolean).notNull()
            t.column("sharesClipboard", .boolean).notNull()
            t.column("usesDynamicResolution", .boolean).notNull()
            t.column("resolutionScale", .double).notNull()
            t.column("displayID", .integer).notNull()
            t.column("usesHDR", .boolean).notNull()
            t.column("remoteAudio", .text).notNull()
            t.column("keyboardSources", .text).notNull()
            t.column("windowWidth", .double).notNull()
            t.column("windowHeight", .double).notNull()
        }
        try db.create(table: "preferences", options: .ifNotExists) { t in
            t.primaryKey("name", .text)
            t.column("data", .blob).notNull()
        }
    }
}
