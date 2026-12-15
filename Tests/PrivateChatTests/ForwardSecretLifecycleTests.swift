import CryptoKit
import Foundation
import XCTest
@testable import PrivateChat

@MainActor
final class ForwardSecretLifecycleTests: XCTestCase {
    private struct StoredPacket: Decodable {
        let packet: OutboundTransportPacket
        let messageID: UUID
        let kind: TransportPayloadKind
    }

    private struct StoredJournal: Decodable {
        let senderID: String
        let messageID: UUID?
        let kind: TransportPayloadKind?
        let acknowledgementRequestedAt: Date?
    }

    private struct StoredState: Decodable {
        struct Connection: Decodable { let identity: String; let sessionIDs: [String] }
        let identity: String
        let engine: String
        let peers: [String: Connection]
        let outbound: [String: StoredPacket]
        let inbound: [String: StoredJournal]
        let claims: [String: UUID]
    }

    private func peer(_ name: String) throws -> SyntheticOlmPeer {
        let crypto = CryptoService()
        let signing = Curve25519.Signing.PrivateKey()
        return try SyntheticOlmPeer(LocalIdentity(
            id: crypto.peerID(publicKeyData: signing.publicKey.rawRepresentation), displayName: name,
            keyAgreementPrivateKey: .init(), signingPrivateKey: signing
        ))
    }

    private func message(from sender: SyntheticOlmPeer, to receiver: SyntheticOlmPeer, id: UUID = UUID()) -> TransportMessagePayload {
        TransportMessagePayload(
            version: 3, kind: .message, messageID: id, conversationID: UUID(),
            senderID: sender.identity.id, recipientID: receiver.identity.id,
            body: "Synthetic lifecycle message", createdAt: Date(), deliveredMessageID: nil
        )
    }

    private func receipt(for original: TransportMessagePayload, at date: Date = Date()) -> TransportMessagePayload {
        TransportMessagePayload(
            version: 3, kind: .deliveryReceipt, messageID: original.messageID,
            conversationID: original.conversationID, senderID: original.recipientID,
            recipientID: original.senderID, body: nil, createdAt: date,
            deliveredMessageID: original.messageID
        )
    }

    private func restart(_ owner: SyntheticOlmPeer) throws -> ForwardSecretService {
        let service = ForwardSecretService(store: owner.storage, local: owner.identity)
        try service.load()
        return service
    }

    private func state(_ owner: SyntheticOlmPeer) throws -> StoredState {
        try DateCoding.makeDecoder().decode(StoredState.self, from: XCTUnwrap(owner.storage.data))
    }

    private func assertCapacity(_ expected: ForwardSecretCapacity, file: StaticString = #filePath, line: UInt = #line, operation: () throws -> Void) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { error in
            guard case ForwardSecretError.capacity(let actual) = error else {
                return XCTFail("Expected a capacity error, received \(error)", file: file, line: line)
            }
            XCTAssertEqual(actual, expected, file: file, line: line)
        }
    }

    func testMoreThanThousandReceiptLifecyclesDoNotAccumulateAndRetryExactlyAcrossRestart() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        try alice.establish(to: bob)
        var sender = alice.crypto
        var receiver = bob.crypto

        for index in 0..<1_025 {
            let original = message(from: alice, to: bob)
            let packet = try sender.makePacket(payload: original, recipientID: bob.identity.id, packetID: UUID())
            _ = try receiver.receive(packet, peer: bob.trustedPeer(alice.identity))
            let acknowledgement = receipt(for: original)
            let receiptID = StableRelayPacketIdentifier.make(messageID: original.messageID, recipientID: alice.identity.id, kind: .deliveryReceipt)
            let sentReceipt = try receiver.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID)

            if index.isMultiple(of: 64) {
                receiver = try restart(bob)
                sender = try restart(alice)
                let retried = try receiver.makePacket(
                    payload: receipt(for: original, at: acknowledgement.createdAt.addingTimeInterval(1)),
                    recipientID: alice.identity.id, packetID: receiptID
                )
                XCTAssertEqual(sentReceipt, retried, "Restart must preserve the exact receipt ciphertext and signature")
            }

            _ = try sender.receive(sentReceipt, peer: alice.trustedPeer(bob.identity))
            try sender.delivered(messageID: original.messageID, peerID: bob.identity.id)
            try sender.prepareAcknowledgement(packetID: sentReceipt.id)
            try sender.acknowledged(packetID: sentReceipt.id)
            try receiver.prepareAcknowledgement(packetID: packet.id)
            try receiver.acknowledged(packetID: packet.id)
            if index.isMultiple(of: 64) {
                XCTAssertTrue(try state(alice).outbound.isEmpty)
                XCTAssertTrue(try state(bob).outbound.isEmpty)
                XCTAssertTrue(try state(bob).inbound.isEmpty)
            }
        }

        let restarted = try restart(bob)
        XCTAssertTrue(try state(alice).outbound.isEmpty)
        XCTAssertTrue(try state(bob).outbound.isEmpty)
        XCTAssertTrue(try state(alice).inbound.isEmpty)
        XCTAssertTrue(try state(bob).inbound.isEmpty)
        _ = try restarted.makePacket(payload: message(from: bob, to: alice), recipientID: alice.identity.id, packetID: UUID())
    }

    func testReceiptRemovalWaitsForEveryOriginalJournalAndCannotReencryptCompletedReceiptID() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        let original = message(from: alice, to: bob)
        let first = try alice.packet(to: bob, payload: original)
        let second = try alice.crypto.makePacket(payload: original, recipientID: bob.identity.id, packetID: UUID())
        _ = try bob.crypto.receive(first, peer: bob.trustedPeer(alice.identity))
        _ = try bob.crypto.receive(second, peer: bob.trustedPeer(alice.identity))
        let acknowledgement = receipt(for: original)
        let receiptID = UUID()
        let exact = try bob.crypto.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID)

        try bob.crypto.acknowledged(packetID: first.id)
        let restarted = try restart(bob)
        XCTAssertEqual(try restarted.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID), exact)
        try restarted.acknowledged(packetID: second.id)
        XCTAssertTrue(try state(bob).outbound.isEmpty)
        let before = bob.storage.data
        XCTAssertThrowsError(try restarted.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID)) { error in
            guard case ForwardSecretError.receiptNotPending = error else { return XCTFail("Expected completed receipt rejection") }
        }
        XCTAssertEqual(before, bob.storage.data, "Completed stable IDs must not advance the ratchet again")
    }

    func testPendingReceiptsAndUserPacketsHaveIndependentBoundedCapacity() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        try alice.establish(to: bob)
        let firstUser = message(from: alice, to: bob)
        _ = try alice.crypto.makePacket(payload: firstUser, recipientID: bob.identity.id, packetID: UUID())
        for _ in 1..<ForwardSecretService.maximumPendingUserPackets {
            _ = try alice.crypto.makePacket(payload: message(from: alice, to: bob), recipientID: bob.identity.id, packetID: UUID())
        }
        let fullUserState = alice.storage.data
        assertCapacity(.messageOutbox) {
            _ = try alice.crypto.makePacket(payload: message(from: alice, to: bob), recipientID: bob.identity.id, packetID: UUID())
        }
        XCTAssertEqual(fullUserState, alice.storage.data)

        var originals: [OutboundTransportPacket] = []
        var lastOriginal: TransportMessagePayload?
        for _ in 0...ForwardSecretService.maximumPendingReceiptPackets {
            let original = message(from: bob, to: alice)
            let packet = try bob.packet(to: alice, payload: original)
            _ = try alice.crypto.receive(packet, peer: alice.trustedPeer(bob.identity))
            originals.append(packet)
            lastOriginal = original
            if originals.count <= ForwardSecretService.maximumPendingReceiptPackets {
                _ = try alice.crypto.makePacket(payload: receipt(for: original), recipientID: bob.identity.id, packetID: UUID())
            }
        }
        let overflowReceipt = receipt(for: try XCTUnwrap(lastOriginal))
        let fullReceiptState = alice.storage.data
        assertCapacity(.receiptOutbox) {
            _ = try alice.crypto.makePacket(payload: overflowReceipt, recipientID: bob.identity.id, packetID: UUID())
        }
        XCTAssertEqual(fullReceiptState, alice.storage.data)
        XCTAssertEqual(try state(alice).outbound.count, 512)

        try alice.crypto.acknowledged(packetID: try XCTUnwrap(originals.first).id)
        _ = try alice.crypto.makePacket(payload: overflowReceipt, recipientID: bob.identity.id, packetID: UUID())
        assertCapacity(.messageOutbox) {
            _ = try alice.crypto.makePacket(payload: message(from: alice, to: bob), recipientID: bob.identity.id, packetID: UUID())
        }
        try alice.crypto.discardPendingMessage(messageID: firstUser.messageID, peerID: bob.identity.id)
        _ = try alice.crypto.makePacket(payload: message(from: alice, to: bob), recipientID: bob.identity.id, packetID: UUID())
        XCTAssertEqual(try state(alice).outbound.count, 512)
    }

    func testLegacyCompletedReceiptBacklogIsPrunedWhilePendingCiphertextSurvivesMigration() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        var legacyCompletedReceipts: [String: Any] = [:]
        for _ in 0..<160 {
            let completedOriginal = message(from: alice, to: bob)
            let completedPacket = try alice.packet(to: bob, payload: completedOriginal)
            _ = try bob.crypto.receive(completedPacket, peer: bob.trustedPeer(alice.identity))
            let completedID = UUID()
            let completedReceipt = try bob.crypto.makePacket(
                payload: receipt(for: completedOriginal), recipientID: alice.identity.id, packetID: completedID
            )
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(bob.storage.data)) as? [String: Any])
            let entries = try XCTUnwrap(saved["outbound"] as? [String: Any])
            legacyCompletedReceipts[completedID.uuidString.lowercased()] = try XCTUnwrap(entries[completedID.uuidString.lowercased()])
            _ = try alice.crypto.receive(completedReceipt, peer: alice.trustedPeer(bob.identity))
            try alice.crypto.delivered(messageID: completedOriginal.messageID, peerID: bob.identity.id)
            try alice.crypto.acknowledged(packetID: completedReceipt.id)
            try bob.crypto.acknowledged(packetID: completedPacket.id)
        }
        let original = message(from: alice, to: bob)
        let packet = try alice.packet(to: bob, payload: original)
        _ = try bob.crypto.receive(packet, peer: bob.trustedPeer(alice.identity))
        let pendingPayload = receipt(for: original)
        let pendingID = UUID()
        let pendingPacket = try bob.crypto.makePacket(payload: pendingPayload, recipientID: alice.identity.id, packetID: pendingID)

        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(bob.storage.data)) as? [String: Any])
        var outbound = try XCTUnwrap(root["outbound"] as? [String: Any])
        // Recreate the pre-upgrade retention behavior with genuinely signed,
        // completed receipt records, not altered ciphertext or fabricated IDs.
        outbound.merge(legacyCompletedReceipts) { current, _ in current }
        root["outbound"] = outbound
        var inbound = try XCTUnwrap(root["inbound"] as? [String: Any])
        var oldJournal = try XCTUnwrap(inbound[packet.id.uuidString.lowercased()] as? [String: Any])
        oldJournal.removeValue(forKey: "messageID")
        oldJournal.removeValue(forKey: "kind")
        inbound[packet.id.uuidString.lowercased()] = oldJournal
        root["inbound"] = inbound
        bob.storage.data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])

        let restored = try restart(bob)
        XCTAssertEqual(try state(bob).outbound.count, 1)
        XCTAssertEqual(try state(bob).inbound[packet.id.uuidString.lowercased()]?.messageID, original.messageID)
        XCTAssertTrue(try restored.pendingAcknowledgementIDs().isEmpty, "Migration must not authorize deletion of an unprocessed legacy journal")
        XCTAssertEqual(try restored.makePacket(payload: pendingPayload, recipientID: alice.identity.id, packetID: pendingID), pendingPacket)
        try restored.acknowledged(packetID: packet.id)
        XCTAssertTrue(try state(bob).outbound.isEmpty)
    }

    func testDeletingPeerRemovesOnlyItsSessionsAndPendingStateWithoutReplacingLocalAccount() throws {
        let alice = try peer("Alice"), bob = try peer("Bob"), carol = try peer("Carol")
        let outgoing = try alice.packet(to: bob, payload: message(from: alice, to: bob))
        _ = try bob.crypto.receive(outgoing, peer: bob.trustedPeer(alice.identity))
        let incoming = try bob.crypto.makePacket(payload: message(from: bob, to: alice), recipientID: alice.identity.id, packetID: UUID())
        _ = try alice.crypto.receive(incoming, peer: alice.trustedPeer(bob.identity))
        _ = try alice.packet(to: carol, payload: message(from: alice, to: carol))
        _ = try alice.crypto.claimID(peerID: bob.identity.id)
        let before = try state(alice)
        let beforeEngine = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(before.engine.utf8)) as? [String: Any])
        let beforeAccount = try JSONSerialization.data(withJSONObject: XCTUnwrap(beforeEngine["account"]), options: [.sortedKeys])

        try alice.crypto.discardPeer(peerID: bob.identity.id)
        let restored = try restart(alice)
        let after = try state(alice)
        XCTAssertEqual(before.identity, after.identity)
        XCTAssertNil(after.peers[bob.identity.id])
        XCTAssertNotNil(after.peers[carol.identity.id])
        XCTAssertNil(after.claims[bob.identity.id])
        XCTAssertFalse(after.inbound.values.contains { $0.senderID == bob.identity.id })
        XCTAssertFalse(after.outbound.values.contains { $0.packet.recipientID == bob.identity.id })
        XCTAssertTrue(try restored.needsSession(peerID: bob.identity.id))
        XCTAssertFalse(try restored.needsSession(peerID: carol.identity.id))
        let afterEngine = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(after.engine.utf8)) as? [String: Any])
        XCTAssertEqual(beforeAccount, try JSONSerialization.data(withJSONObject: XCTUnwrap(afterEngine["account"]), options: [.sortedKeys]))
        let enginePeers = try XCTUnwrap(afterEngine["peers"] as? [String: Any])
        XCTAssertNil(enginePeers[bob.identity.id])
        XCTAssertNotNil(enginePeers[carol.identity.id])
        XCTAssertThrowsError(try restored.receive(incoming, peer: alice.trustedPeer(bob.identity)))
    }

    func testIdentityChangeRequiresFreshExplicitReverificationAndCannotSilentlyReset() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        try alice.establish(to: bob)
        let replacementBob = try SyntheticOlmPeer(bob.identity)
        let claimID = try alice.crypto.claimID(peerID: bob.identity.id)
        let claim = replacementBob.claim(requester: alice.identity.id, claimID: claimID)
        let before = alice.storage.data
        XCTAssertThrowsError(try alice.crypto.acceptClaim(claim, peer: alice.trustedPeer(bob.identity))) { error in
            guard case ForwardSecretError.identityChanged = error else { return XCTFail("Expected pinned identity rejection") }
        }
        XCTAssertEqual(before, alice.storage.data)
        var verified = alice.trustedPeer(bob.identity)
        verified.lastVerifiedAt = Date().addingTimeInterval(-600)
        XCTAssertThrowsError(try alice.crypto.resetSessionForReverifiedPeer(verified))
        XCTAssertEqual(before, alice.storage.data)
        verified.lastVerifiedAt = Date()
        verified.trustState = .unverified
        XCTAssertThrowsError(try alice.crypto.resetSessionForReverifiedPeer(verified))
        XCTAssertEqual(before, alice.storage.data)

        verified.trustState = .verified
        try alice.crypto.resetSessionForReverifiedPeer(verified)
        let nextID = try alice.crypto.claimID(peerID: bob.identity.id)
        try alice.crypto.acceptClaim(replacementBob.claim(requester: alice.identity.id, claimID: nextID), peer: verified)
        let packet = try alice.crypto.makePacket(payload: message(from: alice, to: replacementBob), recipientID: bob.identity.id, packetID: UUID())
        _ = try replacementBob.crypto.receive(packet, peer: replacementBob.trustedPeer(alice.identity))
    }

    func testUnloadRequiresReloadButRetainsExactCommittedPacket() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        let original = message(from: alice, to: bob)
        let packet = try alice.packet(to: bob, payload: original)
        let before = alice.storage.data
        alice.crypto.unload()
        XCTAssertFalse(alice.crypto.blocked)
        XCTAssertThrowsError(try alice.crypto.needsSession(peerID: bob.identity.id))
        try alice.crypto.load()
        XCTAssertEqual(try alice.crypto.makePacket(payload: original, recipientID: bob.identity.id, packetID: packet.id), packet)
        XCTAssertEqual(before, alice.storage.data)
    }

    func testFailedReceiptCleanupKeepsOriginalAndExactRetryAndCannotBeUnloadedPastFailure() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        let original = message(from: alice, to: bob)
        let packet = try alice.packet(to: bob, payload: original)
        _ = try bob.crypto.receive(packet, peer: bob.trustedPeer(alice.identity))
        let acknowledgement = receipt(for: original)
        let receiptID = UUID()
        let sent = try bob.crypto.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID)
        let disk = FailingLifecycleStore(data: try XCTUnwrap(bob.storage.data))
        let service = ForwardSecretService(store: disk, local: bob.identity)
        try service.load()
        try service.prepareAcknowledgement(packetID: packet.id)
        let before = disk.data
        disk.failWrites = true

        XCTAssertThrowsError(try service.acknowledged(packetID: packet.id))
        XCTAssertTrue(service.blocked)
        XCTAssertEqual(before, disk.data)
        service.unload()
        disk.failWrites = false
        XCTAssertThrowsError(try service.load(), "A live poisoned instance must not silently recover")

        let restored = ForwardSecretService(store: disk, local: bob.identity)
        try restored.load()
        XCTAssertEqual(try restored.pendingAcknowledgementIDs(), [packet.id])
        XCTAssertEqual(try restored.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID), sent)
        try restored.acknowledged(packetID: packet.id)
        let saved = try DateCoding.makeDecoder().decode(StoredState.self, from: XCTUnwrap(disk.data))
        XCTAssertTrue(saved.inbound.isEmpty)
        XCTAssertTrue(saved.outbound.isEmpty)
    }

    func testPreparedAcknowledgementSurvivesLockAndRestartWithoutReceivingOriginalAgain() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        let original = message(from: alice, to: bob)
        let packet = try alice.packet(to: bob, payload: original)
        _ = try bob.crypto.receive(packet, peer: bob.trustedPeer(alice.identity))
        let acknowledgement = receipt(for: original)
        let receiptID = UUID()
        let exactReceipt = try bob.crypto.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID)
        XCTAssertTrue(try bob.crypto.pendingAcknowledgementIDs().isEmpty)

        // The application has durably processed the original and the relay has
        // accepted its receipt. Persist the DELETE decision before the request.
        try bob.crypto.prepareAcknowledgement(packetID: packet.id)
        let prepared = bob.storage.data
        XCTAssertNotNil(try state(bob).inbound[packet.id.uuidString.lowercased()]?.acknowledgementRequestedAt)
        try bob.crypto.prepareAcknowledgement(packetID: packet.id)
        XCTAssertEqual(prepared, bob.storage.data, "Repeated preparation must retain the first durable decision")
        bob.crypto.unload()
        XCTAssertThrowsError(try bob.crypto.pendingAcknowledgementIDs())

        // A successful remote DELETE may have lost its response during lock or
        // termination. Resume from local intent without another inbox delivery.
        let restored = try restart(bob)
        XCTAssertEqual(try restored.pendingAcknowledgementIDs(), [packet.id])
        XCTAssertEqual(try restored.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID), exactReceipt)
        try restored.acknowledged(packetID: packet.id)
        XCTAssertTrue(try restored.pendingAcknowledgementIDs().isEmpty)
        XCTAssertTrue(try state(bob).inbound.isEmpty)
        XCTAssertTrue(try state(bob).outbound.isEmpty)
        let completed = bob.storage.data
        try restored.acknowledged(packetID: packet.id)
        XCTAssertEqual(completed, bob.storage.data, "A repeated successful DELETE must have idempotent local cleanup")
        XCTAssertThrowsError(try restored.prepareAcknowledgement(packetID: UUID()))
        XCTAssertEqual(completed, bob.storage.data, "Unknown packet IDs must not create acknowledgement intents")
    }

    func testAcknowledgementPreparationFailurePreservesJournalAndFailsClosed() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        let original = message(from: alice, to: bob)
        let packet = try alice.packet(to: bob, payload: original)
        _ = try bob.crypto.receive(packet, peer: bob.trustedPeer(alice.identity))
        let acknowledgement = receipt(for: original)
        let receiptID = UUID()
        let exactReceipt = try bob.crypto.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID)
        let disk = FailingLifecycleStore(data: try XCTUnwrap(bob.storage.data))
        let service = ForwardSecretService(store: disk, local: bob.identity)
        try service.load()
        let before = disk.data
        disk.failWrites = true

        XCTAssertThrowsError(try service.prepareAcknowledgement(packetID: packet.id)) { error in
            guard case ForwardSecretError.persistence = error else { return XCTFail("Expected persistence failure") }
        }
        XCTAssertTrue(service.blocked)
        XCTAssertEqual(before, disk.data)
        XCTAssertThrowsError(try service.pendingAcknowledgementIDs(), "An undurable processing decision must not authorize remote deletion")
        service.unload()
        disk.failWrites = false
        XCTAssertThrowsError(try service.load(), "Unloading must not repair a poisoned live instance")

        let restored = ForwardSecretService(store: disk, local: bob.identity)
        try restored.load()
        XCTAssertTrue(try restored.pendingAcknowledgementIDs().isEmpty)
        XCTAssertEqual(try restored.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID), exactReceipt)
        try restored.prepareAcknowledgement(packetID: packet.id)
        XCTAssertEqual(try restored.pendingAcknowledgementIDs(), [packet.id])
        try restored.acknowledged(packetID: packet.id)
        XCTAssertTrue(try restored.pendingAcknowledgementIDs().isEmpty)
    }

    func testReceiptRetryRejectsChangedSemanticPayloadWithoutChangingCommittedState() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        let original = message(from: alice, to: bob)
        let packet = try alice.packet(to: bob, payload: original)
        _ = try bob.crypto.receive(packet, peer: bob.trustedPeer(alice.identity))
        let acknowledgement = receipt(for: original)
        let receiptID = UUID()
        _ = try bob.crypto.makePacket(payload: acknowledgement, recipientID: alice.identity.id, packetID: receiptID)
        let changed = TransportMessagePayload(
            version: 3, kind: .deliveryReceipt, messageID: original.messageID,
            conversationID: UUID(), senderID: bob.identity.id, recipientID: alice.identity.id,
            body: nil, createdAt: Date(), deliveredMessageID: original.messageID
        )
        let before = bob.storage.data
        XCTAssertThrowsError(try bob.crypto.makePacket(payload: changed, recipientID: alice.identity.id, packetID: receiptID))
        XCTAssertEqual(before, bob.storage.data)
    }

    func testMaximumAcceptedChunkBudgetCanHoldAnEightMiBAttachment() throws {
        let alice = try peer("Alice"), bob = try peer("Bob")
        let bytes = Data(repeating: 42, count: 65_536)
        let attachment = ChatAttachment(id: UUID(), kind: .document, fileName: "fixture.bin", mimeType: "application/octet-stream", byteCount: 8 * 1_048_576)
        let messageID = UUID(), conversationID = UUID(), timestamp = Date()
        func chunk(caption: String) -> TransportMessagePayload {
            TransportMessagePayload(
                version: 3, kind: .attachmentChunk, messageID: messageID, conversationID: conversationID,
                senderID: alice.identity.id, recipientID: bob.identity.id, body: caption,
                createdAt: timestamp, deliveredMessageID: nil, attachment: attachment,
                attachmentSHA256: RequestSigner.sha256Hex(bytes), chunkIndex: 127,
                totalChunks: 128, chunkDataBase64: bytes.base64EncodedString()
            )
        }
        let emptySize = try RelayWireCoding.makeEncoder().encode(chunk(caption: "")).count
        let caption = String(repeating: "x", count: ForwardSecretService.maximumPayloadBytes - 1 - emptySize)
        let largestChunk = chunk(caption: caption)
        XCTAssertEqual(try RelayWireCoding.makeEncoder().encode(largestChunk).count, ForwardSecretService.maximumPayloadBytes - 1)
        let packet = try alice.packet(to: bob, payload: largestChunk)
        XCTAssertLessThanOrEqual(try XCTUnwrap(Data(base64Encoded: packet.sealedPayloadBase64)).count, RelayWireCoding.maximumSealedPayloadBytes)
        _ = try bob.crypto.receive(packet, peer: bob.trustedPeer(alice.identity))
        // Pre-key packets are the largest Olm form; later chunk envelopes are
        // no larger. Reserve the actual largest accepted packet for all chunks.
        XCTAssertLessThanOrEqual(packet.sealedPayloadBase64.utf8.count * 128, ForwardSecretService.maximumUserPacketBytes)
        XCTAssertLessThanOrEqual(128, ForwardSecretService.maximumPendingUserPackets)
    }
}

private final class FailingLifecycleStore: ForwardSecretStoring {
    var data: Data?
    var failWrites = false

    init(data: Data) { self.data = data }
    func load() throws -> Data? { data }
    func save(_ data: Data) throws {
        guard !failWrites else { throw ForwardSecretError.persistence }
        self.data = data
    }
}
