import CryptoKit
import XCTest
@testable import PrivateChat

@MainActor
final class UserSessionPrivacyTests: XCTestCase {
    func testUnlockReceivesMessageWithoutCreatingOrReloadingChatView() async throws {
        let fixture = try Fixture()
        fixture.transport.inbox = [try fixture.packet(body: "automatic incoming")]
        var state = fixture.service.securityState
        state.requireBiometricUnlock = false
        XCTAssertTrue(fixture.service.updateSecurityState(state))
        let container = AppContainer(conversationService: fixture.service,
                                     biometricGate: UnexpectedAutoSyncBiometricGate(), startupErrorMessage: nil)
        defer { container.lock() }
        await container.unlock()
        let deadline = Date().addingTimeInterval(2)
        while (fixture.service.conversations.first?.messages.first?.body != "automatic incoming" || fixture.service.isRelaySyncRunning), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(fixture.service.conversations.first?.messages.first?.body, "automatic incoming")
        XCTAssertEqual(fixture.transport.deletedIDs.count, 1)
        XCTAssertTrue(fixture.service.isRelayAutoPollingActive)
    }

    func testOpeningChatWakesIdleInboxAndLaterMessagesArriveWithoutManualSync() async throws {
        let fixture = try Fixture()
        let conversationID = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        fixture.service.startRelayAutoSyncLoop()
        defer { fixture.service.endUserSession() }
        try await waitUntil { fixture.transport.fetchCount == 1 && !fixture.service.isRelaySyncRunning }
        // Let the first automatic cycle install its idle delay.
        try await Task.sleep(for: .milliseconds(50))
        fixture.transport.inbox = [try fixture.packet(body: "arrived while idle")]
        let token = try XCTUnwrap(fixture.service.beginObservingChat(conversationID: conversationID))
        try await waitUntil { fixture.service.conversations.first?.messages.count == 1 }
        fixture.transport.inbox = [try fixture.packet(body: "arrived in open chat")]
        try await waitUntil(timeout: 7) { fixture.service.conversations.first?.messages.count == 2 && !fixture.service.isRelaySyncRunning }
        XCTAssertEqual(fixture.service.conversations.first?.messages.last?.body, "arrived in open chat")
        XCTAssertEqual(fixture.transport.deletedIDs.count, 2)
        fixture.service.endObservingChat(token)
        XCTAssertEqual(fixture.service.foregroundInboxIntervalSeconds, 15)
    }

    func testChatObserversDoNotMultiplyLoopsAndLockClearsFastCadence() async throws {
        let fixture = try Fixture()
        let id = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        let first = try XCTUnwrap(fixture.service.beginObservingChat(conversationID: id))
        let second = try XCTUnwrap(fixture.service.beginObservingChat(conversationID: id))
        fixture.service.startRelayAutoSyncLoop()
        fixture.service.startRelayAutoSyncLoop()
        try await waitUntil { fixture.transport.fetchCount == 1 }
        fixture.service.endObservingChat(first)
        XCTAssertEqual(fixture.service.foregroundInboxIntervalSeconds, 5)
        fixture.service.endUserSession()
        let fetchesAtLock = fixture.transport.fetchCount
        XCTAssertEqual(fixture.service.foregroundInboxIntervalSeconds, 15)
        XCTAssertFalse(fixture.service.isRelayAutoPollingActive)
        XCTAssertNil(fixture.service.beginObservingChat(conversationID: id))
        fixture.service.endObservingChat(second)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(fixture.transport.fetchCount, fetchesAtLock)
    }

    func testOpeningChatRespectsAutomaticServerBackoff() async throws {
        let fixture = try Fixture()
        let id = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        fixture.transport.fetchFailure = PrivateChatError.relayHTTPError(statusCode: 429, message: nil)
        fixture.service.startRelayAutoSyncLoop()
        defer { fixture.service.endUserSession() }
        try await waitUntil { fixture.service.relayConnectivityStatus.isPaused }
        try await Task.sleep(for: .milliseconds(50))
        _ = fixture.service.beginObservingChat(conversationID: id)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(fixture.transport.fetchCount, 1)
        XCTAssertTrue(fixture.service.relayConnectivityStatus.isPaused)
    }

    func testPaginationReachesValidMessageBehindUnprocessablePageWithoutDiscardingJunk() async throws {
        let fixture = try Fixture()
        let valid = try fixture.packet(body: "valid trusted message behind first page")
        let junk = (0..<50).map { index in
            OutboundTransportPacket(id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index))!,
                senderID: String(repeating: "f", count: 64), recipientID: fixture.alice.id,
                sealedPayloadBase64: valid.sealedPayloadBase64, signatureBase64: valid.signatureBase64,
                createdAt: valid.createdAt, expiresAt: valid.expiresAt)
        }
        fixture.transport.respectInboxLimit = true
        fixture.transport.inbox = junk + [valid]
        await fixture.service.syncRelayInbox()
        XCTAssertTrue(fixture.service.conversations.isEmpty)
        XCTAssertEqual(fixture.service.lastRelaySyncSummary?.rejectedCount, 40)
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.service.conversations.first?.messages.first?.body,
                       "valid trusted message behind first page")
        XCTAssertEqual(fixture.transport.deletedIDs, [valid.id], "Rejected packets must never be ACKed to hide the problem")
        XCTAssertNotNil(fixture.transport.requestedCursors.last!)
    }

    func testOnlyVerifiedContactsArePublishedAndBlockReplacesRelayGrant() async throws {
        let fixture = try Fixture()
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.transport.consents.last?.senderIDs, [fixture.bob.id])
        fixture.service.blockPeer(id: fixture.bob.id)
        try await waitUntil { fixture.transport.consents.last?.senderIDs == [] }
        XCTAssertEqual(fixture.transport.consents.last?.recipientID, fixture.alice.id)
    }

    func testGrantFailureStopsFetchAndSendButPreservesDurableOutbox() async throws {
        let fixture = try Fixture()
        fixture.transport.consentFailure = PrivateChatError.relayHTTPError(statusCode: 503, message: nil)
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.transport.fetchCount, 0)
        fixture.service.resetRelayConnectivityBackoff()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        let accepted = await fixture.service.sendMessage(conversationID: chat, body: "retained offline")
        XCTAssertTrue(accepted)
        XCTAssertEqual(fixture.transport.sentPackets.count, 0)
        XCTAssertEqual(fixture.messages.persisted.first?.messages.first?.body, "retained offline")
    }

    func testConcurrentBlockCannotBeOverwrittenByInFlightOlderGrant() async throws {
        let fixture = try Fixture()
        fixture.transport.suspendFirstConsent = true
        let syncing = Task { await fixture.service.syncRelayInbox() }
        try await waitUntil { fixture.transport.consentBarrier != nil }
        fixture.service.blockPeer(id: fixture.bob.id)
        fixture.transport.consentBarrier?.resume()
        fixture.transport.consentBarrier = nil
        await syncing.value
        try await waitUntil { fixture.transport.consents.last?.senderIDs == [] }
        XCTAssertEqual(fixture.transport.consents.count, 2)
        XCTAssertEqual(fixture.transport.consents.last?.senderIDs, [])
    }

    func testLockDuringGrantDoesNotFetchOrReopenSessionAfterNetworkReturns() async throws {
        let fixture = try Fixture()
        fixture.transport.suspendFirstConsent = true
        let syncing = Task { await fixture.service.syncRelayInbox() }
        try await waitUntil { fixture.transport.consentBarrier != nil }
        fixture.service.endUserSession()
        fixture.transport.consentBarrier?.resume()
        fixture.transport.consentBarrier = nil
        await syncing.value
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertEqual(fixture.transport.fetchCount, 0)
    }

    func testLostSendResponseUsesSamePacketIdentifierOnRetry() async throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        fixture.transport.sendFailure = PrivateChatError.relayConnectionLost
        let accepted = await fixture.service.sendMessage(conversationID: chat, body: "same durable message")
        XCTAssertTrue(accepted)
        fixture.transport.sendFailure = nil
        fixture.service.resetRelayConnectivityBackoff()
        await fixture.service.retryPendingOutboundMessages()
        XCTAssertEqual(fixture.transport.sentPackets.count, 2)
        XCTAssertEqual(fixture.transport.sentPackets[0].id, fixture.transport.sentPackets[1].id)
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 1)
    }

    func testFailedReceiptKeepsPacketUntilRetryAndDoesNotDuplicateLocalMessage() async throws {
        let fixture = try Fixture()
        let incoming = try fixture.packet(body: "persist before receipt")
        fixture.transport.inbox = [incoming]
        fixture.transport.sendFailure = PrivateChatError.relayHTTPError(statusCode: 503, message: nil)
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 1)
        XCTAssertTrue(fixture.transport.deletedIDs.isEmpty)
        XCTAssertTrue(fixture.service.relayConnectivityStatus.isPaused)
        fixture.transport.sendFailure = nil
        fixture.service.resetRelayConnectivityBackoff()
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 1)
        XCTAssertEqual(fixture.transport.deletedIDs, [incoming.id])
        XCTAssertEqual(fixture.transport.sentPackets.count, 2)
        XCTAssertEqual(fixture.transport.sentPackets[0].id, fixture.transport.sentPackets[1].id)
    }

    func testACKRateLimitStopsBatchAndBackoffWithoutLosingLaterMessages() async throws {
        let fixture = try Fixture()
        fixture.transport.inbox = [try fixture.packet(body: "first"), try fixture.packet(body: "second")]
        fixture.transport.deleteFailure = PrivateChatError.relayHTTPError(statusCode: 429, message: nil)
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 1)
        XCTAssertTrue(fixture.service.relayConnectivityStatus.isPaused)
        let requests = fixture.transport.fetchCount
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.transport.fetchCount, requests)
        fixture.transport.deleteFailure = nil
        fixture.service.resetRelayConnectivityBackoff()
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 2)
    }

    func testSuccessfulRelayDeleteInterruptedByLockResumesCleanupWithoutInboxOriginal() async throws {
        let fixture = try Fixture()
        let packet = try fixture.packet(body: "delete accepted before lock")
        fixture.transport.inbox = [packet]
        fixture.transport.onDelete = { packetID in
            fixture.transport.inbox.removeAll { $0.id == packetID }
            fixture.service.suspendSensitiveState()
        }
        defer { fixture.transport.onDelete = nil }
        await fixture.service.syncRelayInbox()
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertEqual(fixture.transport.deletedIDs, [packet.id])
        XCTAssertTrue(fixture.transport.inbox.isEmpty)
        let pending = try journalState(of: fixture)
        XCTAssertNotNil(pending.inbound[packet.id.uuidString.lowercased()]?.acknowledgementRequestedAt)
        XCTAssertEqual(pending.outbound.values.filter { $0.kind == .deliveryReceipt }.count, 1)

        fixture.transport.onDelete = nil
        fixture.transport.deleteResult = false
        XCTAssertTrue(fixture.service.prepareUserSession())
        let fetches = fixture.transport.fetchCount
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.transport.deleteAttempts, [packet.id, packet.id])
        XCTAssertEqual(fixture.transport.fetchCount, fetches + 1)
        XCTAssertEqual(fixture.transport.sentPackets.count, 1, "Resuming DELETE must not resend a completed receipt")
        XCTAssertTrue(try journalState(of: fixture).inbound.isEmpty)
        XCTAssertTrue(try journalState(of: fixture).outbound.isEmpty)
        XCTAssertEqual(fixture.service.lastRelaySyncSummary?.deletedCount, 1)
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 1)
    }

    func testLostDeleteResponseResumesFromIntentWhenRelayInboxIsEmpty() async throws {
        let fixture = try Fixture()
        let packet = try fixture.packet(body: "response lost after server deletion")
        fixture.transport.inbox = [packet]
        fixture.transport.onDelete = { packetID in fixture.transport.inbox.removeAll { $0.id == packetID } }
        defer { fixture.transport.onDelete = nil }
        fixture.transport.deleteResponseFailure = PrivateChatError.relayConnectionLost
        await fixture.service.syncRelayInbox()
        XCTAssertTrue(fixture.transport.inbox.isEmpty)
        XCTAssertTrue(fixture.service.relayConnectivityStatus.isPaused)
        XCTAssertNotNil(try journalState(of: fixture).inbound[packet.id.uuidString.lowercased()]?.acknowledgementRequestedAt)

        fixture.transport.deleteResponseFailure = nil
        fixture.transport.deleteResult = false
        fixture.service.resetRelayConnectivityBackoff()
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.transport.deleteAttempts, [packet.id, packet.id])
        XCTAssertTrue(try journalState(of: fixture).inbound.isEmpty)
        XCTAssertTrue(try journalState(of: fixture).outbound.isEmpty)
        XCTAssertEqual(fixture.transport.sentPackets.count, 1)
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 1)
    }

    func testAcknowledgementResumeRetainsJournalAndReceiptOnAuthenticationAndNetworkErrors() async throws {
        let failures: [PrivateChatError] = [
            .relayHTTPError(statusCode: 401, message: nil),
            .relayHTTPError(statusCode: 403, message: nil),
            .relayConnectionLost
        ]
        for failure in failures {
            let fixture = try Fixture()
            let packet = try fixture.packet(body: "must not clean up an unconfirmed DELETE")
            fixture.transport.inbox = [packet]
            fixture.transport.deleteFailure = PrivateChatError.relayConnectionLost
            await fixture.service.syncRelayInbox()
            let before = try XCTUnwrap(fixture.aliceOlm.storage.data)
            XCTAssertNotNil(try journalState(of: fixture).inbound[packet.id.uuidString.lowercased()]?.acknowledgementRequestedAt)
            fixture.transport.inbox = []
            fixture.transport.deleteFailure = failure
            fixture.service.resetRelayConnectivityBackoff()
            let fetches = fixture.transport.fetchCount
            await fixture.service.syncRelayInbox()
            XCTAssertEqual(fixture.transport.fetchCount, fetches, "Resume must finish before another inbox fetch")
            XCTAssertEqual(fixture.transport.deleteAttempts, [packet.id, packet.id])
            XCTAssertTrue(fixture.transport.deletedIDs.isEmpty)
            XCTAssertEqual(fixture.aliceOlm.storage.data, before, "Failed DELETE must preserve the exact journal and receipt ciphertext")
            XCTAssertEqual(fixture.service.lastRelaySyncSummary?.acknowledgementFailureCount, 1)
        }
    }

    func testExpiredOutgoingContentIsRetainedWithoutSilentNewDeliveryWindow() async throws {
        let fixture = try Fixture(oldMessage: true, outgoingMessage: true)
        let chat = try XCTUnwrap(fixture.service.conversations.first)
        await fixture.service.retryMessage(messageID: chat.messages[0].id, conversationID: chat.id)
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 1)
        XCTAssertTrue(fixture.service.lastErrorMessage?.contains("abgelaufen") == true)
    }

    func testPushConfigurationRequiresUnlockedSessionAndDoesNotSendChatContent() async throws {
        let fixture = try Fixture()
        let routingToken = String(repeating: "a", count: 64)
        let configured = await fixture.service.configureNeutralPush(enabled: true, token: routingToken)
        XCTAssertTrue(configured)
        XCTAssertEqual(fixture.transport.pushUpdates.count, 1)
        XCTAssertEqual(fixture.transport.pushUpdates.first?.token, routingToken)
        fixture.service.endUserSession()
        let locked = await fixture.service.configureNeutralPush(enabled: false, token: nil)
        XCTAssertFalse(locked)
        XCTAssertEqual(fixture.transport.pushUpdates.count, 1)
    }

    func testLockDuringPrekeyClaimCannotSendLateCiphertextAndRetryKeepsClaimID() async throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        fixture.transport.suspendFirstClaim = true
        let sending = Task { await fixture.service.sendMessage(conversationID: chat, body: "kept through key request") }
        try await waitUntil { fixture.transport.claimBarrier != nil }
        fixture.service.endUserSession()
        XCTAssertTrue(fixture.service.beginUserSession())
        fixture.transport.claimBarrier?.resume(); fixture.transport.claimBarrier = nil
        _ = await sending.value
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        await fixture.service.retryPendingOutboundMessages()
        XCTAssertEqual(fixture.transport.sentPackets.count, 1)
        XCTAssertEqual(fixture.transport.sentPackets.first?.protocolVersion, 4)
        XCTAssertEqual(fixture.transport.claimIDs.count, 2)
        XCTAssertEqual(fixture.transport.claimIDs.first, fixture.transport.claimIDs.last)
    }

    func testNewClientRejectsSignedHistoricalProtocolWithoutAcknowledgingOrAppending() async throws {
        let fixture = try Fixture(), current = try fixture.packet(body: "must not downgrade")
        let unsigned = OutboundTransportPacket(protocolVersion: 2, id: current.id, senderID: current.senderID, recipientID: current.recipientID,
            sealedPayloadBase64: current.sealedPayloadBase64, signatureBase64: "pending", createdAt: current.createdAt, expiresAt: current.expiresAt)
        let old = OutboundTransportPacket(protocolVersion: 2, id: current.id, senderID: current.senderID, recipientID: current.recipientID,
            sealedPayloadBase64: current.sealedPayloadBase64, signatureBase64: try fixture.bob.signingPrivateKey.signature(for: unsigned.authenticatedData).base64EncodedString(), createdAt: current.createdAt, expiresAt: current.expiresAt)
        fixture.transport.inbox = [old]
        let before = fixture.aliceOlm.storage.data
        await fixture.service.syncRelayInbox()
        XCTAssertTrue(fixture.service.conversations.isEmpty)
        XCTAssertTrue(fixture.transport.deletedIDs.isEmpty)
        XCTAssertEqual(fixture.service.lastRelaySyncSummary?.rejectedCount, 1)
        XCTAssertEqual(before, fixture.aliceOlm.storage.data)
    }

    func testExplicitServerRetryAfterControlsServicePause() async throws {
        let fixture = try Fixture()
        fixture.transport.fetchFailure = PrivateChatError.relayBackoff(statusCode: 429, retryAfterSeconds: 120, message: "device_rate_limit")
        await fixture.service.syncRelayInbox()
        XCTAssertTrue(fixture.service.relayConnectivityStatus.isPaused)
        XCTAssertGreaterThanOrEqual(fixture.service.relayConnectivityStatus.remainingPauseSeconds, 119)
        XCTAssertLessThanOrEqual(fixture.service.relayConnectivityStatus.remainingPauseSeconds, 120)
    }

    private func waitUntil(timeout: TimeInterval = 2, _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(predicate(), "Automatic inbox update did not complete before deadline")
    }

    func testRateLimitAndServerFailureBackoffPreserveOutboxAndDoNotRetryImmediately() async throws {
        for status in [429, 503] {
            let fixture = try Fixture()
            let id = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
            fixture.transport.sendFailure = PrivateChatError.relayHTTPError(statusCode: status, message: nil)
            let first = await fixture.service.sendMessage(conversationID: id, body: "keep durable")
            XCTAssertTrue(first)
            XCTAssertTrue(fixture.service.relayConnectivityStatus.isPaused)
            XCTAssertEqual(fixture.transport.sentPackets.count, 1)
            await fixture.service.retryPendingOutboundMessages()
            XCTAssertEqual(fixture.transport.sentPackets.count, 1, "Backoff must prevent blind retry")
            let second = await fixture.service.sendMessage(conversationID: id, body: "new queued message")
            XCTAssertTrue(second)
            XCTAssertEqual(fixture.transport.sentPackets.count, 1, "New content may queue but must respect backoff")
            XCTAssertEqual(fixture.messages.persisted.first?.messages.count, 2)
            XCTAssertEqual(fixture.service.conversations.first?.messages.last?.status, .queued)
        }
    }
    func testUnsupportedControlCharactersAreRejectedBeforeQueueingOrTransport() async throws {
        let fixture = try Fixture()
        let id = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        let accepted = await fixture.service.sendAttachment(conversationID: id, body: "caption\u{0001}", data: Data([1, 2]), kind: .document, fileName: "fixture.bin", mimeType: "application/octet-stream")
        XCTAssertFalse(accepted)
        XCTAssertTrue(fixture.service.conversations.first?.messages.isEmpty == true)
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        XCTAssertNotNil(fixture.service.lastErrorMessage)
    }
    func testLockedServiceRefusesSensitiveActionsAndNetworkCalls() async throws {
        let fixture = try Fixture()
        fixture.service.endUserSession()
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertNil(fixture.service.createConversation(title: "Locked", peerID: fixture.bob.id))
        XCTAssertNil(fixture.service.createSoloTestConversation())
        let sent = await fixture.service.sendMessage(conversationID: UUID(), body: "private")
        XCTAssertFalse(sent)
        XCTAssertFalse(fixture.service.importPeer(from: "invalid"))
        XCTAssertFalse(fixture.service.verifyPeer(id: fixture.bob.id))
        let enabled = await fixture.service.enablePrivateRoomRelay()
        XCTAssertFalse(enabled)
        XCTAssertThrowsError(try fixture.service.makeLocalPairingCode())
        XCTAssertEqual(fixture.service.loadDraft(conversationID: UUID(), legacyUserDefaultsValue: "old-plain-draft"), "")
        await fixture.service.syncRelayInbox()
        await fixture.service.checkRelayHealth()
        await fixture.service.fetchRelayStats()
        XCTAssertEqual(fixture.transport.fetchCount, 0)
        XCTAssertEqual(fixture.transport.healthCount, 0)
        XCTAssertEqual(fixture.transport.statsCount, 0)
        XCTAssertEqual(fixture.transport.enrollmentCount, 0)
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        XCTAssertTrue(fixture.service.conversations.isEmpty)
    }

    func testLateFetchCannotProcessOrAcknowledgeAfterLockAndNewUnlock() async throws {
        let fixture = try Fixture()
        fixture.transport.inbox = [try fixture.packet(body: "confidential incoming")]
        let oldID = fixture.service.currentUserSessionID
        fixture.transport.onFetch = {
            fixture.service.endUserSession()
            XCTAssertTrue(fixture.service.beginUserSession())
        }
        await fixture.service.syncRelayInbox()
        XCTAssertFalse(fixture.service.isCurrentUserSession(oldID))
        XCTAssertTrue(fixture.service.conversations.isEmpty)
        XCTAssertTrue(fixture.transport.deletedIDs.isEmpty)
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        XCTAssertNil(fixture.service.lastRelaySyncSummary)

        fixture.transport.onFetch = nil
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.service.conversations.first?.messages.first?.body, "confidential incoming")
        XCTAssertEqual(fixture.transport.deletedIDs.count, 1)
    }

    func testLockDuringReceiptStopsFurtherAcknowledgementAndSuccessPublishing() async throws {
        let fixture = try Fixture()
        fixture.transport.inbox = [try fixture.packet(body: "already durable")]
        fixture.transport.onSend = {
            fixture.service.endUserSession()
            XCTAssertTrue(fixture.service.beginUserSession())
        }
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.messages.persisted.first?.messages.first?.body, "already durable")
        XCTAssertEqual(fixture.transport.sentPackets.count, 1, "An already handed-off request cannot be withdrawn")
        XCTAssertTrue(fixture.transport.deletedIDs.isEmpty, "No new ACK is allowed after the session changed")
        XCTAssertNil(fixture.service.lastRelaySyncSummary)
    }

    func testAttachmentSendStopsAfterFirstChunkWhenSessionChanges() async throws {
        let fixture = try Fixture()
        let conversationID = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        let originalSessionID = try XCTUnwrap(fixture.service.currentUserSessionID)
        fixture.transport.onSend = {
            fixture.service.endUserSession()
            XCTAssertTrue(Task.isCancelled, "Lock must cancel the service-owned delivery task")
            XCTAssertFalse(fixture.service.beginUserSession(), "Cancelled delivery work must not reopen a user session")
            let unlock = Task { @MainActor in fixture.service.beginUserSession() }
            let didUnlock = await unlock.value
            XCTAssertTrue(didUnlock, "A separate authenticated UI task can open the next session")
            XCTAssertNotEqual(fixture.service.currentUserSessionID, originalSessionID)
        }
        let accepted = await fixture.service.sendAttachment(
            conversationID: conversationID, body: "test caption", data: Data(repeating: 7, count: 150_000),
            kind: .document, fileName: "test.bin", mimeType: "application/octet-stream"
        )
        XCTAssertFalse(accepted, "Stale UI work must not publish a success to its old view")
        XCTAssertEqual(fixture.transport.sentPackets.count, 1)
        XCTAssertEqual(fixture.service.conversations.first?.messages.first?.status, .queued)
    }

    func testLateEnrollmentDoesNotPublishConnectedState() async throws {
        let fixture = try Fixture()
        fixture.transport.onEnroll = {
            fixture.service.endUserSession()
            XCTAssertTrue(fixture.service.beginUserSession())
        }
        let enrolled = await fixture.service.enrollLocalPeerIfNeeded()
        XCTAssertFalse(enrolled)
        XCTAssertNotEqual(fixture.service.lastRelayHealthMessage, "PrivateRoom ist verbunden.")
    }

    func testDeletionAndRetentionDoNotReclaimFilesWhenDatabaseCommitFails() throws {
        let attachment = ChatAttachment(id: UUID(), kind: .image, fileName: "photo.jpg", mimeType: "image/jpeg", byteCount: 4)
        let fixture = try Fixture(attachment: attachment, oldMessage: true)
        let conversationID = try XCTUnwrap(fixture.service.conversations.first?.id)
        let messageID = try XCTUnwrap(fixture.service.conversations.first?.messages.first?.id)
        fixture.messages.failSaves = true
        fixture.service.deleteMessage(messageID: messageID, conversationID: conversationID)
        fixture.service.clearConversationMessages(id: conversationID)
        fixture.service.deleteConversation(id: conversationID)
        fixture.service.purgeExpiredLocalMessages()
        XCTAssertEqual(fixture.service.conversations, fixture.messages.persisted)
        XCTAssertEqual(fixture.service.conversations.first?.messages.count, 1)
        XCTAssertTrue(fixture.attachments.deletedIDs.isEmpty)
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingAttachmentDeletions.isEmpty)
        XCTAssertEqual(try fixture.attachments.loadAttachment(id: attachment.id), Data([1, 2, 3, 4]))
        XCTAssertNil(fixture.service.lastLocalRetentionSummary)
    }

    func testAttachmentDeletionFailureRemainsJournaledAndRetriesAfterUnlock() throws {
        let attachment = ChatAttachment(id: UUID(), kind: .image, fileName: "retry.jpg", mimeType: "image/jpeg", byteCount: 4)
        let fixture = try Fixture(attachment: attachment)
        let chat = try XCTUnwrap(fixture.service.conversations.first)
        let message = try XCTUnwrap(chat.messages.first)
        fixture.attachments.failDeletions = true
        fixture.service.deleteMessage(messageID: message.id, conversationID: chat.id)
        XCTAssertTrue(fixture.messages.persisted.first?.messages.isEmpty == true)
        XCTAssertEqual(try fixture.messages.loadSnapshot().pendingAttachmentDeletions, [attachment.id])
        XCTAssertNotNil(fixture.attachments.data[attachment.id])
        XCTAssertTrue(fixture.service.lastErrorMessage?.contains("Anhangsdatei") == true)

        fixture.service.suspendSensitiveState()
        fixture.attachments.failDeletions = false
        XCTAssertTrue(fixture.service.loadSecurityConfiguration())
        XCTAssertEqual(fixture.attachments.deletionAttempts.count, 1, "Configuration loading must not touch private files")
        XCTAssertTrue(fixture.service.prepareUserSession())
        XCTAssertNil(fixture.attachments.data[attachment.id])
        XCTAssertEqual(fixture.attachments.deletionAttempts, [attachment.id, attachment.id])
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingAttachmentDeletions.isEmpty)
    }

    func testCrashAfterHistoryCommitRetriesJournaledAttachmentCleanupOnAuthenticatedLoad() throws {
        let attachment = ChatAttachment(id: UUID(), kind: .document, fileName: "crash.bin", mimeType: "application/octet-stream", byteCount: 4)
        let fixture = try Fixture(attachment: attachment)
        var committed = try fixture.messages.loadSnapshot()
        committed.conversations.removeAll()
        committed.pendingAttachmentDeletions.insert(attachment.id)
        // Simulate process termination after the atomic history commit but
        // before any filesystem cleanup could run.
        try fixture.messages.saveSnapshot(committed)
        fixture.service.suspendSensitiveState()
        XCTAssertTrue(fixture.attachments.deletionAttempts.isEmpty)
        XCTAssertNotNil(fixture.attachments.data[attachment.id])
        XCTAssertTrue(fixture.service.loadSecurityConfiguration())
        XCTAssertTrue(fixture.attachments.deletionAttempts.isEmpty)
        XCTAssertTrue(fixture.service.prepareUserSession())
        XCTAssertTrue(fixture.service.conversations.isEmpty)
        XCTAssertNil(fixture.attachments.data[attachment.id])
        XCTAssertEqual(fixture.attachments.deletionAttempts, [attachment.id])
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingAttachmentDeletions.isEmpty)
    }

    func testDeletedFileCleanupIsIdempotentWhenJournalRetirementFailed() throws {
        let attachment = ChatAttachment(id: UUID(), kind: .image, fileName: "removed.jpg", mimeType: "image/jpeg", byteCount: 4)
        let fixture = try Fixture(attachment: attachment)
        let chat = try XCTUnwrap(fixture.service.conversations.first)
        let message = try XCTUnwrap(chat.messages.first)
        let messageStore = fixture.messages
        fixture.attachments.afterDelete = { messageStore.failSaves = true }
        fixture.service.deleteMessage(messageID: message.id, conversationID: chat.id)
        XCTAssertNil(fixture.attachments.data[attachment.id])
        XCTAssertEqual(try fixture.messages.loadSnapshot().pendingAttachmentDeletions, [attachment.id])
        XCTAssertTrue(fixture.service.lastErrorMessage?.contains("Bestätigung der lokalen Anhangsbereinigung") == true)

        fixture.attachments.afterDelete = nil
        fixture.messages.failSaves = false
        fixture.service.suspendSensitiveState()
        XCTAssertTrue(fixture.service.prepareUserSession())
        XCTAssertEqual(fixture.attachments.deletionAttempts, [attachment.id, attachment.id])
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingAttachmentDeletions.isEmpty)
        XCTAssertTrue(fixture.messages.persisted.first?.messages.isEmpty == true)
    }

    func testSharedAttachmentIsOnlyDeletedWhenLastHistoryReferenceIsRemoved() throws {
        let attachment = ChatAttachment(id: UUID(), kind: .image, fileName: "shared.jpg", mimeType: "image/jpeg", byteCount: 4)
        let fixture = try Fixture(attachment: attachment)
        let first = try XCTUnwrap(fixture.service.conversations.first)
        let firstMessage = try XCTUnwrap(first.messages.first)
        let second = Conversation(title: "Second owner", peerID: fixture.bob.id)
        let secondMessage = ChatMessage(conversationID: second.id, senderID: fixture.bob.id,
            recipientID: fixture.alice.id, body: "same local attachment", status: .delivered,
            isIncoming: true, attachment: attachment)
        var snapshot = try fixture.messages.loadSnapshot()
        snapshot.conversations.append(StoredConversation(conversation: second, messages: [secondMessage]))
        try fixture.messages.saveSnapshot(snapshot)
        XCTAssertTrue(fixture.service.load())
        fixture.service.deleteMessage(messageID: firstMessage.id, conversationID: first.id)
        XCTAssertTrue(fixture.attachments.deletionAttempts.isEmpty)
        XCTAssertNotNil(fixture.attachments.data[attachment.id])
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingAttachmentDeletions.isEmpty)
        fixture.service.deleteMessage(messageID: secondMessage.id, conversationID: second.id)
        XCTAssertEqual(fixture.attachments.deletionAttempts, [attachment.id])
        XCTAssertNil(fixture.attachments.data[attachment.id])
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingAttachmentDeletions.isEmpty)
    }

    func testEveryHistoryDeletionPathCommitsAttachmentIntentBeforeFilesystemCleanup() throws {
        enum Deletion: CaseIterable { case message, history, conversation, contact, retention }
        for deletion in Deletion.allCases {
            let attachment = ChatAttachment(id: UUID(), kind: .image, fileName: "owned.jpg", mimeType: "image/jpeg", byteCount: 4)
            let fixture = try Fixture(attachment: attachment, oldMessage: deletion == .retention)
            let chat = try XCTUnwrap(fixture.service.conversations.first)
            let message = try XCTUnwrap(chat.messages.first)
            let messageStore = fixture.messages
            fixture.attachments.failDeletions = true
            fixture.attachments.onDeleteAttempt = { id in
                let committed = try? messageStore.loadSnapshot()
                XCTAssertEqual(committed?.pendingAttachmentDeletions, [id])
                XCTAssertTrue(committed?.conversations.allSatisfy { $0.messages.isEmpty } == true)
            }
            switch deletion {
            case .message: fixture.service.deleteMessage(messageID: message.id, conversationID: chat.id)
            case .history: fixture.service.clearConversationMessages(id: chat.id)
            case .conversation: fixture.service.deleteConversation(id: chat.id)
            case .contact: fixture.service.deletePeer(id: fixture.bob.id)
            case .retention: fixture.service.purgeExpiredLocalMessages()
            }
            XCTAssertEqual(fixture.attachments.deletionAttempts, [attachment.id])
            XCTAssertEqual(try fixture.messages.loadSnapshot().pendingAttachmentDeletions, [attachment.id])
            XCTAssertNotNil(fixture.attachments.data[attachment.id])
            XCTAssertTrue(fixture.service.lastErrorMessage?.contains("Anhangsdatei") == true,
                          "\(deletion): \(fixture.service.lastErrorMessage ?? "Missing cleanup error")")
        }
    }

    func testFailedBlockClosesSessionAndRecoveryPersistsTheBlockBeforeReopening() throws {
        let fixture = try Fixture()
        fixture.peers.failSaves = true
        fixture.service.blockPeer(id: fixture.bob.id)
        XCTAssertEqual(fixture.service.trustedPeers.first?.trustState, .blocked)
        XCTAssertNotNil(fixture.service.criticalSessionFailure)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertFalse(fixture.service.beginUserSession())
        fixture.peers.failSaves = false
        XCTAssertTrue(fixture.service.beginUserSession())
        XCTAssertEqual(fixture.peers.persisted.first?.trustState, .blocked)
        XCTAssertNil(fixture.service.criticalSessionFailure)
    }

    func testFailedPeerDeletionRollsBackTrustAndPreservesHistoryAndPhotos() throws {
        let attachment = ChatAttachment(id: UUID(), kind: .image, fileName: "photo.jpg", mimeType: "image/jpeg", byteCount: 4)
        let fixture = try Fixture(attachment: attachment)
        fixture.messages.failSaves = true
        fixture.service.deletePeer(id: fixture.bob.id)
        XCTAssertEqual(fixture.peers.persisted.count, 1)
        XCTAssertEqual(fixture.service.trustedPeers.count, 1)
        XCTAssertEqual(fixture.service.conversations, fixture.messages.persisted)
        XCTAssertTrue(fixture.attachments.deletedIDs.isEmpty)
    }

    func testUndurableDeliveryReceiptIsNotAcknowledged() async throws {
        let fixture = try Fixture(outgoingMessage: true)
        let message = try XCTUnwrap(fixture.service.conversations.first?.messages.first)
        fixture.transport.inbox = [try fixture.packet(kind: .deliveryReceipt, body: nil, deliveredMessageID: message.id)]
        fixture.messages.failSaves = true
        await fixture.service.syncRelayInbox()
        XCTAssertTrue(fixture.transport.deletedIDs.isEmpty)
        XCTAssertEqual(fixture.service.conversations.first?.messages.first?.status, .sentToRelay)
        XCTAssertEqual(fixture.service.lastRelaySyncSummary?.rejectedCount, 1)
    }

    func testDurablePeerDeletionIntentSurvivesTrustWriteFailureAndRepairsBeforeUnlock() throws {
        let fixture = try Fixture(outgoingMessage: true)
        let chat = try XCTUnwrap(fixture.service.conversations.first)
        let message = try XCTUnwrap(chat.messages.first)
        XCTAssertTrue(fixture.service.saveDraft("deleted contact draft", conversationID: chat.id))
        fixture.peers.failSaves = true
        fixture.service.deletePeer(id: fixture.bob.id)
        XCTAssertTrue(fixture.messages.persisted.isEmpty, "The deletion decision is already durable")
        XCTAssertEqual(fixture.peers.persisted.count, 1, "The failed trust-store write must be retried")
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertNotNil(fixture.service.criticalSessionFailure)
        let pending = try fixture.messages.loadSnapshot()
        XCTAssertEqual(pending.pendingPeerCryptoDeletions, [fixture.bob.id])
        XCTAssertEqual(pending.pendingMessageCryptoDeletions, [MessageCryptoDeletion(messageID: message.id, peerID: fixture.bob.id)])
        XCTAssertFalse(fixture.service.prepareUserSession())
        fixture.peers.failSaves = false
        XCTAssertTrue(fixture.service.prepareUserSession())
        XCTAssertTrue(fixture.peers.persisted.isEmpty)
        XCTAssertTrue(fixture.service.trustedPeers.isEmpty)
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingPeerCryptoDeletions.isEmpty)
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingMessageCryptoDeletions.isEmpty)
        XCTAssertNil(fixture.drafts.values[chat.id])
        XCTAssertNil(fixture.service.criticalSessionFailure)
    }

    func testRestartCompletesJournaledCiphertextDeletionBeforeOpeningSession() throws {
        struct CachedPacket: Decodable { let messageID: UUID }
        struct CachedState: Decodable { let outbound: [String: CachedPacket] }
        let fixture = try Fixture()
        let messageID = UUID()
        let payload = TransportMessagePayload(version: 3, kind: .message, messageID: messageID,
            conversationID: UUID(), senderID: fixture.alice.id, recipientID: fixture.bob.id,
            body: "deleted before process stopped", createdAt: Date(), deliveredMessageID: nil)
        _ = try fixture.aliceOlm.packet(to: fixture.bobOlm, payload: payload)
        let before = try DateCoding.makeDecoder().decode(CachedState.self, from: XCTUnwrap(fixture.aliceOlm.storage.data))
        XCTAssertEqual(Set(before.outbound.values.map(\.messageID)), [messageID])
        var snapshot = try fixture.messages.loadSnapshot()
        snapshot.pendingMessageCryptoDeletions.insert(MessageCryptoDeletion(messageID: messageID, peerID: fixture.bob.id))
        try fixture.messages.saveSnapshot(snapshot)
        fixture.service.suspendSensitiveState()
        XCTAssertTrue(fixture.service.prepareUserSession())
        let after = try DateCoding.makeDecoder().decode(CachedState.self, from: XCTUnwrap(fixture.aliceOlm.storage.data))
        XCTAssertTrue(after.outbound.isEmpty)
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingMessageCryptoDeletions.isEmpty)
        XCTAssertTrue(fixture.service.conversations.isEmpty)
    }

    func testDurableEnqueueReturnsBeforeNetworkAndCallerCancellationDoesNotOwnDelivery() async throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        fixture.transport.suspendFirstClaim = true
        let caller = Task { await fixture.service.sendMessage(conversationID: chat, body: "navigation-safe") }
        defer {
            fixture.transport.claimBarrier?.resume()
            fixture.transport.claimBarrier = nil
            fixture.service.endUserSession()
        }
        try await waitUntil { fixture.transport.claimBarrier != nil }
        XCTAssertEqual(fixture.messages.persisted.first?.messages.first?.body, "navigation-safe")
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        caller.cancel()
        fixture.transport.claimBarrier?.resume()
        fixture.transport.claimBarrier = nil
        let callerAccepted = await caller.value
        XCTAssertFalse(callerAccepted, "The cancelled caller cannot update its stale view")
        XCTAssertEqual(fixture.transport.sentPackets.count, 1, "A navigation task must not cancel service-owned delivery")
        XCTAssertEqual(fixture.service.conversations.first?.messages.first?.status, .sentToRelay)
    }

    func testEnqueueAcceptsSecondMessageWhileFirstNetworkAttemptIsSuspended() async throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        fixture.transport.suspendFirstClaim = true
        defer {
            fixture.transport.claimBarrier?.resume()
            fixture.transport.claimBarrier = nil
            fixture.service.endUserSession()
        }
        XCTAssertTrue(fixture.service.enqueueMessage(conversationID: chat, body: "first"))
        XCTAssertEqual(fixture.messages.persisted.first?.messages.count, 1)
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        try await waitUntil { fixture.transport.claimBarrier != nil }
        XCTAssertTrue(fixture.service.enqueueMessage(conversationID: chat, body: "second"))
        XCTAssertEqual(fixture.messages.persisted.first?.messages.count, 2)
        fixture.transport.claimBarrier?.resume()
        fixture.transport.claimBarrier = nil
        try await waitUntil(timeout: 4) {
            fixture.service.conversations.first?.messages.allSatisfy { $0.status == .sentToRelay } == true
        }
        XCTAssertEqual(fixture.transport.sentPackets.count, 2)
    }

    func testDeletingQueuedMessageCancelsItsServiceOwnedAttempt() async throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        fixture.transport.suspendFirstClaim = true
        let caller = Task { await fixture.service.sendMessage(conversationID: chat, body: "deleted before network delivery") }
        defer {
            fixture.transport.claimBarrier?.resume()
            fixture.transport.claimBarrier = nil
            fixture.service.endUserSession()
        }
        try await waitUntil { fixture.transport.claimBarrier != nil }
        let message = try XCTUnwrap(fixture.service.conversations.first?.messages.first)
        fixture.service.deleteMessage(messageID: message.id, conversationID: chat)
        fixture.transport.claimBarrier?.resume()
        fixture.transport.claimBarrier = nil
        _ = await caller.value
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        XCTAssertTrue(fixture.messages.persisted.first?.messages.isEmpty == true)
    }

    func testDeletedIncomingMessageDoesNotReturnAfterReceiptFailureAndStoreReload() async throws {
        let fixture = try Fixture()
        let packet = try fixture.packet(body: "delete while receipt is pending")
        fixture.transport.inbox = [packet]
        fixture.transport.sendFailure = PrivateChatError.relayConnectionLost
        await fixture.service.syncRelayInbox()
        let chat = try XCTUnwrap(fixture.service.conversations.first)
        let message = try XCTUnwrap(chat.messages.first)
        fixture.service.deleteMessage(messageID: message.id, conversationID: chat.id)
        XCTAssertEqual(try fixture.messages.loadSnapshot().deletionTombstones.count, 1)
        XCTAssertTrue(fixture.service.load(), "Reload must retain the durable deletion decision")
        fixture.transport.sendFailure = nil
        fixture.service.resetRelayConnectivityBackoff()
        await fixture.service.syncRelayInbox()
        XCTAssertEqual(fixture.service.conversations.flatMap(\.messages).count, 0)
        XCTAssertEqual(fixture.transport.deletedIDs, [packet.id])
    }

    func testDeletedConversationDoesNotReturnAfterPendingReceiptRetry() async throws {
        let fixture = try Fixture()
        let packet = try fixture.packet(body: "delete entire chat")
        fixture.transport.inbox = [packet]
        fixture.transport.sendFailure = PrivateChatError.relayConnectionLost
        await fixture.service.syncRelayInbox()
        let chat = try XCTUnwrap(fixture.service.conversations.first)
        fixture.service.deleteConversation(id: chat.id)
        XCTAssertTrue(fixture.service.load())
        fixture.transport.sendFailure = nil
        fixture.service.resetRelayConnectivityBackoff()
        await fixture.service.syncRelayInbox()
        XCTAssertTrue(fixture.service.conversations.isEmpty)
        XCTAssertEqual(fixture.transport.deletedIDs, [packet.id])
    }

    func testFailedDeletionDoesNotPersistTombstoneOrDiscardVisibleHistory() async throws {
        let fixture = try Fixture()
        fixture.transport.inbox = [try fixture.packet(body: "must remain if local delete fails")]
        fixture.transport.sendFailure = PrivateChatError.relayConnectionLost
        await fixture.service.syncRelayInbox()
        let chat = try XCTUnwrap(fixture.service.conversations.first)
        let message = try XCTUnwrap(chat.messages.first)
        fixture.messages.failSaves = true
        fixture.service.deleteMessage(messageID: message.id, conversationID: chat.id)
        XCTAssertEqual(fixture.service.conversations.first?.messages.first?.id, message.id)
        XCTAssertTrue(try fixture.messages.loadSnapshot().deletionTombstones.isEmpty)
    }

    func testStagedDraftIsFlushedBeforeLockAndLatestValueWins() throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Notes", peerID: nil))
        let revision = try XCTUnwrap(fixture.service.draftRevision(conversationID: chat))
        XCTAssertTrue(fixture.service.stageDraft("fir", conversationID: chat, expectedRevision: revision))
        XCTAssertTrue(fixture.service.stageDraft("first complete line", conversationID: chat, expectedRevision: revision))
        XCTAssertEqual(fixture.drafts.saveCount, 0, "Typing stages synchronously but does not rewrite on every key")
        fixture.service.suspendSensitiveState()
        XCTAssertEqual(fixture.drafts.values[chat], "first complete line")
        XCTAssertEqual(fixture.drafts.saveCount, 1)
        XCTAssertTrue(fixture.service.conversations.isEmpty)
        XCTAssertTrue(fixture.service.prepareUserSession())
        XCTAssertEqual(fixture.service.loadDraft(conversationID: chat, legacyUserDefaultsValue: nil), "first complete line")
    }

    func testFailedDraftFlushKeepsRecoveryStateAndCannotUnlockUntilWriteSucceeds() throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Notes", peerID: nil))
        let revision = try XCTUnwrap(fixture.service.draftRevision(conversationID: chat))
        XCTAssertTrue(fixture.service.stageDraft("must survive failed disk write", conversationID: chat, expectedRevision: revision))
        fixture.drafts.failWrites = true
        fixture.service.suspendSensitiveState()
        XCTAssertNotNil(fixture.service.criticalSessionFailure)
        XCTAssertNil(fixture.service.currentUserSessionID)
        XCTAssertFalse(fixture.service.prepareUserSession())
        fixture.drafts.failWrites = false
        XCTAssertTrue(fixture.service.prepareUserSession())
        XCTAssertEqual(fixture.drafts.values[chat], "must survive failed disk write")
    }

    func testHistoryClearInvalidatesDelayedDraftAndLegacyMigration() throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Notes", peerID: nil))
        let revision = try XCTUnwrap(fixture.service.draftRevision(conversationID: chat))
        let legacyKey = "PrivateChat.Draft.\(chat.uuidString)"
        UserDefaults.standard.set("legacy fixture", forKey: legacyKey)
        defer { UserDefaults.standard.removeObject(forKey: legacyKey) }
        XCTAssertTrue(fixture.service.stageDraft("private stale draft", conversationID: chat, expectedRevision: revision))
        fixture.service.clearConversationMessages(id: chat)
        XCTAssertNil(UserDefaults.standard.string(forKey: legacyKey))
        XCTAssertFalse(fixture.service.saveDraft("late callback", conversationID: chat, expectedRevision: revision))
        XCTAssertFalse(fixture.service.stageDraft("late callback", conversationID: chat, expectedRevision: revision))
        XCTAssertTrue(fixture.service.flushPendingDrafts())
        XCTAssertNil(fixture.drafts.values[chat])
        XCTAssertTrue(fixture.service.load())
        XCTAssertEqual(fixture.service.loadDraft(conversationID: chat, legacyUserDefaultsValue: "old plaintext draft"), "")
    }

    func testPendingDraftDeletionIsHiddenAndRetriedAfterFailure() throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Notes", peerID: nil))
        XCTAssertTrue(fixture.service.saveDraft("old secret draft", conversationID: chat))
        fixture.drafts.failWrites = true
        fixture.service.clearConversationMessages(id: chat)
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingDraftDeletions.contains(chat))
        XCTAssertEqual(fixture.service.loadDraft(conversationID: chat, legacyUserDefaultsValue: "legacy"), "")
        XCTAssertTrue(fixture.service.load())
        XCTAssertEqual(fixture.service.loadDraft(conversationID: chat, legacyUserDefaultsValue: "legacy"), "")
        fixture.drafts.failWrites = false
        XCTAssertEqual(fixture.service.loadDraft(conversationID: chat, legacyUserDefaultsValue: "legacy"), "")
        XCTAssertNil(fixture.drafts.values[chat])
        XCTAssertTrue(try fixture.messages.loadSnapshot().pendingDraftDeletions.isEmpty)
    }

    func testConversationPeerAndRetentionDeletionCleanOwnedDrafts() throws {
        let fixture = try Fixture(oldMessage: true, outgoingMessage: true)
        let oldChat = try XCTUnwrap(fixture.service.conversations.first?.id)
        XCTAssertTrue(fixture.service.saveDraft("old draft", conversationID: oldChat))
        fixture.service.purgeExpiredLocalMessages()
        XCTAssertNil(fixture.drafts.values[oldChat])
        XCTAssertFalse(fixture.service.saveDraft("resurrect", conversationID: oldChat))
        let peerChat = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        XCTAssertTrue(fixture.service.saveDraft("peer draft", conversationID: peerChat))
        fixture.service.deletePeer(id: fixture.bob.id)
        XCTAssertNil(fixture.drafts.values[peerChat])
        XCTAssertFalse(fixture.service.saveDraft("resurrect", conversationID: peerChat))
    }

    func testAttachmentCaptionWireOverflowIsRejectedBeforeLocalFileOrQueueMutation() throws {
        let fixture = try Fixture()
        let chat = try XCTUnwrap(fixture.service.createConversation(title: "Bob", peerID: fixture.bob.id))
        XCTAssertFalse(fixture.service.enqueueAttachment(
            conversationID: chat, body: String(repeating: "a", count: ConversationService.maximumMessageBodyBytes),
            data: Data(repeating: 1, count: 65_536), kind: .document, fileName: "caption.bin", mimeType: "application/octet-stream"
        ))
        XCTAssertTrue(fixture.attachments.data.isEmpty)
        XCTAssertTrue(fixture.messages.persisted.first?.messages.isEmpty == true)
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty)
        XCTAssertTrue(fixture.service.lastErrorMessage?.contains("Begleitnachricht") == true)
    }

    func testOnlyVisibleMessageIDsAreMarkedReadAndFailureRollsBack() async throws {
        let fixture = try Fixture()
        fixture.transport.inbox = [try fixture.packet(body: "first"), try fixture.packet(body: "second")]
        await fixture.service.syncRelayInbox()
        let chat = try XCTUnwrap(fixture.service.conversations.first)
        let visible = try XCTUnwrap(chat.messages.first?.id)
        fixture.messages.failSaves = true
        fixture.service.markMessagesRead(ids: [visible], conversationID: chat.id)
        XCTAssertEqual(fixture.service.unreadCount(for: chat.id), 2)
        fixture.messages.failSaves = false
        fixture.service.markMessagesRead(ids: [visible], conversationID: chat.id)
        XCTAssertEqual(fixture.service.unreadCount(for: chat.id), 1)
        XCTAssertNotNil(fixture.messages.persisted.first?.messages.first?.readAt)
        XCTAssertNil(fixture.messages.persisted.first?.messages.last?.readAt)
    }

    private struct ForwardSecretJournalSnapshot: Decodable {
        struct Inbound: Decodable { let acknowledgementRequestedAt: Date? }
        struct Outbound: Decodable { let kind: TransportPayloadKind }
        let inbound: [String: Inbound]
        let outbound: [String: Outbound]
    }

    private func journalState(of fixture: Fixture) throws -> ForwardSecretJournalSnapshot {
        try DateCoding.makeDecoder().decode(ForwardSecretJournalSnapshot.self, from: XCTUnwrap(fixture.aliceOlm.storage.data))
    }

    @MainActor
    private final class Fixture {
        let alice: LocalIdentity
        let bob: LocalIdentity
        let aliceOlm: SyntheticOlmPeer
        let bobOlm: SyntheticOlmPeer
        let messages: SessionMessageStore
        let peers: SessionPeerStore
        let attachments: SessionAttachmentStore
        let drafts: SessionDraftStore
        let transport: SessionTransport
        let service: ConversationService

        init(attachment: ChatAttachment? = nil, oldMessage: Bool = false, outgoingMessage: Bool = false) throws {
            let crypto = CryptoService()
            func identity(_ name: String) -> LocalIdentity {
                let signing = Curve25519.Signing.PrivateKey()
                return LocalIdentity(id: crypto.peerID(publicKeyData: signing.publicKey.rawRepresentation), displayName: name,
                                     keyAgreementPrivateKey: .init(), signingPrivateKey: signing)
            }
            let localAlice = identity("Alice")
            let localBob = identity("Bob")
            let localAliceOlm = try SyntheticOlmPeer(localAlice)
            let localBobOlm = try SyntheticOlmPeer(localBob)
            let localAttachments = SessionAttachmentStore()
            let localTransport = SessionTransport()
            localTransport.requester = localAlice.id
            localTransport.prekeyProvider = localBobOlm
            localTransport.ownPrekeys = localAliceOlm.batch
            let peer = TrustedPeer(
                id: localBob.id, displayName: "Bob", keyAgreementPublicKeyBase64: localBob.keyAgreementPublicKeyData.base64EncodedString(),
                signingPublicKeyBase64: localBob.signingPublicKeyData.base64EncodedString(),
                safetyNumber: SafetyNumberV3.make(localSigningPublicKeyData: localAlice.signingPublicKeyData,
                                                localKeyAgreementPublicKeyData: localAlice.keyAgreementPublicKeyData,
                                                remoteSigningPublicKeyData: localBob.signingPublicKeyData,
                                                remoteKeyAgreementPublicKeyData: localBob.keyAgreementPublicKeyData), trustState: .verified
            )
            let localPeers = SessionPeerStore(seed: [peer])
            var seed: [StoredConversation] = []
            if attachment != nil || outgoingMessage {
                let date = oldMessage ? Date().addingTimeInterval(-40 * 86_400) : Date()
                let conversation = Conversation(title: "Bob", peerID: localBob.id, createdAt: date)
                let message = ChatMessage(conversationID: conversation.id, senderID: outgoingMessage ? localAlice.id : localBob.id,
                                          recipientID: outgoingMessage ? localBob.id : localAlice.id, body: "owned test history", createdAt: date,
                                          status: outgoingMessage ? .sentToRelay : .delivered, isIncoming: !outgoingMessage, attachment: attachment)
                seed = [StoredConversation(conversation: conversation, messages: [message])]
                if let attachment { try localAttachments.saveAttachment(id: attachment.id, data: Data([1, 2, 3, 4])) }
            }
            let localMessages = SessionMessageStore(seed: seed)
            let localDrafts = SessionDraftStore()
            var state = AppSecurityState.secureDefault
            state.transportMode = .relayAllowed
            state.relayConfiguration = RelayConfiguration(isEnabled: true, baseURLString: SecureChatProductionProfile.relayBaseURLString, registrationToken: nil)
            let localService = ConversationService(localIdentity: localAlice, messageStore: localMessages, draftStore: localDrafts, peerTrustStore: localPeers,
                                          settingsStore: MockSecuritySettingsStore(seed: state), relayPacketLedgerStore: MockRelayPacketLedgerStore(),
                                          identityManager: MockIdentityManager(localIdentity: localAlice), crypto: crypto,
                                          transportCoordinator: localTransport, attachmentStore: localAttachments, forwardSecretStore: localAliceOlm.storage)
            aliceOlm = localAliceOlm
            bobOlm = localBobOlm
            alice = localAlice
            bob = localBob
            messages = localMessages
            peers = localPeers
            attachments = localAttachments
            drafts = localDrafts
            transport = localTransport
            service = localService
            XCTAssertTrue(service.load())
        }

        func packet(kind: TransportPayloadKind = .message, body: String?, deliveredMessageID: UUID? = nil) throws -> OutboundTransportPacket {
            let now = Date()
            if kind == .deliveryReceipt, let messageID = deliveredMessageID {
                let original = TransportMessagePayload(version: 3, kind: .message, messageID: messageID,
                    conversationID: UUID(), senderID: alice.id, recipientID: bob.id,
                    body: "authenticated original", createdAt: now, deliveredMessageID: nil)
                let packet = try aliceOlm.packet(to: bobOlm, payload: original)
                _ = try bobOlm.crypto.receive(packet, peer: bobOlm.trustedPeer(alice))
                XCTAssertTrue(service.load())
            }
            let payload = TransportMessagePayload(version: 3, kind: kind, messageID: deliveredMessageID ?? UUID(), conversationID: UUID(),
                senderID: bob.id, recipientID: alice.id, body: body, createdAt: now, deliveredMessageID: deliveredMessageID)
            return try bobOlm.packet(to: aliceOlm, payload: payload)

        }
    }
}

@MainActor
private final class UnexpectedAutoSyncBiometricGate: BiometricGating {
    func unlock(reason: String) async throws { XCTFail("Biometrics are disabled in this synthetic fixture") }
    func cancel() {}
}

@MainActor
private final class SessionMessageStore: MessageStoring {
    var persisted: [StoredConversation]
    var failSaves = false
    private var snapshot = MessageStoreSnapshot()
    init(seed: [StoredConversation]) { persisted = seed }
    func loadSnapshot() throws -> MessageStoreSnapshot {
        var result = snapshot
        result.conversations = persisted
        return result
    }
    func saveSnapshot(_ snapshot: MessageStoreSnapshot) throws {
        try save(snapshot.conversations)
        self.snapshot = snapshot
    }
    func load() throws -> [StoredConversation] { persisted }
    func save(_ conversations: [StoredConversation]) throws {
        if failSaves { throw PrivateChatError.persistenceFailed("Synthetic disk failure") }
        persisted = conversations
    }
}

@MainActor
private final class SessionPeerStore: PeerTrustStoring {
    var persisted: [TrustedPeer]
    var failSaves = false
    init(seed: [TrustedPeer]) { persisted = seed }
    func loadPeers() throws -> [TrustedPeer] { persisted }
    func savePeers(_ peers: [TrustedPeer]) throws {
        if failSaves { throw PrivateChatError.persistenceFailed("Synthetic keychain failure") }
        persisted = peers
    }
}

@MainActor
private final class SessionAttachmentStore: AttachmentStoring {
    var data: [UUID: Data] = [:]
    var deletedIDs: [UUID] = []
    var deletionAttempts: [UUID] = []
    var failDeletions = false
    var onDeleteAttempt: ((UUID) -> Void)?
    var afterDelete: (() -> Void)?
    func saveAttachment(id: UUID, data: Data) throws { self.data[id] = data }
    func loadAttachment(id: UUID) throws -> Data { try XCTUnwrap(data[id]) }
    func deleteAttachment(id: UUID) throws {
        deletionAttempts.append(id)
        onDeleteAttempt?(id)
        guard !failDeletions else { throw PrivateChatError.persistenceFailed("Synthetic attachment deletion failure") }
        deletedIDs.append(id)
        data.removeValue(forKey: id)
        afterDelete?()
    }
    func storeIncomingChunk(attachmentID: UUID, index: Int, totalChunks: Int, data: Data,
                            expectedByteCount: Int, expectedSHA256: String, transferContext: String) throws -> Bool {
        throw PrivateChatError.unsupportedAttachment
    }
}

@MainActor
private final class SessionTransport: TransportCoordinating {
    var requester = ""
    var prekeyProvider: SyntheticOlmPeer?
    var ownPrekeys: OlmPrekeyBatch?
    func olmPrekeyStatus(relayConfiguration: RelayConfiguration) async throws -> OlmPrekeyStatus {
        OlmPrekeyStatus(identity: ownPrekeys?.identity, sequence: ownPrekeys?.sequence ?? 0, available: 50)
    }
    var suspendFirstClaim = false
    var claimIDs: [UUID] = []
    var claimBarrier: CheckedContinuation<Void, Never>?
    func publishOlmPrekeys(_ batch: OlmPrekeyBatch, relayConfiguration: RelayConfiguration) async throws {}
    func claimOlmPrekey(recipientID: String, claimID: UUID, relayConfiguration: RelayConfiguration) async throws -> OlmPrekeyClaim {
        claimIDs.append(claimID)
        if suspendFirstClaim && claimIDs.count == 1 { await withCheckedContinuation { claimBarrier = $0 } }
        return try XCTUnwrap(prekeyProvider).claim(requester: requester, claimID: claimID)
    }

    var inbox: [OutboundTransportPacket] = []
    var sentPackets: [OutboundTransportPacket] = []
    var deletedIDs: [UUID] = []
    var deleteAttempts: [UUID] = []
    var fetchCount = 0
    var healthCount = 0
    var statsCount = 0
    var enrollmentCount = 0
    var onFetch: (() -> Void)?
    var onSend: (() async -> Void)?
    var onEnroll: (() -> Void)?
    var onDelete: ((UUID) -> Void)?
    var sendFailure: Error?
    var fetchFailure: Error?
    var deleteFailure: Error?
    var deleteResponseFailure: Error?
    var deleteResult = true
    var pushUpdates: [(enabled: Bool, token: String?, environment: String)] = []
    func configureNeutralPush(enabled: Bool, token: String?, environment: String, relayConfiguration: RelayConfiguration) async throws {
        pushUpdates.append((enabled, token, environment))
    }
    var respectInboxLimit = false
    var consents: [RelayRecipientConsent] = []
    var consentFailure: Error?
    var suspendFirstConsent = false
    var consentBarrier: CheckedContinuation<Void, Never>?
    var requestedCursors: [String?] = []
    func fetchRelayInboxPage(recipientID: String, after: String?, relayConfiguration: RelayConfiguration) async throws -> RelayFetchResponse {
        requestedCursors.append(after)
        let result = try await fetchRelayInbox(recipientID: recipientID, relayConfiguration: relayConfiguration)
        guard respectInboxLimit else { return RelayFetchResponse(packets: result) }
        let available = inbox.filter { after == nil || $0.id.uuidString.lowercased() > after! }
            .sorted { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() }
        let page = Array(available.prefix(min(40, relayConfiguration.inboxPollingLimit)))
        return RelayFetchResponse(packets: page, nextCursor: available.count > page.count ? page.last?.id.uuidString.lowercased() : nil)
    }
    func send(_ packet: OutboundTransportPacket, mode: TransportMode, relayConfiguration: RelayConfiguration) async throws {
        sentPackets.append(packet)
        await Task.yield()
        await onSend?()
        if let sendFailure { throw sendFailure }
    }
    func fetchRelayInbox(recipientID: String, relayConfiguration: RelayConfiguration) async throws -> [OutboundTransportPacket] {
        fetchCount += 1; await Task.yield(); onFetch?()
        if let fetchFailure { throw fetchFailure }
        return respectInboxLimit ? Array(inbox.prefix(relayConfiguration.inboxPollingLimit)) : inbox
    }
    func deleteRelayPacket(packetID: UUID, relayConfiguration: RelayConfiguration) async throws -> Bool {
        deleteAttempts.append(packetID)
        if let deleteFailure { throw deleteFailure }
        deletedIDs.append(packetID)
        onDelete?(packetID)
        if let deleteResponseFailure { throw deleteResponseFailure }
        return deleteResult
    }
    func checkRelayHealth(relayConfiguration: RelayConfiguration) async throws -> RelayHealthStatus {
        healthCount += 1
        return RelayHealthStatus(status: "ok", store: nil, authRequired: nil, adminAuthRequired: nil, productionMode: nil,
                                 httpsRequired: nil, clientPurgeEnabled: nil, maxPacketBytes: nil, maxTTLSeconds: nil,
                                 maxClockSkewSeconds: nil, maxTotalPackets: nil, maxPacketsPerRecipient: nil)
    }
    func fetchRelayStats(relayConfiguration: RelayConfiguration) async throws -> RelayStatsResponse {
        statsCount += 1
        return RelayStatsResponse(storedPackets: 0, activeRecipients: 0, acknowledgedPacketTombstones: 0,
                                  v1EnvelopeRequests: nil, v2EnvelopeRequests: nil, firstV2RequestAt: nil, lastV2RequestAt: nil)
    }
    func purgeRelayInbox(recipientID: String, relayConfiguration: RelayConfiguration) async throws -> RelayPurgeResponse {
        RelayPurgeResponse(deletedCount: 0, recipientID: recipientID)
    }
    func replaceRecipientConsent(_ consent: RelayRecipientConsent, relayConfiguration: RelayConfiguration) async throws {
        consents.append(consent)
        if suspendFirstConsent && consents.count == 1 {
            await withCheckedContinuation { consentBarrier = $0 }
        }
        if let consentFailure { throw consentFailure }
    }

    func enrollLocalPeer(_ identity: LocalIdentity, relayConfiguration: RelayConfiguration) async throws -> RelayEnrollmentResponse {
        enrollmentCount += 1; await Task.yield(); onEnroll?()
        return RelayEnrollmentResponse(peerID: identity.id, registeredAt: 0, registrySize: 1)
    }
}

@MainActor
private final class SessionDraftStore: DraftStoring {
    var values: [UUID: String] = [:]
    var failWrites = false
    var saveCount = 0
    func loadDraft(conversationID: UUID) throws -> String? { values[conversationID] }
    func saveDraft(_ draft: String, conversationID: UUID) throws {
        guard !failWrites else { throw PrivateChatError.persistenceFailed("Synthetic draft write failure") }
        saveCount += 1
        values[conversationID] = draft
    }
    func deleteDraft(conversationID: UUID) throws {
        guard !failWrites else { throw PrivateChatError.persistenceFailed("Synthetic draft delete failure") }
        values.removeValue(forKey: conversationID)
    }
    func migrateLegacyDraftIfNeeded(conversationID: UUID, legacyValue: String?) throws -> String? {
        if let value = values[conversationID] { return value }
        guard let legacyValue else { return nil }
        try saveDraft(legacyValue, conversationID: conversationID)
        return legacyValue
    }
}
