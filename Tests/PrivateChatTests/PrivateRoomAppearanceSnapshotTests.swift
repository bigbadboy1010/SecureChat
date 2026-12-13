import CryptoKit
import SwiftUI
import UIKit
import XCTest
@testable import PrivateChat

/// Native rendering evidence, not a golden-image comparison. These fixtures
/// use synthetic content, memory stores and a transport mock. Phone/tablet
/// names describe the rendered viewport, not a physical-device acceptance.
@MainActor
final class PrivateRoomAppearanceSnapshotTests: XCTestCase {
    func testPhoneLightAppearance() async throws {
        try await captureScreens(size: CGSize(width: 390, height: 844), name: "phone", scheme: .light)
    }

    func testPhoneDarkAppearance() async throws {
        try await captureScreens(size: CGSize(width: 390, height: 844), name: "phone", scheme: .dark)
    }

    func testTabletLightAppearance() async throws {
        try await captureScreens(size: CGSize(width: 1024, height: 1366), name: "tablet", scheme: .light)
    }

    func testTabletDarkAppearance() async throws {
        try await captureScreens(size: CGSize(width: 1024, height: 1366), name: "tablet", scheme: .dark)
    }

    private func captureScreens(size: CGSize, name: String, scheme: ColorScheme) async throws {
        let fixture = try Fixture()
        defer { fixture.service.endUserSession() }
        let suffix = "\(name)-\(scheme == .dark ? "dark" : "light")"
        try await capture(ConversationListView(service: fixture.service), size: size, scheme: scheme, name: "chats-\(suffix)")
        try await capture(NavigationStack {
            ChatView(service: fixture.service, storedConversation: fixture.conversation)
        }, size: size, scheme: scheme, name: "conversation-\(suffix)")
        try await capture(PairingView(service: fixture.service), size: size, scheme: scheme, name: "contacts-\(suffix)")
        XCTAssertEqual(fixture.service.securityState.transportMode, .localOnly)
        XCTAssertTrue(fixture.transport.sentPackets.isEmpty, "Rendering must never send a packet")
    }

    private func capture<Content: View>(_ content: Content, size: CGSize, scheme: ColorScheme, name: String) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let horizontalClass: UserInterfaceSizeClass = size.width >= 700 ? .regular : .compact
        let hosting = UIHostingController(rootView: content
            .tint(PrivateChatDesign.brandCyan)
            .environment(\.colorScheme, scheme)
            .environment(\.horizontalSizeClass, horizontalClass)
            .environment(\.verticalSizeClass, .regular)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.locale, Locale(identifier: "de_AT"))
            .environment(\.scenePhase, .active)
            .transaction { $0.animation = nil })
        let parent = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        parent.view.frame = CGRect(origin: .zero, size: size)
        parent.view.backgroundColor = scheme == .dark ? .black : .white
        parent.addChild(hosting)
        // UIKit supplies the viewport. A second fixed SwiftUI frame would
        // exceed its safe-area proposal and clip the phone composer below it.
        hosting.view.frame = CGRect(origin: .zero, size: size)
        hosting.view.autoresizingMask = []
        parent.view.addSubview(hosting.view)
        hosting.didMove(toParent: parent)
        parent.setOverrideTraitCollection(UITraitCollection(traitsFrom: [
            UITraitCollection(horizontalSizeClass: size.width >= 700 ? .regular : .compact),
            UITraitCollection(verticalSizeClass: .regular),
            UITraitCollection(preferredContentSizeCategory: .large),
            UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        ]), forChild: hosting)
        window.rootViewController = parent
        window.isHidden = false
        defer {
            hosting.willMove(toParent: nil)
            hosting.view.removeFromSuperview()
            hosting.removeFromParent()
            window.isHidden = true
            window.rootViewController = nil
        }

        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        // Let SwiftUI's initial appearance, lazy layout and the intentional
        // deferred scroll settle; this is bounded rendering work, not a relay.
        try await Task.sleep(nanoseconds: 300_000_000)
        hosting.view.frame = CGRect(origin: .zero, size: size)
        hosting.view.layoutIfNeeded()
        XCTAssertEqual(hosting.view.bounds.size, size)
        assertFiniteGeometry(hosting.view)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: hosting.view.bounds, format: format)
        var rendered = false
        let image = renderer.image { _ in
            rendered = hosting.view.drawHierarchy(in: hosting.view.bounds, afterScreenUpdates: true)
        }
        XCTAssertTrue(rendered, "Native hierarchy did not render for \(name)")
        let cgImage = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(cgImage.width, Int(size.width * 2))
        XCTAssertEqual(cgImage.height, Int(size.height * 2))
        XCTAssertGreaterThan(try sampledColorCount(cgImage), 8, "The snapshot appears empty or uniform: \(name)")
        let attachment = XCTAttachment(image: image)
        attachment.name = "PrivateRoom-\(name)-synthetic-native"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertFiniteGeometry(_ view: UIView) {
        XCTAssertTrue(view.bounds.origin.x.isFinite && view.bounds.origin.y.isFinite)
        XCTAssertTrue(view.bounds.width.isFinite && view.bounds.height.isFinite)
        XCTAssertGreaterThanOrEqual(view.bounds.width, 0)
        XCTAssertGreaterThanOrEqual(view.bounds.height, 0)
        for child in view.subviews { assertFiniteGeometry(child) }
    }

    private func sampledColorCount(_ image: CGImage) throws -> Int {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        var colors = Set<UInt32>()
        colors.reserveCapacity(side * side)
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let red: UInt32 = UInt32(pixels[offset]) << 16
            let green: UInt32 = UInt32(pixels[offset + 1]) << 8
            let blue: UInt32 = UInt32(pixels[offset + 2])
            let color: UInt32 = red | green | blue
            colors.insert(color)
        }
        return colors.count
    }

    @MainActor
    private struct Fixture {
        let service: ConversationService
        let conversation: StoredConversation
        let transport = MockTransportCoordinator()

        init() throws {
            let crypto = CryptoService()
            let identityManager = IdentityManager(keychain: MockKeychainStore(), crypto: crypto)
            let local = try identityManager.loadOrCreateLocalIdentity(displayName: "Alex · Beispiel")
            let remoteManager = IdentityManager(keychain: MockKeychainStore(), crypto: crypto)
            let remote = try remoteManager.loadOrCreateLocalIdentity(displayName: "Mara · Beispiel")
            var peer = try identityManager.importPairingPayload(remoteManager.exportPairingPayload(identity: remote))
            peer.trustState = .verified
            peer.lastVerifiedAt = Date(timeIntervalSince1970: 1_797_156_000)
            let day = Date(timeIntervalSince1970: 1_797_156_000)
            let room = Conversation(title: "Mara · Beispiel", peerID: peer.id,
                                    createdAt: day.addingTimeInterval(-86_400), updatedAt: day, isPinned: true)
            let texts: [(String, Bool, TimeInterval)] = [
                ("Hast du morgen Zeit für einen Spaziergang?", true, -86_400),
                ("Ja, gern. Treffen wir uns am See?", false, -86_100),
                ("Passt. Ich bin um 18 Uhr am kleinen Steg.", true, -1_800),
                ("Ich bringe Tee mit. Bis morgen!", false, -1_700)
            ]
            let messages = texts.map { entry in
                let (text, incoming, offset) = entry
                return ChatMessage(conversationID: room.id, senderID: incoming ? peer.id : local.id,
                            recipientID: incoming ? local.id : peer.id, body: text,
                            createdAt: day.addingTimeInterval(offset), status: .delivered,
                            isIncoming: incoming, readAt: incoming ? day : nil)
            }
            conversation = StoredConversation(conversation: room, messages: messages)
            let note = Conversation(title: "Meine Notizen", peerID: nil, createdAt: day, updatedAt: day.addingTimeInterval(-3_600))
            let noteMessage = ChatMessage(conversationID: note.id, senderID: local.id, recipientID: nil,
                body: "Ideen für das Wochenende – nur auf diesem Gerät.", createdAt: day.addingTimeInterval(-3_600),
                status: .sent, isIncoming: false)
            service = ConversationService(localIdentity: local,
                messageStore: MockMessageStore(seed: [conversation, StoredConversation(conversation: note, messages: [noteMessage])]),
                draftStore: MockDraftStore(), peerTrustStore: MockPeerTrustStore(seed: [peer]),
                settingsStore: MockSecuritySettingsStore(seed: .secureDefault),
                relayPacketLedgerStore: MockRelayPacketLedgerStore(), identityManager: identityManager,
                crypto: crypto, transportCoordinator: transport, forwardSecretStore: InMemoryForwardSecretStore())
            guard service.load() else { throw SnapshotError.fixtureLoadFailed }
        }
    }

    private enum SnapshotError: Error { case fixtureLoadFailed }
}
