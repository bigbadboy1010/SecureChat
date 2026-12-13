import Combine
import CryptoKit
import Foundation

enum TransportPayloadKind: String, Codable, Equatable {
    case message
    case deliveryReceipt
    case attachmentChunk
}

struct TransportMessagePayload: Codable, Equatable {
    let version: Int
    let kind: TransportPayloadKind
    let messageID: UUID
    let conversationID: UUID?
    let senderID: String
    let recipientID: String
    let body: String?
    let createdAt: Date
    let deliveredMessageID: UUID?
    let attachment: ChatAttachment?
    let attachmentSHA256: String?
    let chunkIndex: Int?
    let totalChunks: Int?
    let chunkDataBase64: String?

    init(
        version: Int,
        kind: TransportPayloadKind,
        messageID: UUID,
        conversationID: UUID?,
        senderID: String,
        recipientID: String,
        body: String?,
        createdAt: Date,
        deliveredMessageID: UUID?,
        attachment: ChatAttachment? = nil,
        attachmentSHA256: String? = nil,
        chunkIndex: Int? = nil,
        totalChunks: Int? = nil,
        chunkDataBase64: String? = nil
    ) {
        self.version = version
        self.kind = kind
        self.messageID = messageID
        self.conversationID = conversationID
        self.senderID = senderID
        self.recipientID = recipientID
        self.body = body
        self.createdAt = createdAt
        self.deliveredMessageID = deliveredMessageID
        self.attachment = attachment
        self.attachmentSHA256 = attachmentSHA256
        self.chunkIndex = chunkIndex
        self.totalChunks = totalChunks
        self.chunkDataBase64 = chunkDataBase64
    }
}

/// Produces stable relay packet identifiers for attachment chunks.
///
/// Retrying an attachment must reuse the same packet IDs. Otherwise every
/// attempt consumes another set of recipient-queue slots even though the
/// encrypted attachment message itself has not changed.
enum AttachmentPacketIdentifier {
    nonisolated static func make(
        messageID: UUID,
        chunkIndex: Int,
        recipientID: String
    ) -> UUID {
        let input = "securechat/attachment-packet/v1/\(messageID.uuidString.lowercased())/\(chunkIndex)/\(recipientID)"
        var bytes = Array(SHA256.hash(data: Data(input.utf8)).prefix(16))

        // Keep the identifier compatible with relay validators that accept
        // version-4 UUIDs while deriving its payload deterministically.
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80

        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

enum StableRelayPacketIdentifier {
    static func make(messageID: UUID, recipientID: String, kind: TransportPayloadKind) -> UUID {
        let input = "PrivateRoom/stable-relay/\(kind.rawValue)/v1/\(messageID.uuidString.lowercased())/\(recipientID)"
        var b = Array(SHA256.hash(data: Data(input.utf8)).prefix(16))
        b[6] = (b[6] & 0x0f) | 0x40
        b[8] = (b[8] & 0x3f) | 0x80
        return UUID(uuid: (b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
    }
}

private struct OutboundMessageContext {
    let conversationID: UUID
    let peerID: String?
    let message: ChatMessage
}

private struct DeliveryReceiptContext {
    let originalMessageID: UUID
    let originalConversationID: UUID?
    let originalSenderID: String
}

private struct InboundPacketProcessResult {
    let didProcessMessage: Bool
    let isDuplicate: Bool
    let deliveryReceiptContext: DeliveryReceiptContext?
}

@MainActor
final class ConversationService: ObservableObject {
    // New network traffic exclusively uses vodozemac Olm (protocol 4).
    static let maximumAttachmentBytes = 8 * 1_048_576
    static let maximumMessageBodyBytes = 16_384
    private static let attachmentChunkBytes = 64 * 1_024
    private static let relayBulkRequestIntervalSeconds: TimeInterval = 0.65
    @Published private(set) var conversations: [StoredConversation]
    @Published private(set) var trustedPeers: [TrustedPeer]
    @Published private(set) var securityState: AppSecurityState
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var isRelaySyncRunning: Bool
    @Published private(set) var lastRelaySyncSummary: RelayInboxSyncSummary?
    @Published private(set) var isRelayHealthCheckRunning: Bool
    @Published private(set) var lastRelayHealthMessage: String?
    @Published private(set) var lastTransportDiagnosticMessage: String?
    @Published private(set) var isOutboxRetryRunning: Bool
    @Published private(set) var lastOutboxRetrySummary: OutboxRetrySummary?
    @Published private(set) var isRelayAutoPollingActive: Bool
    @Published private(set) var isRelayStatsRunning: Bool
    @Published private(set) var lastRelayStatsSnapshot: RelayStatsSnapshot?
    @Published private(set) var isRelayPurgeRunning: Bool
    @Published private(set) var lastRelayPurgeSummary: RelayPurgeSummary?
    @Published private(set) var isLocalRetentionPurgeRunning: Bool
    @Published private(set) var lastLocalRetentionSummary: LocalRetentionSummary?
    @Published private(set) var relayConnectivityStatus: RelayConnectivityStatus
    @Published private(set) var runtimeSecuritySnapshot: RuntimeSecuritySnapshot
    @Published private(set) var securityAISnapshot: SecurityAISnapshot
    @Published private(set) var localIdentity: LocalIdentity
    @Published private(set) var criticalSessionFailure: String?
    @Published private(set) var lastImportedPeerID: String?

    // Standalone service fixtures retain their established behavior.
    // The production AppContainer closes this gate immediately at init,
    // and opens it only after device-owner authentication succeeds.
    private var userSessionAuthorized = true
    private var userSessionGeneration = UUID()
    private var relayInboxCursor: String?
    private var consentSyncTask: Task<Void, Error>?
    private var consentSyncID: UUID?
    private var synchronizedConsent: [String]?
    private var consentRelayURL: String?
    private var consentRefreshAt = Date.distantPast
    private var lastConsentUpdate = Date.distantPast
    private var isSensitiveStateLoaded = false
    private var deletionTombstones: [String: MessageDeletionTombstone] = [:]
    private var pendingDraftDeletions: Set<UUID> = []
    private var discardedLegacyDraftIDs: Set<UUID> = []
    private var pendingMessageCryptoDeletions: Set<MessageCryptoDeletion> = []
    private var pendingPeerCryptoDeletions: Set<String> = []
    private var pendingAttachmentDeletions: Set<UUID> = []
    private var draftRevisions: [UUID: UUID] = [:]
    private struct StagedDraft {
        let value: String
        let revision: UUID
    }
    private var stagedDrafts: [UUID: StagedDraft] = [:]
    private var draftFlushTask: Task<Void, Never>?

    private struct OutboundJob {
        let identifier: UUID
        let sessionID: UUID
        let task: Task<Void, Never>
    }
    private var outboundJobs: [UUID: OutboundJob] = [:]

    var currentUserSessionID: UUID? {
        userSessionAuthorized && criticalSessionFailure == nil ? userSessionGeneration : nil
    }

    func isCurrentUserSession(_ identifier: UUID?) -> Bool {
        identifier != nil && identifier == currentUserSessionID && !Task.isCancelled
    }

    @discardableResult
    func beginUserSession() -> Bool {
        guard !Task.isCancelled, !forwardSecrets.blocked else { return false }
        if currentUserSessionID != nil { return true }
        if criticalSessionFailure != nil {
            do {
                // Repair an interrupted security transaction from the
                // retained, fail-closed in-memory state before reopening.
                try peerTrustStore.savePeers(trustedPeers)
                try messageStore.saveSnapshot(messageSnapshot())
                guard flushPendingDrafts() else { return false }
                guard completePendingCryptoDeletions() else { return false }
                completePendingDraftDeletions()
                completePendingAttachmentDeletions()
                criticalSessionFailure = nil
            } catch {
                lastErrorMessage = "Sicherheitszustand konnte nicht dauerhaft gespeichert werden. " + error.localizedDescription
                return false
            }
        }
        userSessionGeneration = UUID()
        userSessionAuthorized = true
        guard resetInterruptedOutgoingMessages() else {
            failClosedForUndurableSecurityState()
            return false
        }
        return true
    }

    func endUserSession() {
        draftFlushTask?.cancel()
        draftFlushTask = nil
        if !flushPendingDrafts(), criticalSessionFailure == nil {
            criticalSessionFailure = "Der letzte Entwurf konnte nicht sicher gespeichert werden. Bitte erneut entsperren."
        }
        for job in outboundJobs.values { job.task.cancel() }
        outboundJobs.removeAll()
        forwardSecretPreparationTask?.cancel()
        forwardSecretPreparationTask = nil
        forwardSecretPreparationID = nil
        consentSyncTask?.cancel()
        consentSyncTask = nil
        consentSyncID = nil
        synchronizedConsent = nil
        relayInboxCursor = nil
        nextRelayBulkRequestAt = .distantPast
        userSessionAuthorized = false
        userSessionGeneration = UUID()
        stopRelayAutoSyncLoop()
        visibleChatObservers.removeAll()
        isRelaySyncRunning = false
        isOutboxRetryRunning = false
        isRelayStatsRunning = false
        isRelayPurgeRunning = false
        isRelayHealthCheckRunning = false
        if isSensitiveStateLoaded, !resetInterruptedOutgoingMessages() {
            if criticalSessionFailure == nil {
                criticalSessionFailure = "Der unterbrochene Versand konnte nicht dauerhaft gespeichert werden. Bitte erneut entsperren."
            }
        }
    }

    /// Settings are the only persisted application data needed before device
    /// authentication. Message history and Olm state are loaded after unlock.
    @discardableResult
    func loadSecurityConfiguration() -> Bool {
        do {
            securityState = try settingsStore.load()
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func prepareUserSession() -> Bool {
        if !isSensitiveStateLoaded, !load() { return false }
        return beginUserSession()
    }

    func suspendSensitiveState() {
        endUserSession()
        // Preserve the exact dirty state needed for an interrupted security
        // transaction. A locked UI cannot use it, and reload must not erase it.
        guard criticalSessionFailure == nil, !forwardSecrets.blocked else { return }
        forwardSecrets.unload()
        conversations = []
        trustedPeers = []
        deletionTombstones = [:]
        pendingDraftDeletions = []
        discardedLegacyDraftIDs = []
        pendingMessageCryptoDeletions = []
        pendingPeerCryptoDeletions = []
        pendingAttachmentDeletions = []
        draftRevisions = [:]
        stagedDrafts = [:]
        lastImportedPeerID = nil
        isSensitiveStateLoaded = false
    }

    private enum SessionAccessError: LocalizedError {
        case locked
        var errorDescription: String? { "PrivateRoom ist gesperrt. Bitte erneut entsperren." }
    }

    private func authorizeUserAction() -> Bool {
        guard currentUserSessionID != nil, !Task.isCancelled else {
            lastErrorMessage = criticalSessionFailure ?? SessionAccessError.locked.localizedDescription
            return false
        }
        return true
    }

    private func requireUserSession() throws -> UUID {
        guard let sessionID = currentUserSessionID, !Task.isCancelled else { throw SessionAccessError.locked }
        return sessionID
    }

    private func ensureUserSession(_ sessionID: UUID) throws {
        guard isCurrentUserSession(sessionID) else { throw SessionAccessError.locked }
    }

    private func failClosedForUndurableSecurityState() {
        if criticalSessionFailure == nil {
            criticalSessionFailure = "Eine Sicherheitsänderung konnte nicht dauerhaft gespeichert werden. Bitte erneut entsperren, um sie sicher zu speichern."
        }
        lastErrorMessage = criticalSessionFailure
        endUserSession()
    }

    private let forwardSecrets: ForwardSecretService
    private var forwardSecretPreparationTask: Task<Void, Error>?
    private var forwardSecretPreparationID: UUID?
    private let messageStore: MessageStoring
    private let draftStore: DraftStoring
    private let peerTrustStore: PeerTrustStoring
    private let settingsStore: SecuritySettingsStoring
    private let relayPacketLedgerStore: RelayPacketLedgerStoring
    private let identityManager: IdentityManaging
    private let crypto: CryptoServicing
    private let transportCoordinator: TransportCoordinating
    private let attachmentStore: AttachmentStoring
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var relayPacketLedger: RelayPacketLedger
    private var relayAutoSyncTask: Task<Void, Never>?
    private var relayAutoSyncGeneration = UUID()
    private var relayAutoSyncDelay: Task<Void, Never>?
    private var visibleChatObservers: Set<UUID> = []
    private var nextRelayBulkRequestAt = Date.distantPast

    init(
        localIdentity: LocalIdentity,
        messageStore: MessageStoring,
        draftStore: DraftStoring,
        peerTrustStore: PeerTrustStoring,
        settingsStore: SecuritySettingsStoring,
        relayPacketLedgerStore: RelayPacketLedgerStoring,
        identityManager: IdentityManaging,
        crypto: CryptoServicing,
        transportCoordinator: TransportCoordinating,
        attachmentStore: AttachmentStoring? = nil,
        forwardSecretStore: ForwardSecretStoring
    ) {
        self.forwardSecrets = ForwardSecretService(store: forwardSecretStore, local: localIdentity)
        self.localIdentity = localIdentity
        self.messageStore = messageStore
        self.draftStore = draftStore
        self.peerTrustStore = peerTrustStore
        self.settingsStore = settingsStore
        self.relayPacketLedgerStore = relayPacketLedgerStore
        self.identityManager = identityManager
        self.crypto = crypto
        self.transportCoordinator = transportCoordinator
        self.attachmentStore = attachmentStore ?? InMemoryAttachmentStore()
        self.encoder = RelayWireCoding.makeEncoder()
        self.decoder = DateCoding.makeDecoder()
        self.relayPacketLedger = .empty
        self.conversations = []
        self.trustedPeers = []
        self.securityState = .secureDefault
        self.lastRelaySyncSummary = nil
        self.isRelaySyncRunning = false
        self.isRelayHealthCheckRunning = false
        self.lastRelayHealthMessage = nil
        self.lastTransportDiagnosticMessage = nil
        self.isOutboxRetryRunning = false
        self.lastOutboxRetrySummary = nil
        self.isRelayAutoPollingActive = false
        self.isRelayStatsRunning = false
        self.lastRelayStatsSnapshot = nil
        self.isRelayPurgeRunning = false
        self.lastRelayPurgeSummary = nil
        self.isLocalRetentionPurgeRunning = false
        self.lastLocalRetentionSummary = nil
        self.relayConnectivityStatus = .healthy
        self.runtimeSecuritySnapshot = RuntimeSecurityEvaluator.assess()
        self.securityAISnapshot = .empty
    }

    @discardableResult
    func load() -> Bool {
        do {
            try forwardSecrets.load()
            let snapshot = try messageStore.loadSnapshot()
            conversations = snapshot.conversations.sorted { $0.conversation.updatedAt > $1.conversation.updatedAt }
            deletionTombstones = Dictionary(snapshot.deletionTombstones.filter { $0.expiresAt > Date() }.map { ($0.key, $0) }, uniquingKeysWith: { first, second in
                first.expiresAt > second.expiresAt ? first : second
            })
            pendingDraftDeletions = snapshot.pendingDraftDeletions
            discardedLegacyDraftIDs = snapshot.discardedLegacyDraftIDs
            pendingMessageCryptoDeletions = snapshot.pendingMessageCryptoDeletions
            pendingPeerCryptoDeletions = snapshot.pendingPeerCryptoDeletions
            pendingAttachmentDeletions = snapshot.pendingAttachmentDeletions
            draftRevisions = Dictionary(conversations.map { ($0.id, UUID()) }, uniquingKeysWith: { first, _ in first })
            guard resetInterruptedOutgoingMessages() else { return false }
            trustedPeers = try peerTrustStore.loadPeers()
            try migratePeerSafetyNumbersIfNeeded()
            securityState = try settingsStore.load()
            relayPacketLedger = try relayPacketLedgerStore.load()
            refreshRuntimeSecurityAssessment()
            refreshSecurityAIAssessment()
            lastRelayHealthMessage = nil
            lastTransportDiagnosticMessage = transportDiagnosticSummary()
            lastErrorMessage = nil
            isSensitiveStateLoaded = true
            guard completePendingCryptoDeletions() else { return false }
            completePendingDraftDeletions()
            completePendingAttachmentDeletions()
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    /// Sprint 27 (2026-06-24): peer-enrollment hook.
    ///
    /// After device unlock, prove possession of this device's signing key.
    /// Only approved beta devices can enroll on the hosted relay. Existing
    /// identities remain immutable; a failure is visible and can be retried
    /// explicitly without replacing keys or silently changing trust.
    @discardableResult
    func enrollLocalPeerIfNeeded() async -> Bool {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return false }
        guard securityState.transportMode == .relayAllowed,
              securityState.relayConfiguration.isEnabled,
              securityState.relayConfiguration.isReadyForNetworkRequests else {
            return false
        }
        do {
            let response = try await transportCoordinator.enrollLocalPeer(
                localIdentity,
                relayConfiguration: securityState.relayConfiguration
            )
            try ensureUserSession(sessionID)
            guard response.peerID == localIdentity.id else { throw PrivateChatError.relayInvalidResponse }
            try await synchronizeRecipientConsent(sessionID: sessionID)
            try ensureUserSession(sessionID)
            try await prepareForwardSecrecy(peerID: nil, sessionID: sessionID, checkAvailability: true)
            lastRelayHealthMessage = "PrivateRoom ist verbunden."
            lastErrorMessage = nil
            return true
        } catch {
            guard isCurrentUserSession(sessionID) else { return false }
            if case PrivateChatError.relayHTTPError(let status, let code) = error,
               status == 403, code == "beta_admission_required" {
                lastRelayHealthMessage = "Dieses Gerät ist für die geschlossene Beta noch nicht freigegeben."
                lastErrorMessage = "Der Betreiber muss zuerst deine Geräte-ID für die Beta zulassen. Es ist kein gemeinsamer Zugangscode nötig."
            } else {
                lastRelayHealthMessage = "PrivateRoom konnte die Geräteidentität nicht anmelden."
                lastErrorMessage = error.localizedDescription
            }
            return false
        }
    }

    func clearError() {
        lastErrorMessage = nil
    }

    @discardableResult
    func configureNeutralPush(enabled: Bool, token: String?) async -> Bool {
        guard authorizeUserAction(), let sessionID = currentUserSessionID,
              securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isReadyForNetworkRequests else { return false }
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        do {
            try await transportCoordinator.configureNeutralPush(enabled: enabled, token: token, environment: environment,
                relayConfiguration: securityState.relayConfiguration)
            try ensureUserSession(sessionID)
            return true
        } catch {
            guard isCurrentUserSession(sessionID) else { return false }
            lastErrorMessage = "Die Mitteilungseinstellung konnte am Relay noch nicht gespeichert werden."
            return false
        }
    }

    /// Only locally verified SC3 contacts may place packets in this inbox.
    /// Replacements are serialized; an older in-flight grant cannot undo a block.
    private func synchronizeRecipientConsent(sessionID: UUID) async throws {
        try ensureUserSession(sessionID)
        while let pending = consentSyncTask {
            try await pending.value
            try ensureUserSession(sessionID)
            await Task.yield()
        }
        let senders = verifiedPeers().map(\.id).sorted()
        if synchronizedConsent == senders && consentRelayURL == securityState.relayConfiguration.baseURLString && Date() < consentRefreshAt { return }
        guard senders.count <= 256 else { throw PrivateChatError.relayInvalidResponse }
        let updated = max(Date(), lastConsentUpdate.addingTimeInterval(0.002))
        lastConsentUpdate = updated
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let consent = RelayRecipientConsent(recipientID: localIdentity.id, senderIDs: senders,
            updatedAt: formatter.string(from: updated), expiresAt: formatter.string(from: updated.addingTimeInterval(6 * 86_400)))
        let identifier = UUID()
        let configuration = securityState.relayConfiguration
        let pending = Task { @MainActor in
            try self.ensureUserSession(sessionID)
            try await self.transportCoordinator.replaceRecipientConsent(consent, relayConfiguration: configuration)
        }
        consentSyncTask = pending
        consentSyncID = identifier
        defer {
            if consentSyncID == identifier { consentSyncTask = nil; consentSyncID = nil }
        }
        try await pending.value
        try ensureUserSession(sessionID)
        synchronizedConsent = senders
        consentRelayURL = configuration.baseURLString
        consentRefreshAt = Date().addingTimeInterval(3600)
        // Trust may have changed while the network request was in flight.
        if verifiedPeers().map(\.id).sorted() != senders || configuration.baseURLString != securityState.relayConfiguration.baseURLString {
            consentSyncTask = nil; consentSyncID = nil
            try await synchronizeRecipientConsent(sessionID: sessionID)
        }
    }

    private func requestRecipientConsentRefresh() {
        synchronizedConsent = nil
        guard let sessionID = currentUserSessionID,
              securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isReadyForNetworkRequests else { return }
        Task { @MainActor in
            do { try await synchronizeRecipientConsent(sessionID: sessionID) }
            catch {
                guard isCurrentUserSession(sessionID) else { return }
                lastErrorMessage = "Die Kontaktfreigabe am Relay ist noch nicht aktualisiert. Die lokale Blockierung gilt bereits. " + error.localizedDescription
            }
        }
    }

    func reportError(_ error: Error) {
        lastErrorMessage = error.localizedDescription
    }

    func loadDraft(conversationID: UUID, legacyUserDefaultsValue: String?, onDurableLoad: () -> Void = {}) -> String {
        guard authorizeUserAction(), conversations.contains(where: { $0.id == conversationID }) else { return "" }
        if let staged = stagedDrafts[conversationID], staged.revision == draftRevisions[conversationID] {
            return staged.value
        }
        if pendingDraftDeletions.contains(conversationID) {
            completePendingDraftDeletions()
            guard !pendingDraftDeletions.contains(conversationID) else { return "" }
        }
        do {
            let legacyValue = discardedLegacyDraftIDs.contains(conversationID) ? nil : legacyUserDefaultsValue
            if let migratedDraft = try draftStore.migrateLegacyDraftIfNeeded(conversationID: conversationID, legacyValue: legacyValue) {
                onDurableLoad()
                return migratedDraft
            }
            let draft = try draftStore.loadDraft(conversationID: conversationID) ?? ""
            onDurableLoad()
            return draft
        } catch {
            lastErrorMessage = "Entwurf konnte nicht entschlüsselt geladen werden: \(error.localizedDescription)"
            return discardedLegacyDraftIDs.contains(conversationID) ? "" : (legacyUserDefaultsValue ?? "")
        }
    }

    func draftRevision(conversationID: UUID) -> UUID? {
        guard currentUserSessionID != nil, conversations.contains(where: { $0.id == conversationID }) else { return nil }
        if let revision = draftRevisions[conversationID] { return revision }
        let revision = UUID()
        draftRevisions[conversationID] = revision
        return revision
    }

    @discardableResult
    func saveDraft(_ draft: String, conversationID: UUID, expectedRevision: UUID) -> Bool {
        guard draftRevision(conversationID: conversationID) == expectedRevision else { return false }
        if let pending = stagedDrafts[conversationID], pending.revision == expectedRevision, pending.value != draft { return false }
        return saveDraft(draft, conversationID: conversationID)
    }

    @discardableResult
    func deleteDraft(conversationID: UUID, expectedRevision: UUID) -> Bool {
        guard draftRevision(conversationID: conversationID) == expectedRevision else { return false }
        if let pending = stagedDrafts[conversationID], pending.revision == expectedRevision,
           !pending.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        return deleteDraft(conversationID: conversationID)
    }

    @discardableResult
    func stageDraft(_ value: String, conversationID: UUID, expectedRevision: UUID) -> Bool {
        guard authorizeUserAction(), draftRevision(conversationID: conversationID) == expectedRevision,
              !pendingDraftDeletions.contains(conversationID) else { return false }
        stagedDrafts[conversationID] = StagedDraft(value: value, revision: expectedRevision)
        draftFlushTask?.cancel()
        draftFlushTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            _ = self.flushPendingDrafts()
        }
        return true
    }

    /// Also used while repairing a locked failed write. No network or new
    /// content can be accepted here; only the already staged revision is saved.
    @discardableResult
    func flushPendingDrafts() -> Bool {
        var allSaved = true
        for (conversationID, staged) in stagedDrafts {
            guard conversations.contains(where: { $0.id == conversationID }),
                  draftRevisions[conversationID] == staged.revision,
                  !pendingDraftDeletions.contains(conversationID) else {
                stagedDrafts.removeValue(forKey: conversationID)
                continue
            }
            do {
                if staged.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try draftStore.deleteDraft(conversationID: conversationID)
                } else {
                    try draftStore.saveDraft(staged.value, conversationID: conversationID)
                }
                stagedDrafts.removeValue(forKey: conversationID)
            } catch {
                allSaved = false
                lastErrorMessage = "Entwurf konnte nicht verschlüsselt gespeichert werden: \(error.localizedDescription)"
            }
        }
        return allSaved
    }

    @discardableResult
    func saveDraft(_ draft: String, conversationID: UUID) -> Bool {
        guard authorizeUserAction(), conversations.contains(where: { $0.id == conversationID }) else { return false }
        if pendingDraftDeletions.contains(conversationID) {
            completePendingDraftDeletions()
            guard !pendingDraftDeletions.contains(conversationID) else { return false }
        }
        do {
            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try draftStore.deleteDraft(conversationID: conversationID)
            } else {
                try draftStore.saveDraft(draft, conversationID: conversationID)
            }
            if stagedDrafts[conversationID]?.value == draft { stagedDrafts.removeValue(forKey: conversationID) }
            return true
        } catch {
            lastErrorMessage = "Entwurf konnte nicht verschlüsselt gespeichert werden: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func deleteDraft(conversationID: UUID) -> Bool {
        guard authorizeUserAction() else { return false }
        do {
            try draftStore.deleteDraft(conversationID: conversationID)
            stagedDrafts.removeValue(forKey: conversationID)
            return true
        } catch {
            lastErrorMessage = "Entwurf konnte nicht gelöscht werden: \(error.localizedDescription)"
            return false
        }
    }

    func startRelayAutoSyncLoop() {
        guard authorizeUserAction() else { return }
        guard relayAutoSyncTask == nil else {
            return
        }

        let generation = UUID()
        relayAutoSyncGeneration = generation
        relayAutoSyncTask = Task { [weak self] in
            await self?.runRelayAutoSyncLoop(generation: generation)
        }
    }

    func stopRelayAutoSyncLoop() {
        relayAutoSyncGeneration = UUID()
        relayAutoSyncTask?.cancel()
        relayAutoSyncTask = nil
        relayAutoSyncDelay?.cancel()
        relayAutoSyncDelay = nil
        isRelayAutoPollingActive = false
    }

    /// Tokens keep nested chat presentations from accidentally disabling each
    /// other's faster cadence. They contain no contact or message data.
    func beginObservingChat(conversationID: UUID) -> UUID? {
        guard currentUserSessionID != nil,
              conversations.contains(where: { $0.id == conversationID && $0.conversation.peerID != nil }) else { return nil }
        let token = UUID()
        visibleChatObservers.insert(token)
        // Wake an idle delay without cancelling an in-flight fetch or ACK.
        relayAutoSyncDelay?.cancel()
        return token
    }

    func endObservingChat(_ token: UUID?) {
        guard let token else { return }
        visibleChatObservers.remove(token)
    }

    var foregroundInboxIntervalSeconds: Int {
        visibleChatObservers.isEmpty
            ? max(5, min(securityState.relayConfiguration.autoPollingIntervalSeconds, 300))
            : 5
    }

    private func runRelayAutoSyncLoop(generation: UUID) async {
        guard authorizeUserAction(), isRelayAutoPollingActive == false, relayAutoSyncGeneration == generation else {
            return
        }

        isRelayAutoPollingActive = true
        defer {
            if relayAutoSyncGeneration == generation {
                isRelayAutoPollingActive = false
                relayAutoSyncTask = nil
            }
        }

        while Task.isCancelled == false && relayAutoSyncGeneration == generation && currentUserSessionID != nil {
            if securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isEnabled {
                if shouldBlockRelayDueToConfiguration(showUserFacingError: false, context: "Auto-Sync") == false, shouldPauseRelayRequests(showUserFacingError: false) == false {
                    await syncRelayInbox(showDisabledError: false)
                    guard !Task.isCancelled, relayAutoSyncGeneration == generation, currentUserSessionID != nil else { return }
                    if securityState.relayConfiguration.retryFailedMessagesAutomatically, shouldPauseRelayRequests(showUserFacingError: false) == false {
                        await retryPendingOutboundMessages(showEmptyResult: false)
                    }
                }
            }

            let baseInterval = foregroundInboxIntervalSeconds
            let sleepSeconds = relayConnectivityStatus.isPaused ? min(max(relayConnectivityStatus.remainingPauseSeconds, 5), 60) : baseInterval
            let delay = Task<Void, Never> {
                do { try await Task.sleep(for: .seconds(sleepSeconds)) }
                catch { /* Navigation or session end can wake the idle delay. */ }
            }
            relayAutoSyncDelay = delay
            await delay.value
            if relayAutoSyncGeneration == generation { relayAutoSyncDelay = nil }
        }
    }

    @discardableResult
    func createConversation(title: String, peerID: String?) -> UUID? {
        guard authorizeUserAction() else { return nil }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedTitle.isEmpty == false else {
            return nil
        }

        let conversation = Conversation(title: trimmedTitle, peerID: peerID)
        let previous = conversations
        conversations.insert(StoredConversation(conversation: conversation, messages: []), at: 0)
        guard persistConversations() else { conversations = previous; return nil }
        return conversation.id
    }

    @discardableResult
    func createSoloTestConversation() -> UUID? {
        guard authorizeUserAction() else { return nil }
        if let existing = conversations.first(where: { $0.conversation.title == "Solo-Test" && $0.conversation.peerID == nil }) {
            return existing.id
        }

        let conversation = Conversation(title: "Solo-Test", peerID: nil)
        let welcomeMessage = ChatMessage(
            conversationID: conversation.id,
            senderID: "privatechat.system",
            recipientID: localIdentity.id,
            body: "Dies ist ein lokaler Test-Chat. Nachrichten in diesem Chat bleiben auf diesem Gerät und werden nicht an den Relay gesendet.",
            status: .delivered,
            isIncoming: true,
            readAt: Date()
        )
        let hintMessage = ChatMessage(
            conversationID: conversation.id,
            senderID: localIdentity.id,
            recipientID: nil,
            body: "Solo-Test bereit. Du kannst hier den Composer, die verschlüsselte lokale Speicherung und die Chat-UI ohne zweiten Peer testen.",
            status: .delivered,
            isIncoming: false
        )
        let previous = conversations
        conversations.insert(StoredConversation(conversation: conversation, messages: [welcomeMessage, hintMessage]), at: 0)
        guard commitConversationMutation(previous: previous) else { return nil }
        lastTransportDiagnosticMessage = "Solo-Test-Chat lokal angelegt. Kein Relay-Transport erforderlich."
        return conversation.id
    }

    func deleteConversation(id: UUID) {
        guard authorizeUserAction(), let removedConversation = conversations.first(where: { $0.id == id }) else { return }
        let previous = messageSnapshot()
        recordDeletionIntents(for: removedConversation.messages)
        pendingDraftDeletions.insert(id)
        discardedLegacyDraftIDs.insert(id)
        conversations.removeAll { $0.id == id }
        guard commitDeletionMutation(previous: previous) else { return }
        cancelAndDiscardOutgoingMessages(removedConversation.messages)
        finishDraftReset(conversationID: id)
        completePendingAttachmentDeletions()
    }

    func toggleConversationPinned(id: UUID) {
        guard authorizeUserAction() else { return }
        guard let index = conversations.firstIndex(where: { $0.id == id }) else {
            return
        }
        conversations[index].conversation.isPinned.toggle()
        conversations[index].conversation.updatedAt = Date()
        sortConversations()
        persistConversations()
    }

    func toggleConversationArchived(id: UUID) {
        guard authorizeUserAction() else { return }
        guard let index = conversations.firstIndex(where: { $0.id == id }) else {
            return
        }
        conversations[index].conversation.isArchived.toggle()
        conversations[index].conversation.updatedAt = Date()
        sortConversations()
        persistConversations()
    }

    func toggleConversationMuted(id: UUID) {
        guard authorizeUserAction() else { return }
        guard let index = conversations.firstIndex(where: { $0.id == id }) else {
            return
        }
        conversations[index].conversation.isMuted.toggle()
        conversations[index].conversation.updatedAt = Date()
        sortConversations()
        persistConversations()
    }

    func clearConversationMessages(id: UUID) {
        guard authorizeUserAction(), let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        let previous = messageSnapshot()
        let removed = conversations[index].messages
        recordDeletionIntents(for: removed)
        pendingDraftDeletions.insert(id)
        discardedLegacyDraftIDs.insert(id)
        conversations[index].messages.removeAll()
        conversations[index].conversation.updatedAt = Date()
        sortConversations()
        guard commitDeletionMutation(previous: previous) else { return }
        cancelAndDiscardOutgoingMessages(removed)
        finishDraftReset(conversationID: id)
        completePendingAttachmentDeletions()
    }

    func markMessagesRead(ids: Set<UUID>, conversationID: UUID) {
        guard authorizeUserAction(), !ids.isEmpty,
              let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        let previous = conversations
        var changed = false
        let now = Date()
        for messageIndex in conversations[index].messages.indices {
            let message = conversations[index].messages[messageIndex]
            if ids.contains(message.id), message.isIncoming, message.readAt == nil {
                conversations[index].messages[messageIndex].readAt = now
                changed = true
            }
        }
        if changed { _ = commitConversationMutation(previous: previous) }
    }

    func markConversationRead(id: UUID) {
        guard authorizeUserAction() else { return }
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == id }) else {
            return
        }
        var didChange = false
        let now = Date()
        for messageIndex in conversations[conversationIndex].messages.indices {
            let message = conversations[conversationIndex].messages[messageIndex]
            if message.isIncoming, message.readAt == nil {
                conversations[conversationIndex].messages[messageIndex].readAt = now
                didChange = true
            }
        }
        if didChange {
            persistConversations()
        }
    }

    func markAllConversationsRead() {
        guard authorizeUserAction() else { return }
        var didChange = false
        let now = Date()
        for conversationIndex in conversations.indices {
            for messageIndex in conversations[conversationIndex].messages.indices {
                let message = conversations[conversationIndex].messages[messageIndex]
                if message.isIncoming, message.readAt == nil {
                    conversations[conversationIndex].messages[messageIndex].readAt = now
                    didChange = true
                }
            }
        }
        if didChange {
            persistConversations()
        }
    }

    func unreadCount(for conversationID: UUID) -> Int {
        conversations.first(where: { $0.id == conversationID })?.messages.filter { message in
            message.isIncoming && message.readAt == nil
        }.count ?? 0
    }

    func totalUnreadCount() -> Int {
        conversations.reduce(0) { partialResult, storedConversation in
            partialResult + unreadCount(for: storedConversation.id)
        }
    }

    func retryMessage(messageID: UUID, conversationID: UUID) async {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return }
        await startOutboundDelivery(messageID: messageID, conversationID: conversationID, sessionID: sessionID)?.value
    }

    func deleteMessage(messageID: UUID, conversationID: UUID) {
        guard authorizeUserAction(), let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        let previous = messageSnapshot()
        let removed = conversations[index].messages.filter { $0.id == messageID }
        guard !removed.isEmpty else { return }
        recordDeletionIntents(for: removed)
        conversations[index].messages.removeAll { $0.id == messageID }
        conversations[index].conversation.updatedAt = conversations[index].messages.last?.createdAt ?? Date()
        sortConversations()
        guard commitDeletionMutation(previous: previous) else { return }
        cancelAndDiscardOutgoingMessages(removed)
        completePendingAttachmentDeletions()
    }

    func toggleMessageStarred(messageID: UUID, conversationID: UUID) {
        guard authorizeUserAction() else { return }
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == conversationID }),
              let messageIndex = conversations[conversationIndex].messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        conversations[conversationIndex].messages[messageIndex].isStarred.toggle()
        persistConversations()
    }

    /// Returns after the encrypted local queue commit. Delivery belongs to the
    /// unlocked service session, independently of navigation and view tasks.
    @discardableResult
    func enqueueMessage(conversationID: UUID, body: String) -> Bool {
        queueMessage(conversationID: conversationID, body: body) != nil
    }

    @discardableResult
    func enqueueAttachment(
        conversationID: UUID, body: String, data: Data, kind: ChatAttachmentKind,
        fileName: String, mimeType: String
    ) -> Bool {
        queueAttachment(conversationID: conversationID, body: body, data: data,
                        kind: kind, fileName: fileName, mimeType: mimeType) != nil
    }

    /// Awaiting convenience for callers that need the current attempt to finish.
    /// Cancellation of the caller never owns or cancels the delivery job.
    @discardableResult
    func sendMessage(conversationID: UUID, body: String) async -> Bool {
        let sessionID = currentUserSessionID
        guard let messageID = queueMessage(conversationID: conversationID, body: body) else { return false }
        await outboundJobs[messageID]?.task.value
        return isCurrentUserSession(sessionID)
    }

    @discardableResult
    func sendAttachment(
        conversationID: UUID, body: String, data: Data, kind: ChatAttachmentKind,
        fileName: String, mimeType: String
    ) async -> Bool {
        let sessionID = currentUserSessionID
        guard let messageID = queueAttachment(conversationID: conversationID, body: body, data: data,
                                             kind: kind, fileName: fileName, mimeType: mimeType) else { return false }
        await outboundJobs[messageID]?.task.value
        return isCurrentUserSession(sessionID)
    }

    private func startOutboundDelivery(messageID: UUID, conversationID: UUID, sessionID: UUID) -> Task<Void, Never>? {
        guard isCurrentUserSession(sessionID), outboundMessageContext(messageID: messageID, conversationID: conversationID) != nil else { return nil }
        if let existing = outboundJobs[messageID], existing.sessionID == sessionID { return existing.task }
        let identifier = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.outboundJobs[messageID]?.identifier == identifier { self.outboundJobs.removeValue(forKey: messageID) }
            }
            do {
                try await self.deliverOutboundMessage(messageID: messageID, conversationID: conversationID, sessionID: sessionID)
            } catch {
                guard self.isCurrentUserSession(sessionID) else { return }
                self.lastErrorMessage = error.localizedDescription
            }
        }
        outboundJobs[messageID] = OutboundJob(identifier: identifier, sessionID: sessionID, task: task)
        return task
    }

    private func queueMessage(conversationID: UUID, body: String) -> UUID? {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return nil }
        let normalizedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedBody.isEmpty == false else {
            return nil
        }

        guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else {
            return nil
        }

        guard normalizedBody.utf8.count <= Self.maximumMessageBodyBytes else {
            lastErrorMessage = "Die Nachricht ist zu lang. Bitte auf mehrere Nachrichten aufteilen."
            return nil
        }
        guard !RelayWireCoding.hasUnsupportedTextControls(normalizedBody) else {
            lastErrorMessage = "Die Nachricht enthält nicht unterstützte Steuerzeichen."
            return nil
        }
        let conversation = conversations[index].conversation
        if let peerID = conversation.peerID {
            guard securityState.transportMode == .relayAllowed else {
                lastErrorMessage = "Lokaler Modus: Verbinde PrivateRoom, um mit diesem Kontakt zu schreiben."
                return nil
            }
            do { _ = try verifiedPeer(id: peerID) }
            catch { lastErrorMessage = error.localizedDescription; return nil }
        }
        let previous = conversations
        let message = ChatMessage(
            conversationID: conversationID,
            senderID: localIdentity.id,
            recipientID: conversation.peerID,
            body: normalizedBody,
            status: .queued,
            isIncoming: false
        )

        conversations[index].messages.append(message)
        conversations[index].conversation.updatedAt = message.createdAt
        sortConversations()
        let previousDraftDeletions = pendingDraftDeletions
        let previousLegacyIDs = discardedLegacyDraftIDs
        pendingDraftDeletions.insert(conversationID)
        discardedLegacyDraftIDs.insert(conversationID)
        guard persistConversations() else {
            conversations = previous
            pendingDraftDeletions = previousDraftDeletions
            discardedLegacyDraftIDs = previousLegacyIDs
            return nil
        }
        finishDraftReset(conversationID: conversationID)
        lastTransportDiagnosticMessage = transportDiagnosticSummary()
        _ = startOutboundDelivery(messageID: message.id, conversationID: conversationID, sessionID: sessionID)
        return message.id
    }

    private func queueAttachment(
        conversationID: UUID,
        body: String,
        data: Data,
        kind: ChatAttachmentKind,
        fileName: String,
        mimeType: String
    ) -> UUID? {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return nil }
        let normalizedFileName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedMIMEType = mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard data.isEmpty == false else {
            lastErrorMessage = PrivateChatError.attachmentUnavailable.localizedDescription
            return nil
        }
        guard data.count <= Self.maximumAttachmentBytes else {
            lastErrorMessage = PrivateChatError.attachmentTooLarge(
                maximumBytes: Self.maximumAttachmentBytes
            ).localizedDescription
            return nil
        }
        guard normalizedFileName.isEmpty == false,
              normalizedFileName.utf8.count <= 255,
              normalizedMIMEType.isEmpty == false,
              normalizedMIMEType.utf8.count <= 128 else {
            lastErrorMessage = PrivateChatError.unsupportedAttachment.localizedDescription
            return nil
        }
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else {
            return nil
        }

        guard body.utf8.count <= Self.maximumMessageBodyBytes else {
            lastErrorMessage = "Die Nachricht ist zu lang."
            return nil
        }
        guard !RelayWireCoding.hasUnsupportedTextControls(body) else {
            lastErrorMessage = "Die Nachricht enthält nicht unterstützte Steuerzeichen."
            return nil
        }
        if let peerID = conversations[index].conversation.peerID {
            guard securityState.transportMode == .relayAllowed else {
                lastErrorMessage = "Lokaler Modus: Verbinde PrivateRoom, um mit diesem Kontakt zu schreiben."
                return nil
            }
            do { _ = try verifiedPeer(id: peerID) }
            catch { lastErrorMessage = error.localizedDescription; return nil }
        }
        let previous = conversations
        let attachment = ChatAttachment(
            id: UUID(),
            kind: kind,
            fileName: normalizedFileName,
            mimeType: normalizedMIMEType,
            byteCount: data.count
        )

        let messageID = UUID()
        let createdAt = Date()
        if let peerID = conversations[index].conversation.peerID {
            let largestChunk = data.prefix(Self.attachmentChunkBytes)
            let sample = TransportMessagePayload(
                version: 3, kind: .attachmentChunk, messageID: messageID,
                conversationID: conversationID, senderID: localIdentity.id, recipientID: peerID,
                body: body.trimmingCharacters(in: .whitespacesAndNewlines), createdAt: createdAt,
                deliveredMessageID: nil, attachment: attachment,
                attachmentSHA256: String(repeating: "0", count: 64),
                chunkIndex: 127, totalChunks: max(1, (data.count + Self.attachmentChunkBytes - 1) / Self.attachmentChunkBytes),
                chunkDataBase64: Data(largestChunk).base64EncodedString()
            )
            do {
                guard try encoder.encode(sample).count < ForwardSecretService.maximumPayloadBytes else {
                    lastErrorMessage = "Die Begleitnachricht ist für diesen Anhang zu lang. Bitte sende den Text als eigene Nachricht."
                    return nil
                }
            } catch {
                lastErrorMessage = "Der Anhang konnte nicht sicher vorbereitet werden."
                return nil
            }
        }

        do {
            try attachmentStore.saveAttachment(id: attachment.id, data: data)
        } catch {
            guard isCurrentUserSession(sessionID) else { return nil }
            lastErrorMessage = error.localizedDescription
            return nil
        }

        let conversation = conversations[index].conversation
        let message = ChatMessage(
            id: messageID,
            conversationID: conversationID,
            senderID: localIdentity.id,
            recipientID: conversation.peerID,
            body: body.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: createdAt,
            status: .queued,
            isIncoming: false,
            attachment: attachment
        )
        conversations[index].messages.append(message)
        conversations[index].conversation.updatedAt = message.createdAt
        sortConversations()
        let previousDraftDeletions = pendingDraftDeletions
        let previousLegacyIDs = discardedLegacyDraftIDs
        pendingDraftDeletions.insert(conversationID)
        discardedLegacyDraftIDs.insert(conversationID)
        guard persistConversations() else {
            conversations = previous
            pendingDraftDeletions = previousDraftDeletions
            discardedLegacyDraftIDs = previousLegacyIDs
            try? attachmentStore.deleteAttachment(id: attachment.id)
            return nil
        }
        finishDraftReset(conversationID: conversationID)
        _ = startOutboundDelivery(messageID: message.id, conversationID: conversationID, sessionID: sessionID)
        return message.id
    }

    func attachmentData(for attachment: ChatAttachment) throws -> Data {
        _ = try requireUserSession()
        return try attachmentStore.loadAttachment(id: attachment.id)
    }

    func syncRelayInbox() async {
        await syncRelayInbox(showDisabledError: true)
    }

    func retryPendingOutboundMessages() async {
        await retryPendingOutboundMessages(showEmptyResult: true)
    }

    func retryPendingOutboundMessages(conversationID: UUID) async {
        await retryPendingOutboundMessages(showEmptyResult: true, conversationID: conversationID)
    }

    func fetchRelayStats() async {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return }
        guard isRelayStatsRunning == false else {
            return
        }
        guard securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isEnabled else {
            let message = PrivateChatError.relayDisabled.localizedDescription
            lastTransportDiagnosticMessage = message
            lastErrorMessage = message
            return
        }

        guard shouldBlockRelayForRuntimeRisk(showUserFacingError: true, context: "Relay-Stats") == false else {
            return
        }
        guard shouldBlockRelayDueToConfiguration(showUserFacingError: true, context: "Relay-Stats") == false else {
            return
        }

        isRelayStatsRunning = true
        defer { if userSessionGeneration == sessionID { isRelayStatsRunning = false } }

        do {
            let response = try await transportCoordinator.fetchRelayStats(relayConfiguration: securityState.relayConfiguration)
            try ensureUserSession(sessionID)
            lastRelayStatsSnapshot = RelayStatsSnapshot(
                storedPackets: response.storedPackets,
                activeRecipients: response.activeRecipients,
                acknowledgedPacketTombstones: response.acknowledgedPacketTombstones,
                fetchedAt: Date()
            )
            registerRelaySuccess(message: "Relay-Stats aktualisiert: \(response.storedPackets) Pakete, \(response.activeRecipients) Empfänger, \(response.acknowledgedPacketTombstones) ACK-Tombstones.")
            lastErrorMessage = nil
        } catch {
            guard isCurrentUserSession(sessionID) else { return }
            registerRelayFailure(error, showUserFacingError: true, context: "Relay-Stats")
        }
    }

    func purgeRelayInbox() async {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return }
        guard isRelayPurgeRunning == false else {
            return
        }
        guard securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isEnabled else {
            let message = PrivateChatError.relayDisabled.localizedDescription
            lastTransportDiagnosticMessage = message
            lastErrorMessage = message
            return
        }

        guard shouldBlockRelayForRuntimeRisk(showUserFacingError: true, context: "Relay-Inbox bereinigen") == false else {
            return
        }
        guard shouldBlockRelayDueToConfiguration(showUserFacingError: true, context: "Relay-Inbox bereinigen") == false else {
            return
        }

        isRelayPurgeRunning = true
        defer { if userSessionGeneration == sessionID { isRelayPurgeRunning = false } }

        do {
            let response = try await transportCoordinator.purgeRelayInbox(recipientID: localIdentity.id, relayConfiguration: securityState.relayConfiguration)
            try ensureUserSession(sessionID)
            lastRelayPurgeSummary = RelayPurgeSummary(deletedCount: response.deletedCount, recipientID: response.recipientID, completedAt: Date())
            registerRelaySuccess(message: "Relay-Inbox bereinigt: \(response.deletedCount) Paket(e) für diese Identität entfernt.")
            await fetchRelayStats()
            try ensureUserSession(sessionID)
            lastErrorMessage = nil
        } catch {
            guard isCurrentUserSession(sessionID) else { return }
            registerRelayFailure(error, showUserFacingError: true, context: "Relay-Inbox bereinigen")
        }
    }

    func purgeExpiredLocalMessages() {
        guard authorizeUserAction(), isLocalRetentionPurgeRunning == false else { return }
        isLocalRetentionPurgeRunning = true
        defer { isLocalRetentionPurgeRunning = false }
        let previous = messageSnapshot()
        let cutoff = Date().addingTimeInterval(-TimeInterval(securityState.localMessageRetentionDays) * 86_400)
        var removed: [ChatMessage] = []
        for index in conversations.indices {
            removed += conversations[index].messages.filter { $0.createdAt < cutoff }
            conversations[index].messages.removeAll { $0.createdAt < cutoff }
            conversations[index].conversation.updatedAt = conversations[index].messages.last?.createdAt ?? conversations[index].conversation.updatedAt
        }
        recordDeletionIntents(for: removed)
        let removedConversationIDs = Set(conversations.filter { $0.messages.isEmpty && $0.conversation.createdAt < cutoff }.map(\.id))
        conversations.removeAll { removedConversationIDs.contains($0.id) }
        pendingDraftDeletions.formUnion(removedConversationIDs)
        discardedLegacyDraftIDs.formUnion(removedConversationIDs)
        sortConversations()
        guard commitDeletionMutation(previous: previous) else { return }
        cancelAndDiscardOutgoingMessages(removed)
        for id in removedConversationIDs {
            draftRevisions.removeValue(forKey: id)
            stagedDrafts.removeValue(forKey: id)
        }
        completePendingDraftDeletions()
        completePendingAttachmentDeletions()
        lastLocalRetentionSummary = LocalRetentionSummary(deletedMessages: removed.count, deletedConversations: removedConversationIDs.count, completedAt: Date())
        lastTransportDiagnosticMessage = "Lokale Bereinigung abgeschlossen: \(removed.count) Nachricht(en), \(removedConversationIDs.count) leere Chat(s) gelöscht."
    }

    func checkRelayHealth() async {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return }
        guard isRelayHealthCheckRunning == false else {
            return
        }

        isRelayHealthCheckRunning = true
        defer { if userSessionGeneration == sessionID { isRelayHealthCheckRunning = false } }
        lastTransportDiagnosticMessage = "Relay-Prüfung gestartet. \(transportDiagnosticSummary())"
        guard shouldBlockRelayForRuntimeRisk(showUserFacingError: true, context: "Relay-Prüfung") == false else {
            return
        }
        guard shouldBlockRelayDueToConfiguration(showUserFacingError: true, context: "Relay-Prüfung") == false else {
            return
        }

        do {
            let status = try await transportCoordinator.checkRelayHealth(relayConfiguration: securityState.relayConfiguration)
            try ensureUserSession(sessionID)
            registerRelaySuccess(message: "Relay-Prüfung erfolgreich. \(transportDiagnosticSummary())")
            lastRelayHealthMessage = status.isHealthy
                ? "Relay erreichbar. Policy: \(status.hardeningSummary)"
                : "Relay antwortet unerwartet: \(status.status)"
            lastErrorMessage = nil
        } catch {
            guard isCurrentUserSession(sessionID) else { return }
            lastRelayHealthMessage = nil
            registerRelayFailure(error, showUserFacingError: true, context: "Relay-Prüfung")
        }
    }

    @discardableResult
    func importPeer(from encodedPayload: String) -> Bool {
        lastImportedPeerID = nil
        guard authorizeUserAction() else { return false }
        let previousPeers = trustedPeers
        do {
            let peer = try identityManager.importPairingPayload(encodedPayload)
            guard peer.id != localIdentity.id else {
                throw PrivateChatError.invalidPairingPayload
            }

            if let existingIndex = trustedPeers.firstIndex(where: { $0.id == peer.id }) {
                let existingPeer = trustedPeers[existingIndex]
                let keyChanged = existingPeer.signingPublicKeyBase64 != peer.signingPublicKeyBase64 || existingPeer.keyAgreementPublicKeyBase64 != peer.keyAgreementPublicKeyBase64
                if keyChanged {
                    var blockedPeer = peer
                    blockedPeer.trustState = .blocked
                    trustedPeers[existingIndex] = blockedPeer
                    lastErrorMessage = "Kontakt-Schlüssel haben sich geändert. Kontakt wurde blockiert."
                } else {
                    var updatedPeer = existingPeer
                    updatedPeer.displayName = peer.displayName
                    trustedPeers[existingIndex] = updatedPeer
                    lastErrorMessage = nil
                }
            } else {
                trustedPeers.append(peer)
                lastErrorMessage = nil
            }
            try peerTrustStore.savePeers(trustedPeers)
            requestRecipientConsentRefresh()

            // Sprint 10C: opt the new peer into the
            // v2 (Double Ratchet) envelope by
            // registering a fresh RatchetChannel.
            // The X3DH bundle material is built
            // from the local + remote key-agreement
            // keys and the PairingPayload.createdAt
            // timestamps; it is persisted to the
            // Keychain via the
            // KeychainDoubleRatchetStore, so the
            // next app relaunch picks the same
            // session up.
            //
            // A pairing whose signing key matches a
            // key-changed / blocked event is
            // intentionally NOT registered, so the
            // blocked peer does not accidentally
            // end up with a v2 envelope.
            if lastErrorMessage == nil { lastImportedPeerID = peer.id }
            return lastErrorMessage == nil
        } catch {
            let undurableBlock = trustedPeers.contains { peer in
                peer.trustState == .blocked && previousPeers.contains { $0.id == peer.id && $0.trustState != .blocked }
            }
            if undurableBlock { failClosedForUndurableSecurityState() }
            else { trustedPeers = previousPeers }
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func verifyPeer(id: String) -> Bool {
        guard authorizeUserAction() else { return false }
        guard let index = trustedPeers.firstIndex(where: { $0.id == id }),
              trustedPeers[index].trustState != .blocked,
              let signing = Data(base64Encoded: trustedPeers[index].signingPublicKeyBase64), signing.count == 32,
              let agreement = Data(base64Encoded: trustedPeers[index].keyAgreementPublicKeyBase64), agreement.count == 32 else {
            lastErrorMessage = PrivateChatError.peerNotTrusted.localizedDescription
            return false
        }
        let expected = SafetyNumberV3.make(
            localSigningPublicKeyData: localIdentity.signingPublicKeyData,
            localKeyAgreementPublicKeyData: localIdentity.keyAgreementPublicKeyData,
            remoteSigningPublicKeyData: signing,
            remoteKeyAgreementPublicKeyData: agreement
        )
        guard trustedPeers[index].safetyNumber == expected, expected.hasPrefix("SC3 ") else {
            trustedPeers[index].trustState = .unverified
            trustedPeers[index].lastVerifiedAt = nil
            _ = persistPeers()
            lastErrorMessage = "Bitte den neuen Kontakt-Code importieren und die SC3 Sicherheitsnummer auf beiden Geräten vergleichen."
            return false
        }
        let previous = trustedPeers[index]
        trustedPeers[index].trustState = .verified
        trustedPeers[index].lastVerifiedAt = Date()
        guard persistPeers() else { trustedPeers[index] = previous; return false }
        requestRecipientConsentRefresh()
        return true
    }

    func blockPeer(id: String) {
        guard authorizeUserAction(), let index = trustedPeers.firstIndex(where: { $0.id == id }) else { return }
        trustedPeers[index].trustState = .blocked
        trustedPeers[index].lastVerifiedAt = nil
        guard persistPeers() else {
            // Retain the block in memory and stop all sensitive operations
            // until this exact blocked state can be durably persisted.
            failClosedForUndurableSecurityState()
            return
        }
        do { try forwardSecrets.discardPendingInbound(peerID: id) }
        catch { failClosedForUndurableSecurityState(); return }
        revokeExperimentalRatchetState(peerID: id)
        requestRecipientConsentRefresh()
    }

    func unblockPeerAsUnverified(id: String) {
        guard authorizeUserAction(), let index = trustedPeers.firstIndex(where: { $0.id == id }) else { return }
        let previous = trustedPeers[index]
        trustedPeers[index].trustState = .unverified
        trustedPeers[index].lastVerifiedAt = nil
        guard persistPeers() else { trustedPeers[index] = previous; return }
        do { try forwardSecrets.discardPendingInbound(peerID: id) }
        catch { failClosedForUndurableSecurityState(); return }
        revokeExperimentalRatchetState(peerID: id)
        requestRecipientConsentRefresh()
    }

    func deletePeer(id: String) {
        guard authorizeUserAction() else { return }
        let previous = messageSnapshot()
        let removedConversations = conversations.filter { $0.conversation.peerID == id }
        let removedMessages = removedConversations.flatMap(\.messages)
        let removedIDs = Set(removedConversations.map(\.id))
        recordDeletionIntents(for: removedMessages)
        pendingPeerCryptoDeletions.insert(id)
        pendingDraftDeletions.formUnion(removedIDs)
        discardedLegacyDraftIDs.formUnion(removedIDs)
        conversations.removeAll { $0.conversation.peerID == id }
        // This is the durable deletion decision. Trust and crypto cleanup are
        // completed from the journal even if the process stops immediately.
        guard commitDeletionMutation(previous: previous) else { return }
        for message in removedMessages { outboundJobs.removeValue(forKey: message.id)?.task.cancel() }
        for conversationID in removedIDs {
            draftRevisions.removeValue(forKey: conversationID)
            stagedDrafts.removeValue(forKey: conversationID)
        }
        guard completePendingCryptoDeletions() else { return }
        completePendingDraftDeletions()
        completePendingAttachmentDeletions()
        revokeExperimentalRatchetState(peerID: id)
        requestRecipientConsentRefresh()
    }

    func makeLocalPairingCode() throws -> String {
        _ = try requireUserSession()
        return try identityManager.exportPairingPayload(identity: localIdentity)
    }

    func exportLocalPairingCode() -> String {
        (try? makeLocalPairingCode()) ?? ""
    }

    @discardableResult
    func updateLocalDisplayName(_ displayName: String) -> Bool {
        guard authorizeUserAction() else { return false }
        do {
            localIdentity = try identityManager.updateDisplayName(displayName, identity: localIdentity)
            lastTransportDiagnosticMessage = "Anzeigename aktualisiert. Der neue Name wird im nächsten Pairing-Code verwendet."
            lastErrorMessage = nil
            return true
        } catch {
            lastErrorMessage = "Anzeigename konnte nicht gespeichert werden: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func updateSecurityState(_ state: AppSecurityState) -> Bool {
        guard authorizeUserAction() else { return false }
        do {
            let migratedState = state.migratedForSecureChatProduction()
            try settingsStore.save(migratedState)
            let previousRelayURL = securityState.relayConfiguration.baseURLString
            securityState = migratedState
            refreshRuntimeSecurityAssessment()
            refreshSecurityAIAssessment()
            lastRelayHealthMessage = nil
            if previousRelayURL != migratedState.relayConfiguration.baseURLString {
                relayConnectivityStatus = .healthy
                relayInboxCursor = nil
                synchronizedConsent = nil
            }
            lastTransportDiagnosticMessage = transportDiagnosticSummary(for: migratedState)
            lastErrorMessage = nil
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func enablePrivateRoomRelay() async -> Bool {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return false }
        var state = securityState
        state.transportMode = .relayAllowed
        state.relayConfiguration.isEnabled = true
        state.relayConfiguration.baseURLString = SecureChatProductionProfile.relayBaseURLString
        state.relayConfiguration.registrationToken = nil
        state.relayConfiguration.verboseRelayLogging = false
        guard updateSecurityState(state) else { return false }
        let enrolled = await enrollLocalPeerIfNeeded()
        guard isCurrentUserSession(sessionID) else { return false }
        return enrolled
    }

    func verifiedPeers() -> [TrustedPeer] {
        trustedPeers
            .filter { $0.trustState == .verified }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    func peerDisplayName(for peerID: String?) -> String? {
        guard let peerID else {
            return nil
        }
        return trustedPeers.first { $0.id == peerID }?.displayName
    }

    func renameConversation(id: UUID, title: String) {
        guard authorizeUserAction() else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedTitle.isEmpty == false,
              let index = conversations.firstIndex(where: { $0.id == id }) else {
            return
        }
        conversations[index].conversation.title = trimmedTitle
        conversations[index].conversation.updatedAt = Date()
        sortConversations()
        persistConversations()
    }

    func appDiagnosticsReport() -> String {
        guard authorizeUserAction() else { return "" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium

        let relayActiveText = securityState.relayConfiguration.isEnabled ? "ja" : "nein"
        let relayURLText = securityState.relayConfiguration.baseURLString.isEmpty ? "nicht gesetzt" : securityState.relayConfiguration.baseURLString
        let relayTokenText = securityState.relayConfiguration.hasUsableClientToken ? "gesetzt" : "fehlt/ungültig"
        let relayProductionText = SecureChatProductionProfile.isConfiguredProductionRelay(securityState.relayConfiguration.baseURLString) ? "ja" : "nein"
        let verboseLoggingText = securityState.relayConfiguration.verboseRelayLogging ? "aktiv" : "leise"
        let previewProtectionText = securityState.hideMessagePreviews ? "aktiv" : "aus"
        let keyboardProtectionText = securityState.reduceKeyboardSuggestions ? "ja" : "nein"
        let runtimeWarningText = securityState.warnOnRuntimeRisk ? "aktiv" : "aus"
        let runtimeBlockText = securityState.restrictRelayOnRuntimeRisk ? "aktiv" : "aus"

        var lines: [String] = []
        lines.append("PrivateChat Diagnose")
        lines.append("Erstellt: \(formatter.string(from: Date()))")
        lines.append("Lokale Identity: \(String(localIdentity.id.prefix(16)))…")
        lines.append("Transportmodus: \(securityState.transportMode.rawValue)")
        lines.append("Relay aktiv: \(relayActiveText)")
        lines.append("Relay URL: \(relayURLText)")
        lines.append("Relay Token: \(relayTokenText)")
        lines.append("Production Relay: \(relayProductionText)")
        lines.append("Auto-Polling: \(securityState.relayConfiguration.autoPollingIntervalSeconds)s")
        lines.append("Inbox Limit: \(securityState.relayConfiguration.inboxPollingLimit)")
        lines.append("Relay Erfolgslogs: \(verboseLoggingText)")
        lines.append("Relay Verbindung: \(relayConnectivityStatus.localizedStateTitle), Fehlerfolge: \(relayConnectivityStatus.consecutiveFailureCount)")
        lines.append("Vorschau-Schutz: \(previewProtectionText)")
        lines.append("Keyboard-Suggestions reduziert: \(keyboardProtectionText)")
        lines.append("Runtime-Warnungen: \(runtimeWarningText)")
        lines.append("Runtime-Relay-Block: \(runtimeBlockText)")
        lines.append("Runtime-Risiko: \(runtimeSecuritySnapshot.localizedSummary)")
        lines.append("Runtime-Findings: \(runtimeSecuritySnapshot.findings.count)")
        lines.append("Security Sentinel: \(securityAISnapshot.summary)")
        lines.append("Security Sentinel Findings: \(securityAISnapshot.findings.count)")
        lines.append("Retention: \(securityState.localMessageRetentionDays) Tage")
        lines.append("Chats aktiv: \(activeConversationCount())")
        lines.append("Chats archiviert: \(archivedConversationCount())")
        lines.append("Kontakte verifiziert: \(verifiedPeerCount())")
        lines.append("Kontakte blockiert: \(blockedPeerCount())")
        lines.append("Ungelesen: \(totalUnreadCount())")
        lines.append("Outbox ausstehend: \(pendingOutboxCount())")
        lines.append("Fehlerhafte Nachrichten: \(failedMessageCount())")
        lines.append("Markierte Nachrichten: \(starredMessageCount())")
        lines.append("Paket-Ledger: \(relayLedgerEntryCount())")
        lines.append("Receipt-Ledger: \(deliveryReceiptLedgerCount())")
        if let stats = lastRelayStatsSnapshot {
            lines.append("Relay Stats: \(stats.storedPackets) Pakete, \(stats.activeRecipients) Empfänger, \(stats.acknowledgedPacketTombstones) ACK-Tombstones")
        }
        if let summary = lastRelaySyncSummary {
            lines.append("Letzter Sync: \(summary.processedCount) verarbeitet, \(summary.duplicateCount) Duplikate, \(summary.deletedCount) ACKs, \(summary.deliveryReceiptSentCount) Receipts")
        }
        if let message = lastTransportDiagnosticMessage {
            lines.append("Letzte Transportdiagnose: \(message)")
        }
        return lines.joined(separator: "\n")
    }

    func pendingOutboxCount() -> Int {
        conversations.reduce(0) { partialResult, storedConversation in
            partialResult + storedConversation.messages.filter { message in
                message.isIncoming == false &&
                message.recipientID != nil &&
                (message.status == .queued || message.status == .failed)
            }.count
        }
    }

    func verifiedPeerCount() -> Int {
        trustedPeers.filter { $0.trustState == .verified }.count
    }

    func blockedPeerCount() -> Int {
        trustedPeers.filter { $0.trustState == .blocked }.count
    }

    func archivedConversationCount() -> Int {
        conversations.filter { $0.conversation.isArchived }.count
    }

    func activeConversationCount() -> Int {
        conversations.filter { $0.conversation.isArchived == false }.count
    }


    func mutedConversationCount() -> Int {
        conversations.filter { $0.conversation.isMuted }.count
    }

    func starredMessageCount() -> Int {
        conversations.reduce(0) { partialResult, storedConversation in
            partialResult + storedConversation.messages.filter { $0.isStarred }.count
        }
    }

    func failedMessageCount() -> Int {
        conversations.reduce(0) { partialResult, storedConversation in
            partialResult + storedConversation.messages.filter { $0.status == .failed }.count
        }
    }

    func analytics(for conversationID: UUID) -> ConversationAnalyticsSnapshot {
        guard let storedConversation = conversations.first(where: { $0.id == conversationID }) else {
            return ConversationAnalyticsSnapshot(messageCount: 0, incomingCount: 0, outgoingCount: 0, starredCount: 0, failedCount: 0, pendingCount: 0, unreadCount: 0)
        }
        let messages = storedConversation.messages
        return ConversationAnalyticsSnapshot(
            messageCount: messages.count,
            incomingCount: messages.filter { $0.isIncoming }.count,
            outgoingCount: messages.filter { $0.isIncoming == false }.count,
            starredCount: messages.filter { $0.isStarred }.count,
            failedCount: messages.filter { $0.status == .failed }.count,
            pendingCount: messages.filter { $0.status == .queued || $0.status == .sending }.count,
            unreadCount: messages.filter { $0.isIncoming && $0.readAt == nil }.count
        )
    }
    func exportTranscript(for conversationID: UUID) -> String {
        guard authorizeUserAction() else { return "" }
        guard let storedConversation = conversations.first(where: { $0.id == conversationID }) else {
            return "PrivateRoom Export\nChat nicht gefunden."
        }

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        var lines: [String] = []
        lines.append("PrivateRoom Export")
        lines.append("Chat: \(storedConversation.conversation.title)")
        lines.append("Chat-ID: \(storedConversation.id.uuidString)")
        if let peerID = storedConversation.conversation.peerID {
            lines.append("Peer: \(peerDisplayName(for: peerID) ?? peerID)")
        } else {
            lines.append("Typ: Lokaler Notiz-Chat")
        }
        lines.append("Erstellt: \(formatter.string(from: storedConversation.conversation.createdAt))")
        lines.append("Exportiert: \(formatter.string(from: Date()))")
        lines.append(String(repeating: "-", count: 48))

        for message in storedConversation.messages.sorted(by: { $0.createdAt < $1.createdAt }) {
            let direction = message.isIncoming ? "Eingehend" : "Ausgehend"
            let marker = message.isStarred ? " ★" : ""
            lines.append("[\(formatter.string(from: message.createdAt))] \(direction) • \(message.status.localizedTitle)\(marker)")
            lines.append(message.body)
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    func relayLedgerEntryCount() -> Int {
        relayPacketLedger.entries.count
    }

    func deliveryReceiptLedgerCount() -> Int {
        relayPacketLedger.deliveryReceipts.count
    }

    func compactRelayLedger() {
        guard authorizeUserAction() else { return }
        relayPacketLedger.compact(maxEntries: 500, maxDeliveryReceipts: 500)
        persistRelayPacketLedger()
        lastTransportDiagnosticMessage = "Relay-Ledger kompaktiert: \(relayPacketLedger.entries.count) Pakete, \(relayPacketLedger.deliveryReceipts.count) Receipts bleiben gespeichert."
        lastErrorMessage = nil
    }

    func clearRelayLedger() {
        guard authorizeUserAction() else { return }
        relayPacketLedger = .empty
        persistRelayPacketLedger()
        lastTransportDiagnosticMessage = "Lokales Relay-Ledger gelöscht. Neue Relay-Pakete werden wieder frisch bewertet."
        lastErrorMessage = nil
    }

    func resetRelayConnectivityBackoff() {
        guard authorizeUserAction() else { return }
        relayConnectivityStatus = .healthy
        refreshSecurityAIAssessment()
        lastTransportDiagnosticMessage = "Relay-Backoff zurückgesetzt. Nächster Sync versucht wieder sofort eine Verbindung."
        lastErrorMessage = nil
    }

    func refreshRuntimeSecurityAssessment() {
        runtimeSecuritySnapshot = RuntimeSecurityEvaluator.assess()
        if securityState.warnOnRuntimeRisk && runtimeSecuritySnapshot.riskLevel != .normal {
            lastTransportDiagnosticMessage = "Runtime-Security: \(runtimeSecuritySnapshot.localizedSummary). \(runtimeSecuritySnapshot.findings.count) Finding(s)."
        }
    }

    func refreshSecurityAIAssessment() {
        securityAISnapshot = SecurityAISentinel.assess(
            securityState: securityState,
            runtimeSnapshot: runtimeSecuritySnapshot,
            relayConnectivityStatus: relayConnectivityStatus,
            conversations: conversations,
            trustedPeers: trustedPeers,
            relayStats: lastRelayStatsSnapshot,
            localIdentityID: localIdentity.id
        )
    }

    private func syncRelayInbox(showDisabledError: Bool) async {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return }
        guard securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isEnabled else {
            guard showDisabledError else {
                return
            }
            let message = PrivateChatError.relayDisabled.localizedDescription
            lastTransportDiagnosticMessage = message
            lastErrorMessage = message
            return
        }
        guard shouldBlockRelayForRuntimeRisk(showUserFacingError: showDisabledError, context: "Relay-Inbox-Abruf") == false else {
            return
        }
        guard shouldBlockRelayDueToConfiguration(showUserFacingError: showDisabledError, context: "Relay-Inbox-Abruf") == false else {
            return
        }
        guard shouldPauseRelayRequests(showUserFacingError: showDisabledError) == false else {
            return
        }
        guard isRelaySyncRunning == false else {
            return
        }

        isRelaySyncRunning = true
        defer { if userSessionGeneration == sessionID { isRelaySyncRunning = false } }
        lastTransportDiagnosticMessage = "Relay-Inbox-Abruf gestartet. \(transportDiagnosticSummary())"

        do {
            try await synchronizeRecipientConsent(sessionID: sessionID)
            try ensureUserSession(sessionID)
            var acknowledgedCount = 0
            var acknowledgementFailureCount = 0
            // A successful relay DELETE can lose its response during lock or
            // termination. Resume the durable decision before fetching: that
            // original packet may no longer be present in the inbox.
            for packetID in try forwardSecrets.pendingAcknowledgementIDs() {
                do {
                    try await acknowledgeRelayPacket(packetID: packetID, sessionID: sessionID)
                    acknowledgedCount += 1
                } catch {
                    guard isCurrentUserSession(sessionID) else { return }
                    acknowledgementFailureCount += 1
                    registerRelayFailure(error, showUserFacingError: showDisabledError, context: "Relay-Bestätigung fortsetzen")
                    lastRelaySyncSummary = RelayInboxSyncSummary(
                        processedCount: 0, duplicateCount: 0, rejectedCount: 0,
                        deletedCount: acknowledgedCount, acknowledgementFailureCount: acknowledgementFailureCount,
                        deliveryReceiptSentCount: 0, deliveryReceiptFailureCount: 0, receivedAt: Date()
                    )
                    return
                }
            }
            try ensureUserSession(sessionID)
            let page = try await transportCoordinator.fetchRelayInboxPage(
                recipientID: localIdentity.id,
                after: relayInboxCursor,
                relayConfiguration: securityState.relayConfiguration
            )
            let packets = page.packets
            try ensureUserSession(sessionID)
            var processedCount = 0
            var duplicateCount = 0
            var rejectedCount = 0
            var deliveryReceiptSentCount = 0
            var deliveryReceiptFailureCount = 0
            var pageCompleted = true

            for packet in packets {
                try ensureUserSession(sessionID)
                guard !Task.isCancelled else { return }
                if relayPacketLedger.wasAcknowledged(packetID: packet.id) {
                    duplicateCount += 1
                    continue
                }

                do {
                    let result = try processInboundPacket(packet)
                    if result.didProcessMessage {
                        processedCount += 1
                    }
                    if result.isDuplicate {
                        duplicateCount += 1
                    }

                    if let receiptContext = result.deliveryReceiptContext {
                        do {
                            let didSendReceipt = try await sendDeliveryReceiptIfNeeded(for: receiptContext, sessionID: sessionID)
                            try ensureUserSession(sessionID)
                            if didSendReceipt {
                                deliveryReceiptSentCount += 1
                            }
                        } catch {
                            guard isCurrentUserSession(sessionID) else { return }
                            deliveryReceiptFailureCount += 1
                            registerRelayFailure(error, showUserFacingError: showDisabledError, context: "Empfangsbestätigung")
                            // Retain the already locally saved original packet
                            // until its receipt was accepted, so the next fetch
                            // can retry without duplicating the chat message.
                            if relayConnectivityStatus.isPaused { pageCompleted = false; break }
                            continue
                        }
                    }
                } catch {
                    guard isCurrentUserSession(sessionID) else { return }
                    rejectedCount += 1
                    // Unverified, malformed or not durably saved messages stay
                    // available until the relay's bounded expiry policy applies.
                    continue
                }

                try ensureUserSession(sessionID)
                _ = relayPacketLedger.registerSeen(packetID: packet.id)
                try relayPacketLedgerStore.save(relayPacketLedger)
                guard relayPacketLedger.shouldAttemptAcknowledgement(packetID: packet.id) else {
                    duplicateCount += 1
                    continue
                }

                do {
                    try await acknowledgeRelayPacket(packetID: packet.id, sessionID: sessionID)
                    acknowledgedCount += 1
                } catch {
                    guard isCurrentUserSession(sessionID) else { return }
                    acknowledgementFailureCount += 1
                    registerRelayFailure(error, showUserFacingError: showDisabledError, context: "Relay-Bestätigung")
                    if relayConnectivityStatus.isPaused { pageCompleted = false; break }
                }
            }

            try ensureUserSession(sessionID)
            if pageCompleted { relayInboxCursor = page.nextCursor }
            if acknowledgementFailureCount == 0 && deliveryReceiptFailureCount == 0 { registerRelaySuccess(message: nil) }

            lastRelaySyncSummary = RelayInboxSyncSummary(
                processedCount: processedCount,
                duplicateCount: duplicateCount,
                rejectedCount: rejectedCount,
                deletedCount: acknowledgedCount,
                acknowledgementFailureCount: acknowledgementFailureCount,
                deliveryReceiptSentCount: deliveryReceiptSentCount,
                deliveryReceiptFailureCount: deliveryReceiptFailureCount,
                receivedAt: Date()
            )
            lastTransportDiagnosticMessage = "Relay-Inbox-Abruf abgeschlossen: \(processedCount) verarbeitet, \(duplicateCount) Duplikate, \(rejectedCount) verworfen, \(acknowledgedCount) bestätigt, \(deliveryReceiptSentCount) Receipts, \(acknowledgementFailureCount) ACK-Fehler."
            if acknowledgementFailureCount == 0 && deliveryReceiptFailureCount == 0 {
                lastErrorMessage = nil
            }
        } catch {
            guard isCurrentUserSession(sessionID) else { return }
            registerRelayFailure(error, showUserFacingError: showDisabledError, context: "Relay-Inbox-Abruf")
        }
    }

    private func acknowledgeRelayPacket(packetID: UUID, sessionID: UUID) async throws {
        try ensureUserSession(sessionID)
        do { try forwardSecrets.prepareAcknowledgement(packetID: packetID) }
        catch {
            if forwardSecrets.blocked { failClosedForUndurableSecurityState() }
            throw error
        }
        try await waitForRelayBulkRequestRateSlot(sessionID)
        try ensureUserSession(sessionID)
        // Both removal and an authenticated "already absent" response complete
        // this idempotent DELETE. Thrown transport/authentication errors retain
        // the original journal, receipt and durable acknowledgement intent.
        _ = try await transportCoordinator.deleteRelayPacket(packetID: packetID, relayConfiguration: securityState.relayConfiguration)
        try ensureUserSession(sessionID)
        do { try forwardSecrets.acknowledged(packetID: packetID) }
        catch { failClosedForUndurableSecurityState(); throw error }
        relayPacketLedger.registerAcknowledged(packetID: packetID)
        persistRelayPacketLedger()
    }

    private func retryPendingOutboundMessages(showEmptyResult: Bool, conversationID: UUID? = nil) async {
        guard authorizeUserAction(), let sessionID = currentUserSessionID else { return }
        guard isOutboxRetryRunning == false else {
            return
        }

        guard securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isEnabled else {
            if showEmptyResult {
                let message = PrivateChatError.relayDisabled.localizedDescription
                lastTransportDiagnosticMessage = message
                lastErrorMessage = message
            }
            return
        }

        guard shouldBlockRelayForRuntimeRisk(showUserFacingError: showEmptyResult, context: "Outbox-Retry") == false else {
            return
        }
        guard shouldBlockRelayDueToConfiguration(showUserFacingError: showEmptyResult, context: "Outbox-Retry") == false else {
            return
        }

        guard shouldPauseRelayRequests(showUserFacingError: showEmptyResult) == false else {
            return
        }

        let pendingMessages = pendingOutboundMessageReferences().filter { conversationID == nil || $0.conversationID == conversationID }
        guard pendingMessages.isEmpty == false else {
            if showEmptyResult {
                lastOutboxRetrySummary = OutboxRetrySummary(attemptedCount: 0, sentCount: 0, failedCount: 0, completedAt: Date())
                lastTransportDiagnosticMessage = "Outbox ist leer. Keine ausstehenden Relay-Nachrichten."
                lastErrorMessage = nil
            }
            return
        }

        isOutboxRetryRunning = true
        defer { if userSessionGeneration == sessionID { isOutboxRetryRunning = false } }

        var attemptedCount = 0
        var sentCount = 0
        var failedCount = 0

        for reference in pendingMessages {
            guard isCurrentUserSession(sessionID) else { return }
            if shouldPauseRelayRequests(showUserFacingError: false) { break }
            attemptedCount += 1
            await startOutboundDelivery(messageID: reference.messageID, conversationID: reference.conversationID, sessionID: sessionID)?.value
            guard isCurrentUserSession(sessionID) else { return }
            if let status = outboundMessageContext(messageID: reference.messageID, conversationID: reference.conversationID)?.message.status,
               status == .sentToRelay || status == .sent || status == .delivered {
                sentCount += 1
            } else {
                failedCount += 1
            }
        }

        guard isCurrentUserSession(sessionID) else { return }
        lastOutboxRetrySummary = OutboxRetrySummary(
            attemptedCount: attemptedCount,
            sentCount: sentCount,
            failedCount: failedCount,
            completedAt: Date()
        )
        lastTransportDiagnosticMessage = "Outbox-Retry abgeschlossen: \(sentCount)/\(attemptedCount) erneut gesendet, \(failedCount) fehlgeschlagen."
        if failedCount == 0 {
            lastErrorMessage = nil
        }
    }

    private func pendingOutboundMessageReferences() -> [(conversationID: UUID, messageID: UUID)] {
        conversations.flatMap { storedConversation in
            storedConversation.messages.compactMap { message in
                guard message.isIncoming == false,
                      message.recipientID != nil,
                      message.createdAt.addingTimeInterval(86_400) > Date(),
                      message.status == .queued || message.status == .failed else {
                    return nil
                }
                return (conversationID: storedConversation.id, messageID: message.id)
            }
        }
    }

    private func deliverOutboundMessage(messageID: UUID, conversationID: UUID, sessionID: UUID) async throws {
        try ensureUserSession(sessionID)
        guard let context = outboundMessageContext(messageID: messageID, conversationID: conversationID) else {
            return
        }

        guard let peerID = context.peerID else {
            markMessage(messageID, in: conversationID, status: .delivered)
            lastTransportDiagnosticMessage = "Lokale Nachricht gespeichert. Kein Netzwerktransport erforderlich."
            return
        }
        guard securityState.transportMode == .relayAllowed else {
            markMessage(messageID, in: conversationID, status: .queued)
            return
        }

        if securityState.transportMode == .relayAllowed {
            if shouldPauseRelayRequests(showUserFacingError: false) {
                markMessage(messageID, in: conversationID, status: .queued)
                return // Durable outbox acceptance; retry only after the backoff.
            }
            if shouldBlockRelayForRuntimeRisk(showUserFacingError: true, context: "Nachricht senden") {
                markMessage(messageID, in: conversationID, status: .failed)
                throw PrivateChatError.runtimeIntegrityBlocked(runtimeSecuritySnapshot.localizedSummary)
            }
            if shouldBlockRelayDueToConfiguration(showUserFacingError: true, context: "Nachricht senden") {
                markMessage(messageID, in: conversationID, status: .failed)
                throw PrivateChatError.relayMissingClientToken
            }
        }

        markMessage(messageID, in: conversationID, status: .sending)

        do {
            if securityState.transportMode == .relayAllowed {
                try await synchronizeRecipientConsent(sessionID: sessionID)
                try ensureUserSession(sessionID)
            }
            if let attachment = context.message.attachment {
                let data = try attachmentStore.loadAttachment(id: attachment.id)
                guard data.count == attachment.byteCount,
                      data.count <= Self.maximumAttachmentBytes else {
                    throw PrivateChatError.attachmentUnavailable
                }
                let digest = RequestSigner.sha256Hex(data)
                let totalChunks = max(
                    1,
                    Int(ceil(Double(data.count) / Double(Self.attachmentChunkBytes)))
                )
                for chunkIndex in 0..<totalChunks {
                    try ensureUserSession(sessionID)
                    guard outboundMessageContext(messageID: messageID, conversationID: conversationID) != nil else {
                        throw PrivateChatError.duplicateMessage
                    }
                    let lowerBound = chunkIndex * Self.attachmentChunkBytes
                    let upperBound = min(lowerBound + Self.attachmentChunkBytes, data.count)
                    let chunk = data.subdata(in: lowerBound..<upperBound)
                    let payload = TransportMessagePayload(
                        version: 3,
                        kind: .attachmentChunk,
                        messageID: context.message.id,
                        conversationID: context.conversationID,
                        senderID: localIdentity.id,
                        recipientID: peerID,
                        body: context.message.body,
                        createdAt: context.message.createdAt,
                        deliveredMessageID: nil,
                        attachment: attachment,
                        attachmentSHA256: digest,
                        chunkIndex: chunkIndex,
                        totalChunks: totalChunks,
                        chunkDataBase64: chunk.base64EncodedString()
                    )
                    if securityState.transportMode == .relayAllowed {
                        try await waitForRelayBulkRequestRateSlot(sessionID)
                    }
                    try await sendTransportPayload(payload, peerID: peerID, sessionID: sessionID)
                }
            } else {
                let payload = TransportMessagePayload(
                    version: 3,
                    kind: .message,
                    messageID: context.message.id,
                    conversationID: context.conversationID,
                    senderID: localIdentity.id,
                    recipientID: peerID,
                    body: context.message.body,
                    createdAt: context.message.createdAt,
                    deliveredMessageID: nil
                )
                if securityState.transportMode == .relayAllowed {
                    try await waitForRelayBulkRequestRateSlot(sessionID)
                }
                try await sendTransportPayload(payload, peerID: peerID, sessionID: sessionID)
            }
            try ensureUserSession(sessionID)
            guard outboundMessageContext(messageID: messageID, conversationID: conversationID) != nil else {
                throw PrivateChatError.duplicateMessage
            }
            let finalStatus: MessageDeliveryStatus = securityState.transportMode == .relayAllowed ? .sentToRelay : .sent
            markMessage(messageID, in: conversationID, status: finalStatus)
            if securityState.transportMode == .relayAllowed {
                registerRelaySuccess(message: "Nachricht wurde Ende-zu-Ende verschlüsselt an den Relay übergeben.")
            } else {
                lastTransportDiagnosticMessage = "Nachricht wurde an den lokalen Transport übergeben."
            }
        } catch {
            guard isCurrentUserSession(sessionID) else { throw SessionAccessError.locked }
            markMessage(messageID, in: conversationID, status: .failed)
            registerRelayFailure(error, showUserFacingError: true, context: "Nachricht senden")
            throw error
        }
    }

    private func sendTransportPayload(_ payload: TransportMessagePayload, peerID: String, sessionID: UUID) async throws {
        try ensureUserSession(sessionID)
        let stablePacketID: UUID?
        if payload.kind == .attachmentChunk, let chunkIndex = payload.chunkIndex {
            stablePacketID = AttachmentPacketIdentifier.make(
                messageID: payload.messageID,
                chunkIndex: chunkIndex,
                recipientID: peerID
            )
        } else {
            stablePacketID = StableRelayPacketIdentifier.make(messageID: payload.messageID, recipientID: peerID, kind: payload.kind)
        }
        guard payload.createdAt.addingTimeInterval(86_400) > Date() else { throw PrivateChatError.relayHTTPError(statusCode: 410, message: "packet_expired") }
        try await prepareForwardSecrecy(peerID: peerID, sessionID: sessionID)
        try ensureUserSession(sessionID)
        _ = try verifiedPeer(id: peerID)
        let packet: OutboundTransportPacket
        do { packet = try forwardSecrets.makePacket(payload: payload, recipientID: peerID, packetID: stablePacketID!) }
        catch {
            if forwardSecrets.blocked { failClosedForUndurableSecurityState() }
            throw error
        }
        try ensureUserSession(sessionID)
        try await transportCoordinator.send(
            packet,
            mode: securityState.transportMode,
            relayConfiguration: securityState.relayConfiguration
        )
        try ensureUserSession(sessionID)
    }

    private func waitForRelayBulkRequestRateSlot(_ sessionID: UUID) async throws {
        try ensureUserSession(sessionID)
        let now = Date()
        let scheduledAt = max(now, nextRelayBulkRequestAt)
        nextRelayBulkRequestAt = scheduledAt.addingTimeInterval(
            Self.relayBulkRequestIntervalSeconds
        )
        let waitSeconds = scheduledAt.timeIntervalSince(now)
        guard waitSeconds > 0 else { return }
        try await Task.sleep(
            nanoseconds: UInt64(waitSeconds * 1_000_000_000)
        )
        try ensureUserSession(sessionID)
    }

    private func outboundMessageContext(messageID: UUID, conversationID: UUID) -> OutboundMessageContext? {
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == conversationID }),
              let message = conversations[conversationIndex].messages.first(where: { $0.id == messageID }) else {
            return nil
        }
        return OutboundMessageContext(
            conversationID: conversationID,
            peerID: conversations[conversationIndex].conversation.peerID,
            message: message
        )
    }


    private func shouldBlockRelayDueToConfiguration(showUserFacingError: Bool, context: String) -> Bool {
        guard securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isEnabled else {
            return false
        }

        if SecureChatProductionProfile.isObsoleteLocalRelay(securityState.relayConfiguration.baseURLString) {
            let message = "\(context): alte lokale Relay-URL blockiert. Bitte Production Relay aktivieren: \(SecureChatProductionProfile.relayBaseURLString)."
            lastTransportDiagnosticMessage = message
            if showUserFacingError {
                lastErrorMessage = PrivateChatError.relayObsoleteLocalConfiguration(securityState.relayConfiguration.baseURLString).localizedDescription
            }
            return true
        }

        if let readinessIssue = securityState.relayConfiguration.readinessIssue {
            let message = "\(context): Relay-Konfiguration nicht bereit. \(readinessIssue)"
            lastTransportDiagnosticMessage = message
            if showUserFacingError {
                lastErrorMessage = message
            }
            return true
        }

        return false
    }

    private func shouldBlockRelayForRuntimeRisk(showUserFacingError: Bool, context: String) -> Bool {
        refreshRuntimeSecurityAssessment()
        guard securityState.restrictRelayOnRuntimeRisk, runtimeSecuritySnapshot.shouldBlockSensitiveTransport else {
            return false
        }

        let message = "\(context): Relay blockiert wegen Runtime-Risiko: \(runtimeSecuritySnapshot.localizedSummary)."
        lastTransportDiagnosticMessage = message
        if showUserFacingError {
            lastErrorMessage = message
        }
        return true
    }

    private func shouldPauseRelayRequests(showUserFacingError: Bool) -> Bool {
        guard relayConnectivityStatus.isPaused else {
            return false
        }
        let seconds = relayConnectivityStatus.remainingPauseSeconds
        let message = "Relay temporär pausiert (noch ca. \(seconds)s). Grund: \(relayConnectivityStatus.lastErrorMessage ?? "letzter Verbindungsfehler")."
        lastTransportDiagnosticMessage = message
        if showUserFacingError {
            lastErrorMessage = message
        }
        return true
    }

    private func registerRelaySuccess(message: String?) {
        relayConnectivityStatus = RelayConnectivityStatus(
            state: .healthy,
            consecutiveFailureCount: 0,
            pausedUntil: nil,
            lastFailureAt: relayConnectivityStatus.lastFailureAt,
            lastSuccessAt: Date(),
            lastErrorMessage: nil
        )
        if let message {
            lastTransportDiagnosticMessage = message
        }
    }

    private func registerRelayFailure(_ error: Error, showUserFacingError: Bool, context: String) {
        let message = error.localizedDescription
        if isTransientRelayConnectivityError(error) {
            let failures = relayConnectivityStatus.consecutiveFailureCount + 1
            var pauseSeconds = min(300, max(10, Int(pow(2.0, Double(min(failures, 6)))) * 5))
            if let relayError = error as? PrivateChatError, case .relayBackoff(_, let hint, _) = relayError {
                pauseSeconds = max(pauseSeconds, hint)
            }
            let pauseUntil = Date().addingTimeInterval(TimeInterval(pauseSeconds))
            relayConnectivityStatus = RelayConnectivityStatus(
                state: .paused,
                consecutiveFailureCount: failures,
                pausedUntil: pauseUntil,
                lastFailureAt: Date(),
                lastSuccessAt: relayConnectivityStatus.lastSuccessAt,
                lastErrorMessage: message
            )
            lastTransportDiagnosticMessage = "\(context): Relay nicht erreichbar. Auto-Sync pausiert ca. \(pauseSeconds)s. \(message)"
            if showUserFacingError {
                lastErrorMessage = lastTransportDiagnosticMessage
            }
            return
        }

        relayConnectivityStatus = RelayConnectivityStatus(
            state: .degraded,
            consecutiveFailureCount: relayConnectivityStatus.consecutiveFailureCount + 1,
            pausedUntil: nil,
            lastFailureAt: Date(),
            lastSuccessAt: relayConnectivityStatus.lastSuccessAt,
            lastErrorMessage: message
        )
        lastTransportDiagnosticMessage = "\(context): \(message)"
        if showUserFacingError {
            lastErrorMessage = message
        }
    }

    private func isTransientRelayConnectivityError(_ error: Error) -> Bool {
        guard let privateChatError = error as? PrivateChatError else {
            return false
        }
        switch privateChatError {
        case .relayTimedOut, .relayNoNetwork, .relayCannotConnectToHost, .relayConnectionLost, .relayRequestFailed, .relayBackoff:
            return true
        case .relayHTTPError(let status, _):
            return status == 429 || (500...599).contains(status)
        default:
            return false
        }
    }

    private func transportDiagnosticSummary() -> String {        transportDiagnosticSummary(for: securityState)
    }

    private func transportDiagnosticSummary(for state: AppSecurityState) -> String {
        let relayURL = state.relayConfiguration.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        switch state.transportMode {
        case .localOnly:
            return "Transportmodus: Nur lokal. Direkttransport ist noch nicht aktiv."
        case .relayAllowed:
            if relayURL.isEmpty {
                return "Transportmodus: Relay erlaubt, aber keine Relay-URL gespeichert. Production: \(SecureChatProductionProfile.relayBaseURLString)."
            }
            if let readinessIssue = state.relayConfiguration.readinessIssue {
                return "Transportmodus: Relay erlaubt, aber nicht bereit. \(readinessIssue)"
            }
            return "Transportmodus: Relay erlaubt. Relay-URL: \(relayURL). Token: gesetzt. Auto-Polling: \(state.relayConfiguration.autoPollingIntervalSeconds)s. Retention: \(state.localMessageRetentionDays)d."
        }
    }

    /// Only the audited Olm primitive is used for new packets. There is no
    /// network fallback to the historical static-key or experimental format.
    private func prepareForwardSecrecy(peerID: String?, sessionID: UUID, checkAvailability: Bool = false) async throws {
        try ensureUserSession(sessionID)
        while let pending = forwardSecretPreparationTask {
            try await pending.value
            try ensureUserSession(sessionID)
            await Task.yield()
        }
        let identifier = UUID()
        let configuration = securityState.relayConfiguration
        let pending = Task { @MainActor in
            try self.ensureUserSession(sessionID)
            let status: OlmPrekeyStatus?
            if checkAvailability {
                status = try await self.transportCoordinator.olmPrekeyStatus(relayConfiguration: configuration)
                try self.ensureUserSession(sessionID)
            } else { status = nil }
            if let batch = try self.forwardSecrets.publicationIfNeeded(serverStatus: status) {
                try await self.transportCoordinator.publishOlmPrekeys(batch, relayConfiguration: configuration)
                try self.ensureUserSession(sessionID)
                try self.forwardSecrets.publicationAccepted(batch)
            }
            if let peerID, try self.forwardSecrets.needsSession(peerID: peerID) {
                _ = try self.verifiedPeer(id: peerID)
                let claimID = try self.forwardSecrets.claimID(peerID: peerID)
                let claim = try await self.transportCoordinator.claimOlmPrekey(recipientID: peerID, claimID: claimID, relayConfiguration: configuration)
                try self.ensureUserSession(sessionID)
                let peer = try self.verifiedPeer(id: peerID)
                try self.forwardSecrets.acceptClaim(claim, peer: peer)
            }
        }
        forwardSecretPreparationTask = pending; forwardSecretPreparationID = identifier
        defer { if forwardSecretPreparationID == identifier { forwardSecretPreparationTask = nil; forwardSecretPreparationID = nil } }
        do { try await pending.value }
        catch { if forwardSecrets.blocked { failClosedForUndurableSecurityState() }; throw error }
        try ensureUserSession(sessionID)
    }

    private func processInboundPacket(_ packet: OutboundTransportPacket) throws -> InboundPacketProcessResult {
        _ = try requireUserSession()
        guard packet.protocolVersion == 4,
              packet.recipientID == localIdentity.id,
              packet.senderID != localIdentity.id,
              packet.createdAt.timeIntervalSinceNow <= 300,
              packet.expiresAt > Date(), packet.expiresAt > packet.createdAt,
              packet.expiresAt.timeIntervalSince(packet.createdAt) <= 86_400 else {
            throw PrivateChatError.invalidInboundPacket
        }
        let wasSeenBefore = relayPacketLedger.entries.contains { $0.id == packet.id }
        let peer = try verifiedPeer(id: packet.senderID)
        try verifyEnvelopeSignature(packet, peer: peer)
        let payloadData: Data
        do { payloadData = try forwardSecrets.receive(packet, peer: peer) }
        catch { if forwardSecrets.blocked { failClosedForUndurableSecurityState() }; throw error }
        let payload = try decoder.decode(TransportMessagePayload.self, from: payloadData)

        guard payload.version == 3,
              payload.senderID == packet.senderID,
              payload.recipientID == localIdentity.id else {
            throw PrivateChatError.invalidInboundPacket
        }

        // Consume/recover the authenticated ratchet packet above, but never
        // recreate history that the user durably deleted while ACK was pending.
        let deletionKey = payload.senderID + "/" + payload.messageID.uuidString.lowercased()
        if payload.kind != .deliveryReceipt,
           let deleted = deletionTombstones[deletionKey], deleted.expiresAt > Date() {
            guard let conversationID = payload.conversationID else { throw PrivateChatError.invalidInboundPacket }
            let receipt = relayPacketLedger.wasDeliveryReceiptSent(for: payload.messageID) ? nil : DeliveryReceiptContext(
                originalMessageID: payload.messageID,
                originalConversationID: conversationID,
                originalSenderID: payload.senderID
            )
            return InboundPacketProcessResult(didProcessMessage: false, isDuplicate: true, deliveryReceiptContext: receipt)
        }

        switch payload.kind {
        case .message:
            guard let body = payload.body,
                  body.isEmpty == false,
                  let conversationID = payload.conversationID else {
                throw PrivateChatError.invalidInboundPacket
            }

            let receiptContext = DeliveryReceiptContext(
                originalMessageID: payload.messageID,
                originalConversationID: conversationID,
                originalSenderID: payload.senderID
            )

            guard hasMessage(id: payload.messageID) == false else {
                let duplicateReceiptContext = relayPacketLedger.wasDeliveryReceiptSent(for: payload.messageID) ? nil : receiptContext
                return InboundPacketProcessResult(didProcessMessage: false, isDuplicate: true, deliveryReceiptContext: duplicateReceiptContext)
            }

            try appendInboundMessage(payload: payload, peer: peer)
            let newReceiptContext = relayPacketLedger.wasDeliveryReceiptSent(for: payload.messageID) ? nil : receiptContext
            return InboundPacketProcessResult(didProcessMessage: true, isDuplicate: wasSeenBefore, deliveryReceiptContext: newReceiptContext)

        case .attachmentChunk:
            guard let conversationID = payload.conversationID,
                  let attachment = payload.attachment,
                  let digest = payload.attachmentSHA256,
                  let chunkIndex = payload.chunkIndex,
                  let totalChunks = payload.totalChunks,
                  let encodedChunk = payload.chunkDataBase64,
                  let chunk = Data(base64Encoded: encodedChunk),
                  attachment.byteCount > 0,
                  attachment.byteCount <= Self.maximumAttachmentBytes,
                  attachment.fileName.isEmpty == false,
                  attachment.fileName.utf8.count <= 255,
                  attachment.mimeType.isEmpty == false,
                  attachment.mimeType.utf8.count <= 128 else {
                throw PrivateChatError.invalidInboundPacket
            }

            let receiptContext = DeliveryReceiptContext(
                originalMessageID: payload.messageID,
                originalConversationID: conversationID,
                originalSenderID: payload.senderID
            )
            if hasMessage(id: payload.messageID) {
                let duplicateReceipt = relayPacketLedger.wasDeliveryReceiptSent(for: payload.messageID)
                    ? nil
                    : receiptContext
                return InboundPacketProcessResult(
                    didProcessMessage: false,
                    isDuplicate: true,
                    deliveryReceiptContext: duplicateReceipt
                )
            }

            let completed = try attachmentStore.storeIncomingChunk(
                attachmentID: attachment.id,
                index: chunkIndex,
                totalChunks: totalChunks,
                data: chunk,
                expectedByteCount: attachment.byteCount,
                expectedSHA256: digest,
                transferContext: packet.senderID + "|" + conversationID.uuidString + "|" + payload.messageID.uuidString
            )
            guard completed else {
                return InboundPacketProcessResult(
                    didProcessMessage: true,
                    isDuplicate: wasSeenBefore,
                    deliveryReceiptContext: nil
                )
            }

            try appendInboundMessage(payload: payload, peer: peer)
            let completedReceipt = relayPacketLedger.wasDeliveryReceiptSent(for: payload.messageID)
                ? nil
                : receiptContext
            return InboundPacketProcessResult(
                didProcessMessage: true,
                isDuplicate: wasSeenBefore,
                deliveryReceiptContext: completedReceipt
            )

        case .deliveryReceipt:
            guard let deliveredMessageID = payload.deliveredMessageID else {
                throw PrivateChatError.invalidInboundPacket
            }
            let didMarkDelivered = try markDeliveredMessage(deliveredMessageID, from: payload.senderID)
            do { try forwardSecrets.delivered(messageID: deliveredMessageID, peerID: payload.senderID) }
            catch { if forwardSecrets.blocked { failClosedForUndurableSecurityState() }; throw error }
            return InboundPacketProcessResult(didProcessMessage: didMarkDelivered, isDuplicate: wasSeenBefore || didMarkDelivered == false, deliveryReceiptContext: nil)
        }
    }

    private func sendDeliveryReceiptIfNeeded(for context: DeliveryReceiptContext, sessionID: UUID) async throws -> Bool {
        try ensureUserSession(sessionID)
        guard securityState.transportMode == .relayAllowed, securityState.relayConfiguration.isEnabled else {
            return false
        }
        guard relayPacketLedger.wasDeliveryReceiptSent(for: context.originalMessageID) == false else {
            return false
        }

        let payload = TransportMessagePayload(
            version: 3,
            kind: .deliveryReceipt,
            messageID: context.originalMessageID,
            conversationID: context.originalConversationID,
            senderID: localIdentity.id,
            recipientID: context.originalSenderID,
            body: nil,
            createdAt: Date(),
            deliveredMessageID: context.originalMessageID
        )
        try await waitForRelayBulkRequestRateSlot(sessionID)
        try await sendTransportPayload(payload, peerID: context.originalSenderID, sessionID: sessionID)
        try ensureUserSession(sessionID)
        relayPacketLedger.registerDeliveryReceiptSent(for: context.originalMessageID)
        persistRelayPacketLedger()
        return true
    }

    private func verifyEnvelopeSignature(_ packet: OutboundTransportPacket, peer: TrustedPeer) throws {
        guard let signatureData = Data(base64Encoded: packet.signatureBase64),
              let signingPublicKeyData = Data(base64Encoded: peer.signingPublicKeyBase64) else {
            throw PrivateChatError.invalidSignature
        }

        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: signingPublicKeyData)
        guard crypto.verify(signature: signatureData, data: packet.authenticatedData, publicKey: publicKey) else {
            throw PrivateChatError.invalidSignature
        }
    }

    private func appendInboundMessage(payload: TransportMessagePayload, peer: TrustedPeer) throws {
        let previous = conversations
        let conversationIndex: Int
        if let existingIndex = conversations.firstIndex(where: { $0.conversation.peerID == peer.id }) {
            conversationIndex = existingIndex
        } else {
            let conversation = Conversation(title: peer.displayName, peerID: peer.id)
            conversations.insert(StoredConversation(conversation: conversation, messages: []), at: 0)
            conversationIndex = 0
        }

        let conversationID = conversations[conversationIndex].conversation.id
        let message = ChatMessage(
            id: payload.messageID,
            conversationID: conversationID,
            senderID: payload.senderID,
            recipientID: payload.recipientID,
            body: payload.body ?? "",
            createdAt: payload.createdAt,
            status: .delivered,
            isIncoming: true,
            readAt: nil,
            attachment: payload.attachment
        )
        conversations[conversationIndex].messages.append(message)
        conversations[conversationIndex].conversation.updatedAt = max(Date(), payload.createdAt)
        sortConversations()
        guard persistConversations() else {
            conversations = previous
            throw PrivateChatError.persistenceFailed("Eingehende Nachricht konnte nicht sicher gespeichert werden.")
        }
    }

    private func migratePeerSafetyNumbersIfNeeded() throws {
        var didChange = false
        let localSigningPublicKeyData = localIdentity.signingPublicKeyData

        for index in trustedPeers.indices {
            guard let remoteSigningPublicKeyData = Data(
                base64Encoded: trustedPeers[index].signingPublicKeyBase64
            ), remoteSigningPublicKeyData.count == 32,
                  let agreement = Data(base64Encoded: trustedPeers[index].keyAgreementPublicKeyBase64), agreement.count == 32 else {
                trustedPeers[index].trustState = .blocked
                trustedPeers[index].lastVerifiedAt = nil
                didChange = true
                continue
            }

            let current = SafetyNumberV3.make(
                localSigningPublicKeyData: localSigningPublicKeyData,
                localKeyAgreementPublicKeyData: localIdentity.keyAgreementPublicKeyData,
                remoteSigningPublicKeyData: remoteSigningPublicKeyData,
                remoteKeyAgreementPublicKeyData: agreement
            )
            if trustedPeers[index].safetyNumber != current {
                trustedPeers[index].safetyNumber = current
                // A fingerprint algorithm change invalidates the old
                // out-of-band verification. The user must compare the
                // new SC3 value before messages can be sent again.
                if trustedPeers[index].trustState == .verified {
                    trustedPeers[index].trustState = .unverified
                    trustedPeers[index].lastVerifiedAt = nil
                }
                didChange = true
            }
        }

        if didChange {
            try peerTrustStore.savePeers(trustedPeers)
        }
    }

    private func revokeExperimentalRatchetState(peerID: String) {
        do {
            try KeychainDoubleRatchetStore().delete(peerID: peerID)
        } catch {
            let cleanupFailure = "Ratchet-Session für den Kontakt konnte nicht sicher gelöscht werden: \(error.localizedDescription)"
            if let previousFailure = lastErrorMessage {
                lastErrorMessage = previousFailure + "\n" + cleanupFailure
            } else {
                lastErrorMessage = cleanupFailure
            }
        }
    }

    private func verifiedPeer(id: String) throws -> TrustedPeer {
        guard let peer = trustedPeers.first(where: { $0.id == id }) else {
            throw PrivateChatError.peerNotTrusted
        }
        guard peer.trustState != .blocked else {
            throw PrivateChatError.peerBlocked
        }
        guard peer.trustState == .verified else {
            throw PrivateChatError.peerNotTrusted
        }
        return peer
    }

    private func hasMessage(id messageID: UUID) -> Bool {
        conversations.contains { storedConversation in
            storedConversation.messages.contains { $0.id == messageID }
        }
    }

    private func markMessage(_ messageID: UUID, in conversationID: UUID, status: MessageDeliveryStatus) {
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == conversationID }),
              let messageIndex = conversations[conversationIndex].messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        guard conversations[conversationIndex].messages[messageIndex].status != .delivered || status == .delivered else { return }
        conversations[conversationIndex].messages[messageIndex].status = status
        conversations[conversationIndex].conversation.updatedAt = Date()
        sortConversations()
        persistConversations()
    }

    private func markDeliveredMessage(_ messageID: UUID, from peerID: String) throws -> Bool {
        for conversationIndex in conversations.indices {
            guard let messageIndex = conversations[conversationIndex].messages.firstIndex(where: { message in
                message.id == messageID &&
                message.isIncoming == false &&
                message.recipientID == peerID
            }) else {
                continue
            }

            let previous = conversations
            conversations[conversationIndex].messages[messageIndex].status = .delivered
            conversations[conversationIndex].conversation.updatedAt = Date()
            sortConversations()
            guard commitConversationMutation(previous: previous) else {
                throw PrivateChatError.persistenceFailed("Zustellbestätigung konnte nicht sicher gespeichert werden.")
            }
            return true
        }
        return false
    }

    @discardableResult
    private func resetInterruptedOutgoingMessages() -> Bool {
        let previous = conversations
        var didChange = false
        for conversationIndex in conversations.indices {
            for messageIndex in conversations[conversationIndex].messages.indices {
                let message = conversations[conversationIndex].messages[messageIndex]
                if message.isIncoming == false, message.status == .sending {
                    conversations[conversationIndex].messages[messageIndex].status = .queued
                    didChange = true
                }
            }
        }
        if didChange {
            return commitConversationMutation(previous: previous)
        }
        return true
    }

    private func sortConversations() {
        conversations.sort { left, right in
            if left.conversation.isArchived != right.conversation.isArchived {
                return right.conversation.isArchived
            }
            if left.conversation.isPinned != right.conversation.isPinned {
                return left.conversation.isPinned
            }
            return left.conversation.updatedAt > right.conversation.updatedAt
        }
    }

    private func commitConversationMutation(previous: [StoredConversation]) -> Bool {
        guard persistConversations() else {
            conversations = previous
            return false
        }
        return true
    }

    private func messageSnapshot() -> MessageStoreSnapshot {
        MessageStoreSnapshot(
            conversations: conversations,
            deletionTombstones: deletionTombstones.values.sorted { $0.key < $1.key },
            pendingDraftDeletions: pendingDraftDeletions,
            discardedLegacyDraftIDs: discardedLegacyDraftIDs,
            pendingMessageCryptoDeletions: pendingMessageCryptoDeletions,
            pendingPeerCryptoDeletions: pendingPeerCryptoDeletions,
            pendingAttachmentDeletions: pendingAttachmentDeletions
        )
    }

    private func commitDeletionMutation(previous: MessageStoreSnapshot) -> Bool {
        guard persistConversations() else {
            conversations = previous.conversations
            deletionTombstones = Dictionary(previous.deletionTombstones.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            pendingDraftDeletions = previous.pendingDraftDeletions
            discardedLegacyDraftIDs = previous.discardedLegacyDraftIDs
            pendingMessageCryptoDeletions = previous.pendingMessageCryptoDeletions
            pendingPeerCryptoDeletions = previous.pendingPeerCryptoDeletions
            pendingAttachmentDeletions = previous.pendingAttachmentDeletions
            return false
        }
        return true
    }

    private func recordDeletionIntents(for messages: [ChatMessage]) {
        let now = Date()
        pendingAttachmentDeletions.formUnion(messages.compactMap { $0.attachment?.id })
        deletionTombstones = deletionTombstones.filter { $0.value.expiresAt > now }
        for message in messages where !message.isIncoming {
            if let peerID = message.recipientID {
                pendingMessageCryptoDeletions.insert(MessageCryptoDeletion(messageID: message.id, peerID: peerID))
            }
        }
        for message in messages where message.isIncoming {
            // Older packets already fail the receiver's TTL check. The margin
            // also covers a sender clock allowed to run five minutes ahead.
            guard message.createdAt.addingTimeInterval(86_700) > now else { continue }
            let tombstone = MessageDeletionTombstone(senderID: message.senderID, messageID: message.id,
                expiresAt: max(now, message.createdAt).addingTimeInterval(86_700))
            deletionTombstones[tombstone.key] = tombstone
        }
    }

    private func cancelAndDiscardOutgoingMessages(_ messages: [ChatMessage]) {
        for message in messages where !message.isIncoming {
            outboundJobs.removeValue(forKey: message.id)?.task.cancel()
        }
        _ = completePendingCryptoDeletions()
    }

    @discardableResult
    private func completePendingCryptoDeletions() -> Bool {
        guard !pendingMessageCryptoDeletions.isEmpty || !pendingPeerCryptoDeletions.isEmpty else { return true }
        let previousMessages = pendingMessageCryptoDeletions
        let previousPeers = pendingPeerCryptoDeletions
        do {
            if !pendingPeerCryptoDeletions.isEmpty {
                trustedPeers.removeAll { pendingPeerCryptoDeletions.contains($0.id) }
                try peerTrustStore.savePeers(trustedPeers)
            }
            for peerID in pendingPeerCryptoDeletions { try forwardSecrets.discardPeer(peerID: peerID) }
            for deletion in pendingMessageCryptoDeletions where !pendingPeerCryptoDeletions.contains(deletion.peerID) {
                try forwardSecrets.discardPendingMessage(messageID: deletion.messageID, peerID: deletion.peerID)
            }
            pendingMessageCryptoDeletions = []
            pendingPeerCryptoDeletions = []
            guard persistConversations() else {
                pendingMessageCryptoDeletions = previousMessages
                pendingPeerCryptoDeletions = previousPeers
                failClosedForUndurableSecurityState()
                return false
            }
            return true
        } catch {
            pendingMessageCryptoDeletions = previousMessages
            pendingPeerCryptoDeletions = previousPeers
            failClosedForUndurableSecurityState()
            return false
        }
    }

    private func finishDraftReset(conversationID: UUID) {
        stagedDrafts.removeValue(forKey: conversationID)
        if conversations.contains(where: { $0.id == conversationID }) {
            draftRevisions[conversationID] = UUID()
        } else {
            draftRevisions.removeValue(forKey: conversationID)
        }
        completePendingDraftDeletions()
    }

    private func completePendingDraftDeletions() {
        guard !pendingDraftDeletions.isEmpty else { return }
        let previousPending = pendingDraftDeletions
        let previousLegacy = discardedLegacyDraftIDs
        var completed: Set<UUID> = []
        var failure: String?
        for id in pendingDraftDeletions {
            do {
                try draftStore.deleteDraft(conversationID: id)
                UserDefaults.standard.removeObject(forKey: "PrivateChat.Draft.\(id.uuidString)")
                completed.insert(id)
            } catch {
                failure = "Ein gelöschter Entwurf konnte noch nicht vom Gerät entfernt werden. " + error.localizedDescription
            }
        }
        guard !completed.isEmpty else {
            if let failure { lastErrorMessage = failure }
            return
        }
        pendingDraftDeletions.subtract(completed)
        let retainedIDs = Set(conversations.map(\.id))
        discardedLegacyDraftIDs.formIntersection(retainedIDs.union(pendingDraftDeletions))
        if !persistConversations() {
            pendingDraftDeletions = previousPending
            discardedLegacyDraftIDs = previousLegacy
        } else if let failure {
            lastErrorMessage = failure
        }
    }

    private func completePendingAttachmentDeletions() {
        guard !pendingAttachmentDeletions.isEmpty else { return }
        let previousPending = pendingAttachmentDeletions
        let retained = Set(conversations.flatMap { $0.messages.compactMap { $0.attachment?.id } })
        var completed: Set<UUID> = []
        var failure: String?
        for id in pendingAttachmentDeletions {
            // Another message can own the same attachment. Retire this intent
            // without deleting the file; deletion of its last owner journals
            // a new intent in that message's history transaction.
            if retained.contains(id) {
                completed.insert(id)
                continue
            }
            do {
                // Attachment stores treat an already absent file as success,
                // covering a crash after deletion but before journal retirement.
                try attachmentStore.deleteAttachment(id: id)
                completed.insert(id)
            } catch {
                failure = "Eine lokale Anhangsdatei konnte noch nicht gelöscht werden. Die Bereinigung wird beim nächsten Entsperren erneut versucht. " + error.localizedDescription
            }
        }
        guard !completed.isEmpty else {
            if let failure { lastErrorMessage = failure }
            return
        }
        pendingAttachmentDeletions.subtract(completed)
        if !persistConversations() {
            pendingAttachmentDeletions = previousPending
            lastErrorMessage = "Die Bestätigung der lokalen Anhangsbereinigung konnte nicht gespeichert werden. " + (lastErrorMessage ?? "")
        } else if let failure {
            lastErrorMessage = failure
        }
    }

    @discardableResult
    private func persistConversations() -> Bool {
        do {
            deletionTombstones = deletionTombstones.filter { $0.value.expiresAt > Date() }
            try messageStore.saveSnapshot(messageSnapshot())
            lastErrorMessage = nil
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    private func persistPeers() -> Bool {
        do {
            try peerTrustStore.savePeers(trustedPeers)
            lastErrorMessage = nil
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    private func persistRelayPacketLedger() {
        do {
            try relayPacketLedgerStore.save(relayPacketLedger)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }
}
