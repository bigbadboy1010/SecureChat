import CryptoKit
import Foundation

/// A candidate ratchet state becomes visible only after its exact outbox packet
/// or decrypted recovery journal has been committed in the same transaction.
@MainActor
final class ForwardSecretService {
    // Reserve room for the Olm pre-key header and its Base64 expansion inside
    // the relay's 128 KiB decoded-envelope limit. Verify actual wire bytes too.
    static let maximumPayloadBytes = 96_000
    static let maximumPendingUserPackets = 384
    static let maximumPendingReceiptPackets = 128
    static let maximumPendingInboundPackets = 512
    static let maximumPendingClaims = 256
    static let maximumUserPacketBytes = 23 * 1_048_576
    static let maximumReceiptPacketBytes = 256 * 1_024
    static let maximumInboundPlaintextBytes = 1 * 1_048_576
    static let maximumEngineBytes = 2 * 1_048_576
    private static let maximumStoredBytes = 28 * 1_048_576

    private struct Connection: Codable {
        let identity: String
        var sessionIDs: [String]
    }

    private struct Sent: Codable {
        let packet: OutboundTransportPacket
        let digest: String
        let messageID: UUID
        let kind: TransportPayloadKind
    }

    private struct Received: Codable {
        let digest: String
        let plaintext: Data
        let expiresAt: Date
        let senderID: String
        // Optional only for migration of the existing encrypted version-1 store.
        let messageID: UUID?
        let kind: TransportPayloadKind?
        // A durable processing decision made before the remote DELETE. Absence
        // in older stores means that processing must be recovered first.
        var acknowledgementRequestedAt: Date?

        var receiptReference: ReceiptReference? {
            guard kind == .message || kind == .attachmentChunk, let messageID else { return nil }
            return ReceiptReference(messageID: messageID, peerID: senderID)
        }
    }

    private struct ReceiptReference: Hashable {
        let messageID: UUID
        let peerID: String
    }

    private struct State: Codable {
        let version: Int
        let owner: String
        let identity: String
        var engine: String
        var peers: [String: Connection] = [:]
        var outbound: [String: Sent] = [:]
        var inbound: [String: Received] = [:]
        var claims: [String: UUID] = [:]
        var pendingBatch: OlmPrekeyBatch?
        var sequence: Int = 0
        var lastPublication = Date.distantPast
        var keyExpiry: [String: Date] = [:]
    }

    private let store: ForwardSecretStoring
    private let local: LocalIdentity
    private var state: State?
    private(set) var blocked = false
    private let encoder = RelayWireCoding.makeEncoder()
    private let decoder = DateCoding.makeDecoder()

    init(store: ForwardSecretStoring, local: LocalIdentity) {
        self.store = store
        self.local = local
    }

    func load() throws {
        guard !blocked else { throw ForwardSecretError.persistence }
        if let data = try store.load() {
            var existing = try decoder.decode(State.self, from: data)
            guard existing.version == 1, existing.owner == local.id else {
                throw ForwardSecretError.persistence
            }
            let migrated = try migrateJournalMetadata(&existing)
            let cleaned = try clean(&existing)
            if migrated || cleaned {
                try commit(existing)
            } else {
                state = existing
            }
            return
        }
        let result = try OlmBridge.execute("new")
        guard let identity = result.identity else { throw ForwardSecretError.invalidBundle }
        try commit(State(version: 1, owner: local.id, identity: identity, engine: result.state))
    }

    /// Releases decrypted state when an authorized application session ends.
    /// A failed transaction stays poisoned; unloading must never conceal it.
    func unload() {
        guard !blocked else { return }
        state = nil
    }

    private func snapshot() throws -> State {
        guard !blocked, let state else { throw ForwardSecretError.persistence }
        return state
    }

    private func commit(_ next: State) throws {
        guard next.engine.utf8.count <= Self.maximumEngineBytes else {
            throw ForwardSecretError.capacity(.engineState)
        }
        let data = try encoder.encode(next)
        guard data.count < Self.maximumStoredBytes else {
            throw ForwardSecretError.capacity(.storedState)
        }
        do {
            try store.save(data)
            state = next
        } catch {
            blocked = true
            throw ForwardSecretError.persistence
        }
    }

    /// An old receipt without a pending original journal is completed or revoked.
    /// Pending originals retain the exact ciphertext, including after a crash.
    @discardableResult
    private func clean(_ next: inout State) throws -> Bool {
        let previousOutboundCount = next.outbound.count
        let previousInboundCount = next.inbound.count
        let now = Date()
        next.inbound = next.inbound.filter { $0.value.expiresAt > now }
        let pendingOriginals = Set(next.inbound.values.compactMap(\.receiptReference))
        next.outbound = next.outbound.filter { _, sent in
            guard sent.packet.expiresAt > now else { return false }
            guard sent.kind == .deliveryReceipt else { return true }
            return pendingOriginals.contains(ReceiptReference(messageID: sent.messageID, peerID: sent.packet.recipientID))
        }
        let expiredKeys = next.keyExpiry.filter { $0.value.addingTimeInterval(86_700) < now }.map(\.key)
        if !expiredKeys.isEmpty {
            next.engine = try OlmBridge.execute("remove_keys", state: next.engine, parameters: ["remove_keys": expiredKeys]).state
            for key in expiredKeys { next.keyExpiry.removeValue(forKey: key) }
        }
        return previousOutboundCount != next.outbound.count
            || previousInboundCount != next.inbound.count
            || !expiredKeys.isEmpty
    }

    private func migrateJournalMetadata(_ next: inout State) throws -> Bool {
        var migrated = false
        for (id, received) in next.inbound where received.messageID == nil || received.kind == nil {
            let payload = try decoder.decode(TransportMessagePayload.self, from: received.plaintext)
            guard payload.version == 3, payload.senderID == received.senderID, payload.recipientID == local.id else {
                throw ForwardSecretError.persistence
            }
            next.inbound[id] = Received(
                digest: received.digest, plaintext: received.plaintext, expiresAt: received.expiresAt,
                senderID: received.senderID, messageID: payload.messageID, kind: payload.kind,
                acknowledgementRequestedAt: received.acknowledgementRequestedAt
            )
            migrated = true
        }
        return migrated
    }

    func publicationIfNeeded(serverStatus: OlmPrekeyStatus? = nil) throws -> OlmPrekeyBatch? {
        var next = try snapshot()
        if let serverStatus {
            guard serverStatus.sequence <= next.sequence else { throw ForwardSecretError.persistence }
            if let identity = serverStatus.identity, identity != next.identity { throw ForwardSecretError.identityChanged }
        }
        if let pending = next.pendingBatch {
            if pending.keys.allSatisfy({ (ISO8601DateFormatter().date(from: $0.expiresAt) ?? .distantPast) > Date() }) {
                return pending
            }
            // A lost response may have published this batch. Retain its private
            // keys for one additional packet TTL before clean() removes them.
            next.engine = try OlmBridge.execute("published", state: next.engine).state
            next.pendingBatch = nil
        }
        let refill = serverStatus.map { $0.available < 25 } ?? false
        guard refill || Date().timeIntervalSince(next.lastPublication) >= 86_400 else { return nil }
        try clean(&next)
        let result = try OlmBridge.execute("keys", state: next.engine, parameters: ["count": 50])
        guard let keys = result.keys else { throw ForwardSecretError.invalidBundle }
        let expiry = Date().addingTimeInterval(6 * 86_400)
        let expiryString = ISO8601DateFormatter().string(from: expiry)
        let signedKeys = try keys.sorted(by: { $0.key < $1.key }).map { entry in
            OlmPrekey(
                id: entry.key, key: entry.value, expiresAt: expiryString,
                signatureBase64: try local.signingPrivateKey.signature(
                    for: OlmCommitment.data(["PrivateRoom/OlmPrekey/v1", local.id, next.identity, entry.key, entry.value, expiryString])
                ).base64EncodedString()
            )
        }
        next.sequence += 1
        next.engine = result.state
        next.pendingBatch = OlmPrekeyBatch(
            identity: next.identity,
            identitySignatureBase64: try local.signingPrivateKey.signature(
                for: OlmCommitment.data(["PrivateRoom/OlmIdentity/v1", local.id, next.identity])
            ).base64EncodedString(),
            sequence: next.sequence, keys: signedKeys
        )
        for value in keys.values { next.keyExpiry[value] = expiry }
        try commit(next)
        return next.pendingBatch
    }

    func publicationAccepted(_ batch: OlmPrekeyBatch) throws {
        var next = try snapshot()
        guard next.pendingBatch?.sequence == batch.sequence else { throw ForwardSecretError.invalidBundle }
        next.engine = try OlmBridge.execute("published", state: next.engine).state
        next.lastPublication = Date()
        next.pendingBatch = nil
        try commit(next)
    }

    func needsSession(peerID: String) throws -> Bool {
        try snapshot().peers[peerID]?.sessionIDs.isEmpty ?? true
    }

    func claimID(peerID: String) throws -> UUID {
        var next = try snapshot()
        if let existing = next.claims[peerID] { return existing }
        guard next.claims.count < Self.maximumPendingClaims else {
            throw ForwardSecretError.capacity(.pendingClaims)
        }
        let id = UUID()
        next.claims[peerID] = id
        try commit(next)
        return id
    }

    func acceptClaim(_ claim: OlmPrekeyClaim, peer: TrustedPeer) throws {
        var next = try snapshot()
        let signing = try verifiedSigningKey(for: peer)
        guard claim.requester == local.id, claim.recipientID == peer.id,
              next.claims[peer.id] == claim.claimID,
              let signature = Data(base64Encoded: claim.identitySignatureBase64),
              let keySignature = Data(base64Encoded: claim.prekey.signatureBase64),
              let expiry = ISO8601DateFormatter().date(from: claim.prekey.expiresAt),
              expiry > Date(), expiry.timeIntervalSinceNow <= 7 * 86_400 else {
            throw ForwardSecretError.invalidBundle
        }
        guard signing.isValidSignature(signature, for: OlmCommitment.data(["PrivateRoom/OlmIdentity/v1", peer.id, claim.identity])),
              signing.isValidSignature(keySignature, for: OlmCommitment.data(["PrivateRoom/OlmPrekey/v1", peer.id, claim.identity, claim.prekey.id, claim.prekey.key, claim.prekey.expiresAt])) else {
            throw ForwardSecretError.invalidBundle
        }
        if let previous = next.peers[peer.id], previous.identity != claim.identity {
            throw ForwardSecretError.identityChanged
        }
        // Preserve a crossing inbound session while this claim was in flight.
        let result = try OlmBridge.execute("outbound", state: next.engine, parameters: [
            "peer": peer.id, "identity": claim.identity, "one_time_key": claim.prekey.key
        ])
        guard let id = result.sessionID else { throw ForwardSecretError.invalidBundle }
        var connection = next.peers[peer.id] ?? Connection(identity: claim.identity, sessionIDs: [])
        connection.sessionIDs = Array(Set(connection.sessionIDs + [id])).sorted()
        next.peers[peer.id] = connection
        next.engine = result.state
        next.claims.removeValue(forKey: peer.id)
        try commit(next)
    }

    func makePacket(payload: TransportMessagePayload, recipientID: String, packetID: UUID) throws -> OutboundTransportPacket {
        var next = try snapshot()
        try clean(&next)
        guard payload.version == 3, payload.senderID == local.id, payload.recipientID == recipientID else {
            throw PrivateChatError.invalidInboundPacket
        }
        let id = packetID.uuidString.lowercased()
        let payloadData = try encoder.encode(payload)
        let semanticDigest = try payloadDigest(payload, encoded: payloadData)
        if let previous = next.outbound[id] {
            guard previous.packet.recipientID == recipientID, previous.digest == semanticDigest else {
                throw PrivateChatError.invalidInboundPacket
            }
            return previous.packet
        }
        if payload.kind == .deliveryReceipt {
            guard payload.deliveredMessageID == payload.messageID,
                  next.inbound.values.contains(where: {
                      $0.receiptReference == ReceiptReference(messageID: payload.messageID, peerID: recipientID)
                  }) else {
                throw ForwardSecretError.receiptNotPending
            }
        }
        guard let connection = next.peers[recipientID], let sessionID = connection.sessionIDs.first else {
            throw ForwardSecretError.unavailable
        }
        let createdAt = Date(timeIntervalSince1970: floor(payload.createdAt.timeIntervalSince1970))
        let expiresAt = createdAt.addingTimeInterval(86_400)
        guard expiresAt > Date() else {
            throw PrivateChatError.relayHTTPError(statusCode: 410, message: "packet_expired")
        }
        guard payloadData.count < Self.maximumPayloadBytes else {
            throw PrivateChatError.attachmentTooLarge(maximumBytes: ConversationService.maximumAttachmentBytes)
        }
        try checkOutboundCapacity(next, kind: payload.kind, addingBytes: 0)
        let result = try OlmBridge.execute("encrypt", state: next.engine, parameters: [
            "peer": recipientID, "identity": connection.identity, "session_id": sessionID,
            "plaintext": String(decoding: payloadData, as: UTF8.self)
        ])
        guard let message = result.message else { throw ForwardSecretError.invalidBundle }
        let wire = try encoder.encode(OlmWireEnvelope(version: 1, identity: next.identity, sessionID: sessionID, message: message))
        guard wire.count <= RelayWireCoding.maximumSealedPayloadBytes else {
            throw PrivateChatError.attachmentTooLarge(maximumBytes: ConversationService.maximumAttachmentBytes)
        }
        let sealed = wire.base64EncodedString()
        try checkOutboundCapacity(next, kind: payload.kind, addingBytes: sealed.utf8.count)
        let unsigned = OutboundTransportPacket(
            protocolVersion: 4, id: packetID, senderID: local.id, recipientID: recipientID,
            sealedPayloadBase64: sealed, signatureBase64: "pending", createdAt: createdAt, expiresAt: expiresAt
        )
        let packet = OutboundTransportPacket(
            protocolVersion: 4, id: packetID, senderID: local.id, recipientID: recipientID,
            sealedPayloadBase64: sealed,
            signatureBase64: try local.signingPrivateKey.signature(for: unsigned.authenticatedData).base64EncodedString(),
            createdAt: createdAt, expiresAt: expiresAt
        )
        guard try encoder.encode(packet).count <= RelayWireCoding.maximumHTTPBodyBytes else {
            throw PrivateChatError.attachmentTooLarge(maximumBytes: ConversationService.maximumAttachmentBytes)
        }
        next.engine = result.state
        next.outbound[id] = Sent(packet: packet, digest: semanticDigest, messageID: payload.messageID, kind: payload.kind)
        try commit(next)
        return packet
    }

    private func checkOutboundCapacity(_ next: State, kind: TransportPayloadKind, addingBytes: Int) throws {
        let isReceipt = kind == .deliveryReceipt
        let budget = next.outbound.values.reduce(into: (count: 0, bytes: 0)) { total, sent in
            guard (sent.kind == .deliveryReceipt) == isReceipt else { return }
            total.count += 1
            total.bytes += sent.packet.sealedPayloadBase64.utf8.count
        }
        let maximumCount = isReceipt ? Self.maximumPendingReceiptPackets : Self.maximumPendingUserPackets
        let maximumBytes = isReceipt ? Self.maximumReceiptPacketBytes : Self.maximumUserPacketBytes
        guard budget.count < maximumCount, budget.bytes + addingBytes <= maximumBytes else {
            throw ForwardSecretError.capacity(isReceipt ? .receiptOutbox : .messageOutbox)
        }
    }

    private func payloadDigest(_ payload: TransportMessagePayload, encoded: Data) throws -> String {
        guard payload.kind == .deliveryReceipt else { return Self.digest(encoded) }
        // Receipt retries get a fresh UI clock. Ignore only that clock, bind all
        // semantic fields, and retain the first exact ciphertext and signature.
        // Preserve the version-1 digest format for receipts created before this
        // upgrade, including Foundation's JSON escaping and canonical ordering.
        guard var fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw PrivateChatError.invalidInboundPacket
        }
        fields.removeValue(forKey: "createdAt")
        return Self.digest(try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]))
    }

    /// Authentication remains mandatory even when serving a crash-recovery journal.
    func receive(_ packet: OutboundTransportPacket, peer: TrustedPeer) throws -> Data {
        let signing = try verifiedSigningKey(for: peer)
        guard packet.protocolVersion == 4, packet.recipientID == local.id, packet.senderID == peer.id,
              let signature = Data(base64Encoded: packet.signatureBase64),
              signing.isValidSignature(signature, for: packet.authenticatedData) else {
            throw PrivateChatError.invalidSignature
        }
        var next = try snapshot()
        try clean(&next)
        let id = packet.id.uuidString.lowercased()
        let digest = Self.digest(packet.authenticatedData)
        if let previous = next.inbound[id] {
            guard previous.digest == digest else { throw PrivateChatError.invalidInboundPacket }
            return previous.plaintext
        }
        guard next.inbound.count < Self.maximumPendingInboundPackets else {
            throw ForwardSecretError.capacity(.inboundJournal)
        }
        guard let data = Data(base64Encoded: packet.sealedPayloadBase64),
              data.count <= RelayWireCoding.maximumSealedPayloadBytes else {
            throw PrivateChatError.invalidInboundPacket
        }
        let wire = try decoder.decode(OlmWireEnvelope.self, from: data)
        guard wire.version == 1, [0, 1].contains(wire.message.type) else { throw PrivateChatError.invalidInboundPacket }
        if let previous = next.peers[packet.senderID], previous.identity != wire.identity {
            throw ForwardSecretError.identityChanged
        }
        let result = try OlmBridge.execute("decrypt", state: next.engine, parameters: [
            "peer": packet.senderID, "identity": wire.identity, "session_id": wire.sessionID,
            "message": ["type": wire.message.type, "body": wire.message.body]
        ])
        guard let plaintext = result.plaintext else { throw PrivateChatError.invalidInboundPacket }
        let bytes = Data(plaintext.utf8)
        let journalBytes = next.inbound.values.reduce(0) { $0 + $1.plaintext.count }
        guard journalBytes + bytes.count <= Self.maximumInboundPlaintextBytes else {
            throw ForwardSecretError.capacity(.inboundJournal)
        }
        let payload = try decoder.decode(TransportMessagePayload.self, from: bytes)
        guard payload.version == 3, payload.senderID == packet.senderID, payload.recipientID == local.id,
              DateCoding.string(from: payload.createdAt) == DateCoding.string(from: packet.createdAt) else {
            throw PrivateChatError.invalidInboundPacket
        }
        var connection = next.peers[packet.senderID] ?? Connection(identity: wire.identity, sessionIDs: [])
        connection.sessionIDs = Array(Set(connection.sessionIDs + [wire.sessionID])).sorted()
        next.engine = result.state
        next.peers[packet.senderID] = connection
        next.inbound[id] = Received(
            digest: digest, plaintext: bytes, expiresAt: packet.expiresAt, senderID: packet.senderID,
            messageID: payload.messageID, kind: payload.kind, acknowledgementRequestedAt: nil
        )
        try commit(next)
        return bytes
    }

    /// Call after durable payload processing and acceptance of any required
    /// receipt, before requesting relay deletion. The intent survives a lost
    /// DELETE response, process termination and locking while awaiting the relay.
    func prepareAcknowledgement(packetID: UUID) throws {
        var next = try snapshot()
        let id = packetID.uuidString.lowercased()
        guard var received = next.inbound[id] else { throw PrivateChatError.invalidInboundPacket }
        guard received.acknowledgementRequestedAt == nil else { return }
        received.acknowledgementRequestedAt = Date()
        next.inbound[id] = received
        try commit(next)
    }

    /// Resume these DELETE operations independently of inbox delivery: a relay
    /// may already have removed the packet before the previous session ended.
    /// Existing journal count, byte and expiry limits also bound this queue.
    func pendingAcknowledgementIDs() throws -> [UUID] {
        let current = try snapshot()
        let now = Date()
        return try current.inbound
            .filter { $0.value.acknowledgementRequestedAt != nil && $0.value.expiresAt > now }
            .keys.sorted()
            .map { id in
                guard let packetID = UUID(uuidString: id) else { throw ForwardSecretError.persistence }
                return packetID
            }
    }

    /// Call only after relay deletion succeeds. Keep a receipt while any chunk
    /// of its original message still has an active recovery journal.
    func acknowledged(packetID: UUID) throws {
        var next = try snapshot()
        guard let received = next.inbound.removeValue(forKey: packetID.uuidString.lowercased()) else { return }
        if let reference = received.receiptReference,
           !next.inbound.values.contains(where: { $0.receiptReference == reference }) {
            next.outbound = next.outbound.filter { _, sent in
                sent.kind != .deliveryReceipt || sent.messageID != reference.messageID || sent.packet.recipientID != reference.peerID
            }
        }
        try commit(next)
    }

    /// Blocking preserves identity pins and ratchets. It revokes pending inbox
    /// plaintext and claims, without silently establishing a fresh session.
    func discardPendingInbound(peerID: String) throws {
        var next = try snapshot()
        let originalCount = next.inbound.count
        next.inbound = next.inbound.filter { $0.value.senderID != peerID }
        let claim = next.claims.removeValue(forKey: peerID)
        let cleaned = try clean(&next)
        if originalCount != next.inbound.count || claim != nil || cleaned { try commit(next) }
    }

    /// Call after deletion/tombstone persistence and send-task cancellation.
    /// Receipt journals remain until their original relay ACK can finish.
    func discardPendingMessage(messageID: UUID, peerID: String) throws {
        var next = try snapshot()
        let previousCount = next.outbound.count
        next.outbound = next.outbound.filter { _, sent in
            sent.kind == .deliveryReceipt || sent.messageID != messageID || sent.packet.recipientID != peerID
        }
        if previousCount != next.outbound.count { try commit(next) }
    }

    /// Explicit contact deletion is the only ordinary path that forgets a peer
    /// pin. Re-adding requires normal SC3 verification. Local identity and
    /// consumed prekeys remain unchanged.
    func discardPeer(peerID: String) throws {
        var next = try snapshot()
        let result = try OlmBridge.execute("forget_peer", state: next.engine, parameters: ["peer": peerID])
        next.engine = result.state
        next.peers.removeValue(forKey: peerID)
        next.claims.removeValue(forKey: peerID)
        next.inbound = next.inbound.filter { $0.value.senderID != peerID }
        next.outbound = next.outbound.filter { $0.value.packet.recipientID != peerID }
        try commit(next)
    }

    /// Reserved for an explicit new trust ceremony, never an identity-change
    /// error handler. Existing long-lived verification is insufficient.
    func resetSessionForReverifiedPeer(_ peer: TrustedPeer) throws {
        _ = try verifiedSigningKey(for: peer)
        guard let verifiedAt = peer.lastVerifiedAt,
              verifiedAt.timeIntervalSinceNow <= 0,
              verifiedAt.timeIntervalSinceNow >= -300 else {
            throw ForwardSecretError.reverificationRequired
        }
        try discardPeer(peerID: peer.id)
    }

    func delivered(messageID: UUID, peerID: String) throws {
        var next = try snapshot()
        let previousCount = next.outbound.count
        next.outbound = next.outbound.filter { _, sent in
            sent.messageID != messageID || sent.packet.recipientID != peerID || sent.kind == .deliveryReceipt
        }
        if next.outbound.count != previousCount { try commit(next) }
    }

    private func verifiedSigningKey(for peer: TrustedPeer) throws -> Curve25519.Signing.PublicKey {
        guard peer.trustState == .verified,
              let publicData = Data(base64Encoded: peer.signingPublicKeyBase64), publicData.count == 32,
              let agreement = Data(base64Encoded: peer.keyAgreementPublicKeyBase64), agreement.count == 32,
              RequestSigner.sha256Hex(publicData) == peer.id,
              peer.safetyNumber == SafetyNumberV3.make(
                  localSigningPublicKeyData: local.signingPublicKeyData,
                  localKeyAgreementPublicKeyData: local.keyAgreementPublicKeyData,
                  remoteSigningPublicKeyData: publicData, remoteKeyAgreementPublicKeyData: agreement
              ) else {
            throw PrivateChatError.invalidSignature
        }
        return try Curve25519.Signing.PublicKey(rawRepresentation: publicData)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
