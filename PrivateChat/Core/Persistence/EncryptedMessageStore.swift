import CryptoKit
import Foundation

protocol MessageStoring {
    func load() throws -> [StoredConversation]
    func save(_ conversations: [StoredConversation]) throws
    func loadSnapshot() throws -> MessageStoreSnapshot
    func saveSnapshot(_ snapshot: MessageStoreSnapshot) throws
}

extension MessageStoring {
    // Older synthetic stores only exercise history. Production implements the
    // snapshot operations below so deletion decisions never live in RAM alone.
    func loadSnapshot() throws -> MessageStoreSnapshot {
        MessageStoreSnapshot(conversations: try load())
    }

    func saveSnapshot(_ snapshot: MessageStoreSnapshot) throws {
        try save(snapshot.conversations)
    }
}

final class EncryptedMessageStore: MessageStoring {
    private enum Account {
        static let databaseKey = "local.encryptedMessageStore.key.v1"
    }

    private let durable = DurablePrivateFile()
    private let keychain: KeychainStoring
    private let crypto: CryptoServicing
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let fileURL: URL
    private let aad = Data("PrivateChat/EncryptedMessageStore/v1".utf8)

    init(
        keychain: KeychainStoring,
        crypto: CryptoServicing,
        fileManager: FileManager = .default,
        storageDirectoryURL: URL? = nil
    ) throws {
        self.keychain = keychain
        self.crypto = crypto
        self.encoder = DateCoding.makeEncoder()
        self.decoder = DateCoding.makeDecoder()

        let directoryURL: URL
        if let storageDirectoryURL {
            directoryURL = storageDirectoryURL
        } else {
            let applicationSupportURL = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            directoryURL = applicationSupportURL.appendingPathComponent("PrivateChat", isDirectory: true)
        }

        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try Self.excludeFromBackup(directoryURL)
        self.fileURL = directoryURL.appendingPathComponent("messages.store", isDirectory: false)
    }

    func load() throws -> [StoredConversation] {
        try loadSnapshot().conversations
    }

    func loadSnapshot() throws -> MessageStoreSnapshot {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return MessageStoreSnapshot()
        }

        do {
            let encryptedData = try Data(contentsOf: fileURL)
            let plaintext = try crypto.decrypt(encryptedData, key: try databaseKey(), aad: aad)
            // Version zero stored the top-level conversation array. Its AAD
            // and key remain unchanged so the upgrade preserves saved history.
            if plaintext.first(where: { ![9, 10, 13, 32].contains($0) }) == 91 {
                return MessageStoreSnapshot(conversations: try decoder.decode([StoredConversation].self, from: plaintext))
            }
            let snapshot = try decoder.decode(MessageStoreSnapshot.self, from: plaintext)
            guard snapshot.version == 1 else {
                throw PrivateChatError.persistenceFailed("Nicht unterstütztes Nachrichtenformat.")
            }
            return snapshot
        } catch let error as PrivateChatError {
            throw error
        } catch {
            throw PrivateChatError.persistenceFailed(error.localizedDescription)
        }
    }

    func save(_ conversations: [StoredConversation]) throws {
        var snapshot = try loadSnapshot()
        snapshot.conversations = conversations
        try saveSnapshot(snapshot)
    }

    func saveSnapshot(_ snapshot: MessageStoreSnapshot) throws {
        do {
            guard snapshot.version == 1 else {
                throw PrivateChatError.persistenceFailed("Nicht unterstütztes Nachrichtenformat.")
            }
            let plaintext = try encoder.encode(snapshot)
            let encryptedData = try crypto.encrypt(plaintext, key: try databaseKey(), aad: aad)
            try durable.write(encryptedData, to: fileURL)
            try Self.excludeFromBackup(fileURL)
        } catch let error as PrivateChatError {
            throw error
        } catch {
            throw PrivateChatError.persistenceFailed(error.localizedDescription)
        }
    }

    private static func excludeFromBackup(_ url: URL) throws {
        var mutableURL = url
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try mutableURL.setResourceValues(resourceValues)
    }

    private func databaseKey() throws -> SymmetricKey {
        if let storedKeyData = try keychain.readData(account: Account.databaseKey) {
            guard storedKeyData.count == 32 else {
                throw PrivateChatError.invalidKeyMaterial
            }
            return SymmetricKey(data: storedKeyData)
        }

        let keyData = try SecureRandom.data(byteCount: 32)
        try keychain.writeData(keyData, account: Account.databaseKey)
        return SymmetricKey(data: keyData)
    }
}
