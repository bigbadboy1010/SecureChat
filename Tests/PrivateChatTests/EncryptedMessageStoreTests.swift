import CryptoKit
import XCTest
@testable import PrivateChat

final class EncryptedMessageStoreTests: XCTestCase {
    func testVersionedSnapshotPersistsDeletionAndDraftCleanupAcrossNewStoreInstances() throws {
        let directory = try TestDirectoryFactory.make()
        let keychain = MockKeychainStore()
        let crypto = CryptoService()
        let conversationID = UUID()
        let deletedID = UUID()
        let expiresAt = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshot = MessageStoreSnapshot(
            conversations: [StoredConversation(conversation: Conversation(id: conversationID, title: "Retained empty chat", peerID: "sender", createdAt: expiresAt, updatedAt: expiresAt), messages: [])],
            deletionTombstones: [MessageDeletionTombstone(senderID: "sender", messageID: deletedID, expiresAt: expiresAt)],
            pendingDraftDeletions: [conversationID],
            discardedLegacyDraftIDs: [conversationID],
            pendingMessageCryptoDeletions: [MessageCryptoDeletion(messageID: deletedID, peerID: "sender")],
            pendingPeerCryptoDeletions: ["sender"],
            pendingAttachmentDeletions: [deletedID]
        )
        let writer = try EncryptedMessageStore(keychain: keychain, crypto: crypto, storageDirectoryURL: directory)
        try writer.saveSnapshot(snapshot)
        let reader = try EncryptedMessageStore(keychain: keychain, crypto: crypto, storageDirectoryURL: directory)
        XCTAssertEqual(try reader.loadSnapshot(), snapshot)
        // A compatibility history-only save must not erase the replay defense.
        try reader.save([])
        let reopened = try EncryptedMessageStore(keychain: keychain, crypto: crypto, storageDirectoryURL: directory)
        XCTAssertEqual(try reopened.loadSnapshot().deletionTombstones, snapshot.deletionTombstones)
        XCTAssertEqual(try reopened.loadSnapshot().pendingDraftDeletions, [conversationID])
        XCTAssertEqual(try reopened.loadSnapshot().pendingMessageCryptoDeletions, snapshot.pendingMessageCryptoDeletions)
        XCTAssertEqual(try reopened.loadSnapshot().pendingPeerCryptoDeletions, ["sender"])
        XCTAssertEqual(try reopened.loadSnapshot().pendingAttachmentDeletions, [deletedID])
    }

    func testVersionOneSnapshotWithoutAttachmentJournalStillLoads() throws {
        struct PreviousSnapshot: Encodable {
            let version = 1
            let conversations: [StoredConversation]
            let deletionTombstones: [MessageDeletionTombstone]
            let pendingDraftDeletions: Set<UUID>
            let discardedLegacyDraftIDs: Set<UUID>
            let pendingMessageCryptoDeletions: Set<MessageCryptoDeletion>
            let pendingPeerCryptoDeletions: Set<String>
        }
        let directory = try TestDirectoryFactory.make()
        let keychain = MockKeychainStore()
        let crypto = CryptoService()
        let key = Data(repeating: 0x24, count: 32)
        try keychain.writeData(key, account: "local.encryptedMessageStore.key.v1")
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let chat = StoredConversation(conversation: Conversation(title: "Before cleanup journal", peerID: nil,
            createdAt: timestamp, updatedAt: timestamp), messages: [])
        let previous = PreviousSnapshot(conversations: [chat], deletionTombstones: [], pendingDraftDeletions: [],
            discardedLegacyDraftIDs: [], pendingMessageCryptoDeletions: [], pendingPeerCryptoDeletions: [])
        let plaintext = try DateCoding.makeEncoder().encode(previous)
        let encrypted = try crypto.encrypt(plaintext, key: SymmetricKey(data: key), aad: Data("PrivateChat/EncryptedMessageStore/v1".utf8))
        try encrypted.write(to: directory.appendingPathComponent("messages.store"))
        let reader = try EncryptedMessageStore(keychain: keychain, crypto: crypto, storageDirectoryURL: directory)
        let migrated = try reader.loadSnapshot()
        XCTAssertEqual(migrated.conversations, [chat])
        XCTAssertTrue(migrated.pendingAttachmentDeletions.isEmpty)
        try reader.saveSnapshot(migrated)
        XCTAssertEqual(try reader.loadSnapshot(), migrated)
    }

    func testLegacyEncryptedArrayMigratesWithoutLosingHistory() throws {
        let directory = try TestDirectoryFactory.make()
        let keychain = MockKeychainStore()
        let crypto = CryptoService()
        let key = Data(repeating: 0x42, count: 32)
        try keychain.writeData(key, account: "local.encryptedMessageStore.key.v1")
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let history = [StoredConversation(conversation: Conversation(title: "Existing installation", peerID: nil, createdAt: timestamp, updatedAt: timestamp), messages: [])]
        let oldBytes = try DateCoding.makeEncoder().encode(history)
        let encrypted = try crypto.encrypt(oldBytes, key: SymmetricKey(data: key), aad: Data("PrivateChat/EncryptedMessageStore/v1".utf8))
        try encrypted.write(to: directory.appendingPathComponent("messages.store"))
        let store = try EncryptedMessageStore(keychain: keychain, crypto: crypto, storageDirectoryURL: directory)
        var migrated = try store.loadSnapshot()
        XCTAssertEqual(migrated.conversations, history)
        XCTAssertTrue(migrated.deletionTombstones.isEmpty)
        migrated.pendingDraftDeletions.insert(history[0].id)
        try store.saveSnapshot(migrated)
        let reader = try EncryptedMessageStore(keychain: keychain, crypto: crypto, storageDirectoryURL: directory)
        XCTAssertEqual(try reader.loadSnapshot(), migrated)
    }

    func testSaveLoadRoundTripPersistsEncryptedConversation() throws {
        let storageURL = try TestDirectoryFactory.make()
        let keychain = MockKeychainStore()
        let crypto = CryptoService()
        let conversationID = UUID()
        let conversation = StoredConversation(
            conversation: Conversation(
                id: conversationID,
                title: "Audit Chat",
                peerID: "peer-1"
            ),
            messages: [
                ChatMessage(
                    conversationID: conversationID,
                    senderID: "alice",
                    recipientID: "bob",
                    body: "Geheimer Inhalt",
                    status: .sent,
                    isIncoming: false
                )
            ]
        )

        let writer = try EncryptedMessageStore(keychain: keychain, crypto: crypto, storageDirectoryURL: storageURL)
        try writer.save([conversation])

        let rawFile = try Data(contentsOf: storageURL.appendingPathComponent("messages.store"))
        XCTAssertFalse(String(data: rawFile, encoding: .utf8)?.contains("Geheimer Inhalt") == true)

        let reader = try EncryptedMessageStore(keychain: keychain, crypto: crypto, storageDirectoryURL: storageURL)
        let loaded = try reader.load()

        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.conversation.title, "Audit Chat")
        XCTAssertEqual(loaded.first?.messages.first?.body, "Geheimer Inhalt")
        XCTAssertEqual(loaded.first?.messages.first?.status, .sent)
    }

    func testMissingStoreLoadsEmptyList() throws {
        let store = try EncryptedMessageStore(
            keychain: MockKeychainStore(),
            crypto: CryptoService(),
            storageDirectoryURL: try TestDirectoryFactory.make()
        )

        XCTAssertEqual(try store.load(), [])
    }

    func testCorruptedStoreFailsClosed() throws {
        let storageURL = try TestDirectoryFactory.make()
        let fileURL = storageURL.appendingPathComponent("messages.store")
        try Data("not-a-valid-aes-gcm-box".utf8).write(to: fileURL)

        let store = try EncryptedMessageStore(
            keychain: MockKeychainStore(),
            crypto: CryptoService(),
            storageDirectoryURL: storageURL
        )

        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? PrivateChatError, .decryptionFailed)
        }
    }
}
