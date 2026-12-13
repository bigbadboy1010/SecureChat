import CryptoKit
import XCTest
@testable import PrivateChat

@MainActor
final class AppContainerPrivacyTests: XCTestCase {
    func testHistoryRemainsUnloadedUntilAuthenticationAndIsReleasedOnLock() async {
        let fixture = Fixture(preloadSensitiveState: false, seedConversation: true)
        XCTAssertEqual(fixture.messageStore.loadCount, 0)
        XCTAssertTrue(fixture.service.conversations.isEmpty)

        let unlock = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        XCTAssertEqual(fixture.messageStore.loadCount, 0, "A pending authentication cannot decrypt history")
        fixture.gate.complete(1)
        await unlock.value
        XCTAssertEqual(fixture.messageStore.loadCount, 1)
        XCTAssertEqual(fixture.service.conversations.count, 1)

        fixture.container.lock()
        XCTAssertTrue(fixture.service.conversations.isEmpty, "Lock must release retained plaintext history")
        XCTAssertNil(fixture.service.currentUserSessionID)

        let secondUnlock = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(2)
        fixture.gate.complete(2)
        await secondUnlock.value
        XCTAssertEqual(fixture.messageStore.loadCount, 2)
        XCTAssertEqual(fixture.service.conversations.count, 1, "Lock must not delete persisted history")
    }

    func testRejectedAuthenticationNeverLoadsHistory() async {
        let fixture = Fixture(preloadSensitiveState: false, seedConversation: true)
        let unlock = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        fixture.gate.complete(1, error: PrivateChatError.biometricFailed)
        await unlock.value
        XCTAssertEqual(fixture.messageStore.loadCount, 0)
        XCTAssertTrue(fixture.service.conversations.isEmpty)
    }

    func testStartupIsLockedAndClosesTheStandaloneServiceGate() {
        let fixture = Fixture()
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertFalse(fixture.container.isUnlocking)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertTrue(fixture.container.canUnlock)
        XCTAssertEqual(fixture.gate.requestCount, 0)
    }

    func testSuccessfulAuthenticationOpensExactlyOneUserSession() async {
        let fixture = Fixture()
        let task = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        XCTAssertTrue(fixture.container.isUnlocking)
        XCTAssertNil(fixture.service.currentUserSessionID)
        fixture.gate.complete(1)
        await task.value
        XCTAssertTrue(fixture.container.isUnlocked)
        XCTAssertFalse(fixture.container.isUnlocking)
        XCTAssertNotNil(fixture.service.currentUserSessionID)
        XCTAssertNil(fixture.container.startupErrorMessage)
        XCTAssertEqual(fixture.gate.requestCount, 1)
    }

    func testDuplicateUnlockDoesNotStartASecondAuthentication() async {
        let fixture = Fixture()
        let first = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        await fixture.container.unlock()
        XCTAssertEqual(fixture.gate.requestCount, 1)
        XCTAssertTrue(fixture.container.isUnlocking)
        fixture.gate.complete(1)
        await first.value
        XCTAssertTrue(fixture.container.isUnlocked)
    }

    func testAuthenticationFailureKeepsConversationServiceLocked() async {
        let fixture = Fixture()
        let task = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        fixture.gate.complete(1, error: PrivateChatError.biometricFailed)
        await task.value
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertFalse(fixture.container.isUnlocking)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertNotNil(fixture.container.startupErrorMessage)
    }

    func testTemporaryAuthenticationInactivityCoversContentWithoutCancellingThePrompt() async {
        let fixture = Fixture()
        let task = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        fixture.container.becameInactive()
        XCTAssertTrue(fixture.container.isPrivacyCoverVisible)
        XCTAssertTrue(fixture.container.isUnlocking)
        XCTAssertEqual(fixture.gate.cancelCount, 0)
        fixture.gate.complete(1)
        await task.value
        XCTAssertTrue(fixture.container.isUnlocked)
        XCTAssertTrue(fixture.container.isPrivacyCoverVisible, "The inactive scene stays opaque even after authentication")
        fixture.container.becameActive()
        XCTAssertFalse(fixture.container.isPrivacyCoverVisible)
        XCTAssertNotNil(fixture.service.currentUserSessionID)
    }

    func testBackgroundInvalidatesLateAuthenticationEvenAfterReturningActive() async {
        let fixture = Fixture()
        let task = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        fixture.container.enteredBackground()
        XCTAssertTrue(fixture.container.isPrivacyCoverVisible)
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertFalse(fixture.container.isUnlocking)
        XCTAssertGreaterThanOrEqual(fixture.gate.cancelCount, 1)
        fixture.container.becameActive()
        // A deliberately uncooperative gate returns success after cancel.
        fixture.gate.complete(1)
        await task.value
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertFalse(fixture.container.isPrivacyCoverVisible)
    }

    func testOldAuthenticationCompletionCannotUnlockOrClearANewerPendingRequest() async {
        let fixture = Fixture()
        let first = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        fixture.container.enteredBackground()
        fixture.container.becameActive()
        let second = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(2)
        fixture.gate.complete(1)
        await first.value
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertTrue(fixture.container.isUnlocking)
        XCTAssertNil(fixture.service.currentUserSessionID)
        fixture.gate.complete(2)
        await second.value
        XCTAssertTrue(fixture.container.isUnlocked)
        XCTAssertFalse(fixture.container.isUnlocking)
        XCTAssertNotNil(fixture.service.currentUserSessionID)
    }

    func testExplicitLockInvalidatesTheAuthenticatedUserSession() async {
        let fixture = Fixture()
        let task = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        fixture.gate.complete(1)
        await task.value
        let authenticatedSession = fixture.service.currentUserSessionID
        fixture.container.lock()
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertFalse(fixture.service.isCurrentUserSession(authenticatedSession))
        XCTAssertThrowsError(try fixture.service.makeLocalPairingCode())
    }

    func testDisabledBiometricsStillCannotOpenAUserSessionInBackground() async {
        let fixture = Fixture(requireBiometrics: false)
        fixture.container.enteredBackground()
        await fixture.container.unlock()
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertEqual(fixture.gate.requestCount, 0)
        fixture.container.becameActive()
        await fixture.container.unlock()
        XCTAssertTrue(fixture.container.isUnlocked)
        XCTAssertNotNil(fixture.service.currentUserSessionID)
        XCTAssertEqual(fixture.gate.requestCount, 0)
        fixture.container.enteredBackground()
        XCTAssertNil(fixture.service.currentUserSessionID)
    }

    func testCriticalStartupFailureCannotBeBypassedWithAuthenticationOrLifecycleChanges() async {
        let fixture = Fixture(criticalStartupFailure: true)
        await fixture.container.unlock()
        fixture.container.becameInactive()
        fixture.container.enteredBackground()
        fixture.container.becameActive()
        await fixture.container.unlock()
        XCTAssertFalse(fixture.container.canUnlock)
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertEqual(fixture.gate.requestCount, 0)
        XCTAssertEqual(fixture.container.startupErrorMessage, "Synthetic critical startup failure")
    }

    func testCancelledAuthenticationTaskCannotPublishSuccessfulUnlock() async {
        let fixture = Fixture()
        let task = Task { await fixture.container.unlock() }
        await fixture.gate.waitForRequest(1)
        task.cancel()
        fixture.gate.complete(1)
        await task.value
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertFalse(fixture.container.isUnlocking)
        XCTAssertNil(fixture.service.currentUserSessionID)
    }

    func testCriticalDraftFailureDoesNotReenterLockOrEraseStagedText() async throws {
        let fixture = Fixture(requireBiometrics: false, seedConversation: true)
        await fixture.container.unlock()
        let conversationID = try XCTUnwrap(fixture.service.conversations.first?.id)
        let revision = try XCTUnwrap(fixture.service.draftRevision(conversationID: conversationID))
        fixture.draftStore.failSaves = true
        XCTAssertTrue(fixture.service.stageDraft("Synthetic last unsaved edit", conversationID: conversationID, expectedRevision: revision))

        fixture.container.lock()
        XCTAssertFalse(fixture.container.isUnlocked)
        XCTAssertNotNil(fixture.service.criticalSessionFailure)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertEqual(fixture.service.conversations.count, 1, "A failed save must retain the repair state behind the locked UI")
        await Task.yield()
        await Task.yield()
        XCTAssertLessThanOrEqual(fixture.draftStore.saveAttempts, 3, "Failure notification must not recurse through lock")

        fixture.draftStore.failSaves = false
        await fixture.container.unlock()
        XCTAssertTrue(fixture.container.isUnlocked)
        XCTAssertNil(fixture.service.criticalSessionFailure)
        XCTAssertNil(fixture.container.startupErrorMessage)
        XCTAssertEqual(try fixture.draftStore.loadDraft(conversationID: conversationID), "Synthetic last unsaved edit")
        fixture.container.lock()
    }

    func testPublishedTrustFailureKeepsTheUnsavedBlockUntilAuthenticatedRepair() async throws {
        let fixture = Fixture(requireBiometrics: false, seedConversation: true, seedPeer: true)
        await fixture.container.unlock()
        let peerID = try XCTUnwrap(fixture.service.trustedPeers.first?.id)
        fixture.peerStore.failSaves = true
        fixture.service.blockPeer(id: peerID)

        XCTAssertFalse(fixture.container.isUnlocked, "The observer must cover the UI synchronously")
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertNotNil(fixture.service.criticalSessionFailure)
        XCTAssertEqual(fixture.service.trustedPeers.first?.trustState, .blocked,
                       "Published willSet must not let suspension erase the unsaved block")
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(fixture.service.trustedPeers.first?.trustState, .blocked)
        XCTAssertEqual(fixture.service.conversations.count, 1)

        fixture.peerStore.failSaves = false
        await fixture.container.unlock()
        XCTAssertTrue(fixture.container.isUnlocked)
        XCTAssertEqual(try fixture.peerStore.loadPeers().first?.trustState, .blocked)
        fixture.container.lock()
    }

    @MainActor
    private final class Fixture {
        let service: ConversationService
        let gate: ControlledBiometricGate
        let container: AppContainer
        let messageStore: CountingPrivacyMessageStore
        let draftStore: FailingPrivacyDraftStore
        let peerStore: FailingPrivacyPeerStore

        init(requireBiometrics: Bool = true, criticalStartupFailure: Bool = false,
             preloadSensitiveState: Bool = true, seedConversation: Bool = false, seedPeer: Bool = false) {
            let signing = Curve25519.Signing.PrivateKey()
            let crypto = CryptoService()
            let identity = LocalIdentity(id: crypto.peerID(publicKeyData: signing.publicKey.rawRepresentation),
                                         displayName: "Synthetic lifecycle tester", keyAgreementPrivateKey: .init(), signingPrivateKey: signing)
            var settings = AppSecurityState.secureDefault
            settings.requireBiometricUnlock = requireBiometrics
            let history = CountingPrivacyMessageStore(seed: seedConversation
                ? [StoredConversation(conversation: Conversation(title: "Synthetic retained note", peerID: nil), messages: [])]
                : [])
            messageStore = history
            let drafts = FailingPrivacyDraftStore()
            let remoteSigning = Curve25519.Signing.PrivateKey()
            let remoteAgreement = Curve25519.KeyAgreement.PrivateKey()
            let peer = TrustedPeer(id: crypto.peerID(publicKeyData: remoteSigning.publicKey.rawRepresentation),
                displayName: "Synthetic remote", keyAgreementPublicKeyBase64: remoteAgreement.publicKey.rawRepresentation.base64EncodedString(),
                signingPublicKeyBase64: remoteSigning.publicKey.rawRepresentation.base64EncodedString(),
                safetyNumber: SafetyNumberV3.make(localSigningPublicKeyData: identity.signingPublicKeyData,
                    localKeyAgreementPublicKeyData: identity.keyAgreementPublicKeyData,
                    remoteSigningPublicKeyData: remoteSigning.publicKey.rawRepresentation,
                    remoteKeyAgreementPublicKeyData: remoteAgreement.publicKey.rawRepresentation),
                trustState: .verified, lastVerifiedAt: Date())
            let peers = FailingPrivacyPeerStore(seed: seedPeer ? [peer] : [])
            draftStore = drafts
            peerStore = peers
            let localService = ConversationService(
                localIdentity: identity, messageStore: history, draftStore: drafts,
                peerTrustStore: peers, settingsStore: MockSecuritySettingsStore(seed: settings),
                relayPacketLedgerStore: MockRelayPacketLedgerStore(), identityManager: MockIdentityManager(localIdentity: identity),
                crypto: crypto, transportCoordinator: MockTransportCoordinator(), forwardSecretStore: InMemoryForwardSecretStore()
            )
            XCTAssertTrue(preloadSensitiveState ? localService.load() : localService.loadSecurityConfiguration())
            let controlledGate = ControlledBiometricGate()
            service = localService
            gate = controlledGate
            container = AppContainer(conversationService: localService, biometricGate: controlledGate,
                                     startupErrorMessage: criticalStartupFailure ? "Synthetic critical startup failure" : nil,
                                     hasCriticalStartupFailure: criticalStartupFailure)
        }
    }
}

@MainActor
private final class CountingPrivacyMessageStore: MessageStoring {
    private var stored: [StoredConversation]
    private(set) var loadCount = 0

    init(seed: [StoredConversation]) { stored = seed }

    func load() throws -> [StoredConversation] {
        loadCount += 1
        return stored
    }

    func save(_ conversations: [StoredConversation]) throws { stored = conversations }
}

@MainActor
private final class FailingPrivacyDraftStore: DraftStoring {
    private var drafts: [UUID: String] = [:]
    var failSaves = false
    private(set) var saveAttempts = 0

    func loadDraft(conversationID: UUID) throws -> String? { drafts[conversationID] }
    func saveDraft(_ draft: String, conversationID: UUID) throws {
        saveAttempts += 1
        if failSaves { throw PrivateChatError.persistenceFailed("Synthetic draft write failure") }
        drafts[conversationID] = draft
    }
    func deleteDraft(conversationID: UUID) throws { drafts.removeValue(forKey: conversationID) }
    func migrateLegacyDraftIfNeeded(conversationID: UUID, legacyValue: String?) throws -> String? {
        drafts[conversationID] ?? legacyValue
    }
}

@MainActor
private final class FailingPrivacyPeerStore: PeerTrustStoring {
    private var peers: [TrustedPeer]
    var failSaves = false

    init(seed: [TrustedPeer]) { peers = seed }
    func loadPeers() throws -> [TrustedPeer] { peers }
    func savePeers(_ peers: [TrustedPeer]) throws {
        if failSaves { throw PrivateChatError.persistenceFailed("Synthetic trust write failure") }
        self.peers = peers
    }
}

/// No LocalAuthentication, networking or user keychain operations occur.
/// Cancellation is intentionally ignored so AppContainer must reject a late
/// system callback using its own request and session generation guards.
@MainActor
private final class ControlledBiometricGate: BiometricGating {
    private(set) var requestCount = 0
    private(set) var cancelCount = 0
    private var pending: [Int: CheckedContinuation<Void, Error>] = [:]
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func unlock(reason: String) async throws {
        requestCount += 1
        let requestID = requestCount
        try await withCheckedThrowingContinuation { continuation in
            pending[requestID] = continuation
            let ready = waiters.filter { $0.count <= requestCount }
            waiters.removeAll { $0.count <= requestCount }
            for waiter in ready { waiter.continuation.resume() }
        }
    }

    func cancel() { cancelCount += 1 }

    func waitForRequest(_ count: Int) async {
        if requestCount >= count { return }
        await withCheckedContinuation { continuation in waiters.append((count, continuation)) }
    }

    func complete(_ requestID: Int, error: Error? = nil) {
        guard let continuation = pending.removeValue(forKey: requestID) else {
            XCTFail("Missing synthetic authentication request")
            return
        }
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume() }
    }
}
