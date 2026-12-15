import XCTest
@testable import PrivateChat

final class ChatPresentationPolicyTests: XCTestCase {
    func testSearchDestinationsKeepTheMatchingMessageInsteadOfTheEndOfTheChat() throws {
        let conversationID = UUID()
        let first = message(conversationID: conversationID, body: "Treffen am Hafen")
        let match = message(conversationID: conversationID, body: "Neuer Treffpunkt: HAFEN")
        let last = message(conversationID: conversationID, body: "Bis morgen")
        let result = try XCTUnwrap(ChatPresentationPolicy.search(messages: [first, match, last], query: "  hafen  "))
        let destination = ChatNavigationTarget(conversationID: conversationID, messageID: result.messageID, searchQuery: "hafen")
        XCTAssertEqual(destination.messageID, match.id)
        XCTAssertNotEqual(destination.messageID, last.id)
        XCTAssertEqual(result.matchingMessageCount, 2)
        XCTAssertEqual(result.preview, match.body)
    }

    func testAttachmentNamesAreSearchableWithoutAnEmptyResultPreview() throws {
        let attachment = ChatAttachment(id: UUID(), kind: .document, fileName: "Reiseplan.pdf", mimeType: "application/pdf", byteCount: 48)
        let match = message(conversationID: UUID(), body: "", attachment: attachment)
        let result = try XCTUnwrap(ChatPresentationPolicy.search(messages: [match], query: "reiseplan"))
        XCTAssertEqual(result.messageID, match.id)
        XCTAssertEqual(result.preview, "Reiseplan.pdf")
        XCTAssertNil(ChatPresentationPolicy.search(messages: [match], query: " \n "))
        XCTAssertNil(ChatPresentationPolicy.search(messages: [match], query: "anderer Inhalt"))
    }

    func testReadingHistoryAndSearchingNeverFollowAnIncomingMessage() {
        XCTAssertFalse(ChatPresentationPolicy.shouldFollowNewMessage(isNearBottom: false, isSearching: false, hasSearchDestination: false))
        XCTAssertFalse(ChatPresentationPolicy.shouldFollowNewMessage(isNearBottom: true, isSearching: true, hasSearchDestination: false))
        XCTAssertFalse(ChatPresentationPolicy.shouldFollowNewMessage(isNearBottom: true, isSearching: false, hasSearchDestination: true))
        XCTAssertTrue(ChatPresentationPolicy.shouldFollowNewMessage(isNearBottom: true, isSearching: false, hasSearchDestination: false))
    }

    func testPrefetchedRowsOutsideTheViewportDoNotBecomeRead() {
        XCTAssertFalse(ChatPresentationPolicy.isVisible(CGRect(x: 0, y: 680, width: 300, height: 100), viewportHeight: 640))
        XCTAssertFalse(ChatPresentationPolicy.isVisible(CGRect(x: 0, y: -101, width: 300, height: 100), viewportHeight: 640))
        XCTAssertFalse(ChatPresentationPolicy.isVisible(CGRect(x: 0, y: 630, width: 300, height: 100), viewportHeight: 640))
        XCTAssertTrue(ChatPresentationPolicy.isVisible(CGRect(x: 0, y: 40, width: 300, height: 100), viewportHeight: 640))
        XCTAssertTrue(ChatPresentationPolicy.isVisible(CGRect(x: 0, y: -200, width: 300, height: 1200), viewportHeight: 640))
        XCTAssertFalse(ChatPresentationPolicy.isVisible(.null, viewportHeight: 640))
        XCTAssertFalse(ChatPresentationPolicy.isVisible(CGRect(x: 0, y: 0, width: 300, height: 100), viewportHeight: 0))
    }

    func testBottomToleranceDoesNotTreatUnlaidOutContentAsVisible() {
        XCTAssertTrue(ChatPresentationPolicy.isNearBottom(bottom: 600, viewportHeight: 640))
        XCTAssertTrue(ChatPresentationPolicy.isNearBottom(bottom: 720, viewportHeight: 640))
        XCTAssertFalse(ChatPresentationPolicy.isNearBottom(bottom: 900, viewportHeight: 640))
        XCTAssertFalse(ChatPresentationPolicy.isNearBottom(bottom: .infinity, viewportHeight: 640))
        XCTAssertFalse(ChatPresentationPolicy.isNearBottom(bottom: 0, viewportHeight: 0))
    }

    func testDayGroupsFollowLocalCalendarAcrossDaylightSavingChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Vienna"))
        let conversationID = UUID()
        let dates = try [(2026, 10, 24, 23), (2026, 10, 25, 1), (2026, 10, 25, 23), (2026, 10, 26, 0)].map { parts in
            try XCTUnwrap(calendar.date(from: DateComponents(year: parts.0, month: parts.1, day: parts.2, hour: parts.3)))
        }
        let messages = dates.map { message(conversationID: conversationID, body: "Datum", date: $0) }
        let sections = ChatPresentationPolicy.days(messages: messages, calendar: calendar)
        XCTAssertEqual(sections.count, 3)
        XCTAssertEqual(sections.map { $0.messages.count }, [1, 2, 1])
        XCTAssertEqual(sections.flatMap(\.messages).map(\.id), messages.map(\.id))
    }

    func testSafetyComparisonPreservesAllFingerprintMaterialButNotTheFormatMarker() {
        let groups = (0..<16).map { String(format: "%04X", $0) }
        XCTAssertEqual(SafetyNumberPresentation.comparisonGroups(for: "SC3 " + groups.joined(separator: " ")), groups)
        XCTAssertTrue(SafetyNumberPresentation.comparisonGroups(for: "SC2 " + groups.joined(separator: " ")).isEmpty)
        XCTAssertTrue(SafetyNumberPresentation.comparisonGroups(for: "SC3 " + groups.dropLast().joined(separator: " ")).isEmpty)
        XCTAssertTrue(SafetyNumberPresentation.comparisonGroups(for: "SC3 ZZZZ " + groups.dropFirst().joined(separator: " ")).isEmpty)
    }

    func testOutOfOrderArrivalDoesNotCreateDuplicateSectionIdentities() {
        let conversationID = UUID()
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let older = today.addingTimeInterval(-172_800)
        let messages = [message(conversationID: conversationID, body: "a", date: today),
                        message(conversationID: conversationID, body: "b", date: older),
                        message(conversationID: conversationID, body: "c", date: today)]
        let sections = ChatPresentationPolicy.days(messages: messages)
        XCTAssertEqual(sections.count, 3)
        XCTAssertEqual(Set(sections.map(\.id)).count, 3)
        XCTAssertEqual(sections.flatMap(\.messages).map(\.id), messages.map(\.id))
    }

    private func message(conversationID: UUID, body: String, date: Date = Date(), attachment: ChatAttachment? = nil) -> ChatMessage {
        ChatMessage(conversationID: conversationID, senderID: "test-peer", recipientID: "test-local", body: body,
                    createdAt: date, status: .delivered, isIncoming: true, attachment: attachment)
    }
}
