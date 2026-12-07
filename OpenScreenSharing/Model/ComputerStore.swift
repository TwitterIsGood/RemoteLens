import Foundation
import GRDB
import Perception
import os

struct StoredComputer {
    var username: String
    var password: String?
    var memory: SessionMemory
    var networkConfiguration: NetworkConfiguration
    var device: DeviceInfo?
    var usesHighPerformance: Bool
    var deviceType: DeviceType?
    var keyboardSources: [String]
    var trustedFingerprint: String
    var wakeMAC: String
    var wakesBeforeConnecting: Bool
}

enum PasswordUpdate {
    case keep
    case save(String)
    case delete

    var isPending: Bool {
        if case .keep = self { return false }
        return true
    }
}

struct ConnectionRecord {
    var computerID: UUID?
    var name: String
    var address: ComputerAddress
    var username: String
    var password: PasswordUpdate
    var remoteProtocol: RemoteProtocol
    var usesHighPerformance: Bool
    var memory: SessionMemory
    var device: DeviceInfo?
}

nonisolated struct ImportedConnection: Sendable {
    var name: String
    var address: ComputerAddress
    var remoteProtocol: RemoteProtocol
    var username: String
    var password: String?
    var usesHighPerformance: Bool?
    var networkConfiguration: NetworkConfiguration?
}

@Perceptible
final class ComputerStore {
    static let shared = ComputerStore()

    private(set) var computers: [Computer] = []
    @PerceptionIgnored private var database = AppDatabase.shared
    @PerceptionIgnored private var observation: AnyDatabaseCancellable?
    @PerceptionIgnored private var restartAttempt = 0
    @PerceptionIgnored private var restartTask: Task<Void, Never>?
    @PerceptionIgnored private var isStalled = false
    @PerceptionIgnored private var failureCount = 0
    @PerceptionIgnored private var failingSince: Date?
    @PerceptionIgnored private var didReport = false

    private init() {
        Self.migrateLegacyPasswords(database)
        observe()
    }

    private func observe() {
        let database = database
        observation = ValueObservation
            .tracking { try Computer.order(Column("createdAt")).fetchAll($0) }
            .start(in: database, scheduling: .immediate) { [weak self] error in
                guard let self else { return }
                self.isStalled = true
                self.failureCount += 1
                if self.failingSince == nil { self.failingSince = Date() }
                let stalledFor = Date().timeIntervalSince(self.failingSince ?? Date())
                if !self.didReport, self.failureCount >= 3 || stalledFor >= 5 {
                    self.didReport = true
                    StorageNotice.shared.report("Couldn’t Load Connections", error: error)
                } else {
                    StorageNotice.logger.error(
                        "reload connections #\(self.failureCount) after \(stalledFor, privacy: .public)s: \(error, privacy: .public)")
                }
                self.scheduleRestart()
            } onChange: { [weak self] computers in
                self?.computers = computers
                self?.restartAttempt = 0
                self?.failureCount = 0
                self?.failingSince = nil
                self?.didReport = false
                self?.isStalled = false
            }
    }

    func retryIfStalled() {
        guard isStalled else { return }
        restartTask?.cancel()
        restartAttempt = 0
        observe()
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        restartAttempt = min(restartAttempt + 1, 6)
        let delay = min(pow(2, Double(restartAttempt - 1)) * 0.5, 30)
        restartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            // After a second consecutive failure the SQLite connection itself may be
            // wedged; rebuild it before retrying, otherwise the observation keeps
            // hitting the same broken handle.
            if self.failureCount >= 2, let reopened = AppDatabase.reopen() {
                self.database = reopened
                self.restartAttempt = 0
            }
            self.observe()
        }
    }

    private static func migrateLegacyPasswords(_ database: DatabaseQueue) {
        do {
            try database.write { db in
                for var computer in try Computer.fetchAll(db) where !computer.password.isEmpty {
                    if computer.authenticates {
                        CredentialStore.setPassword(computer.password, for: computer.id)
                    }
                    computer.password = ""
                    try computer.update(db)
                }
            }
        } catch {
            StorageNotice.shared.report("Couldn’t Load Connections", error: error)
        }
    }

    func computer(_ id: UUID) -> Computer? {
        do {
            return try database.read { try Computer.fetchOne($0, key: id) }
        } catch {
            StorageNotice.shared.report("Couldn’t Load Connections", error: error)
            return nil
        }
    }

    func stored(_ id: UUID) -> StoredComputer? {
        guard let computer = computer(id) else { return nil }
        return StoredComputer(
            username: computer.username,
            password: computer.authenticates ? CredentialStore.password(for: computer.id) : nil,
            memory: computer.memory,
            networkConfiguration: computer.networkConfiguration,
            device: computer.model.isEmpty ? nil : DeviceInfo(model: computer.model, enclosureColor: computer.enclosureColor),
            usesHighPerformance: computer.usesHighPerformance,
            deviceType: computer.usesHighPerformance ? computer.deviceType : nil,
            keyboardSources: computer.keyboardSources,
            trustedFingerprint: computer.trustedFingerprint,
            wakeMAC: computer.wakeMAC,
            wakesBeforeConnecting: computer.wakesBeforeConnecting
        )
    }

    func computer(at address: ComputerAddress, remoteProtocol: RemoteProtocol, username: String?) -> Computer? {
        do {
            return try database.read { try Self.computer(in: $0, at: address, remoteProtocol: remoteProtocol, username: username) }
        } catch {
            StorageNotice.shared.report("Couldn’t Load Connections", error: error)
            return nil
        }
    }

    private static func computer(in db: Database, at address: ComputerAddress, remoteProtocol: RemoteProtocol, username: String?) throws
        -> Computer?
    {
        let computers = try Computer.order(Column("createdAt")).fetchAll(db).filter {
            $0.remoteProtocol == remoteProtocol && $0.address.matches(address)
        }
        guard let username else { return computers.first }
        return computers.first { $0.username == username } ?? computers.first { $0.username.isEmpty }
    }

    func save(_ computer: Computer, modify: (inout Computer) -> Void) throws -> Computer {
        try database.write { db in
            var saved = try Computer.fetchOne(db, key: computer.id) ?? computer
            modify(&saved)
            try saved.save(db)
            return saved
        }
    }

    func delete(_ id: UUID) throws {
        _ = try database.write { try Computer.deleteOne($0, key: id) }
    }

    func record(_ connection: ConnectionRecord) throws -> UUID {
        let username = connection.username.isEmpty ? nil : connection.username
        return try database.write { db in
            var computer: Computer
            var created = false
            if let id = connection.computerID, let saved = try Computer.fetchOne(db, key: id) {
                computer = saved
            } else if let saved = try Self.computer(
                in: db, at: connection.address, remoteProtocol: connection.remoteProtocol, username: username)
            {
                computer = saved
            } else {
                computer = Computer(name: connection.name, address: connection.address, remoteProtocol: connection.remoteProtocol)
                computer.remember(connection.memory)
                created = true
            }
            if let username, computer.username != username {
                computer.username = username
                computer.password = ""
                computer.authenticates = false
                CredentialStore.deletePassword(for: computer.id)
            }
            switch connection.password {
            case .keep:
                break
            case .save(let password):
                computer.password = ""
                computer.authenticates = true
                CredentialStore.setPassword(password, for: computer.id)
            case .delete:
                computer.password = ""
                computer.authenticates = false
                CredentialStore.deletePassword(for: computer.id)
            }
            computer.lastConnected = Date()
            computer.remoteProtocol = connection.remoteProtocol
            // A runtime fallback (the media stream could not start) must not
            // rewrite the user's saved protocol choice. Otherwise one bad
            // network turns an Apple VNC connection into plain VNC for good,
            // and the Mac never gets its virtual display again.
            if created {
                computer.usesHighPerformance = connection.usesHighPerformance
            }
            if let device = connection.device {
                computer.apply(device)
            }
            try computer.save(db)
            return computer.id
        }
    }

    @discardableResult
    func importConnection(_ connection: ImportedConnection) throws -> (id: UUID, created: Bool) {
        let (id, created) = try database.write { db -> (UUID, Bool) in
            let existing = try Computer.order(Column("createdAt")).fetchAll(db).first {
                $0.remoteProtocol == connection.remoteProtocol && $0.address.matches(connection.address)
                    && $0.username == connection.username
            }
            var computer =
                existing
                ?? Computer(
                    name: connection.name, address: connection.address, remoteProtocol: connection.remoteProtocol,
                    username: connection.username)
            if !connection.name.isEmpty {
                computer.name = connection.name
            }
            if let usesHighPerformance = connection.usesHighPerformance {
                computer.usesHighPerformance = usesHighPerformance
            }
            if let networkConfiguration = connection.networkConfiguration {
                computer.networkConfiguration = networkConfiguration
            }
            if connection.password != nil || !connection.username.isEmpty {
                computer.authenticates = true
            }
            try computer.save(db)
            return (computer.id, existing == nil)
        }
        if let password = connection.password {
            CredentialStore.setPassword(password, for: id)
        }
        return (id, created)
    }

    func remember(_ memory: SessionMemory, for id: UUID) throws {
        try update(id) { $0.remember(memory) }
    }

    func setDevice(_ device: DeviceInfo, for id: UUID) throws {
        try update(id) { $0.apply(device) }
    }

    func setKeyboardSources(_ sources: [String], for id: UUID) throws {
        try update(id) { $0.keyboardSources = sources }
    }

    func setTrustedFingerprint(_ fingerprint: String, for id: UUID) throws {
        try update(id) { $0.trustedFingerprint = fingerprint }
    }

    func setThumbnail(_ thumbnail: Data, for id: UUID) throws {
        try update(id) { $0.thumbnail = thumbnail }
    }

    private func update(_ id: UUID, _ modify: (inout Computer) -> Void) throws {
        return try database.write { db in
            guard var computer = try Computer.fetchOne(db, key: id) else { return }
            try computer.updateChanges(db, modify: modify)
        }
    }
}
