import CoreTransferable
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ChatView: View {
    @ObservedObject var service: ConversationService
    let storedConversation: StoredConversation
    var initialMessageID: UUID? = nil
    var initialSearchQuery: String = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var draft = ""
    @State private var messageSearchText = ""
    @State private var showDetails = false
    @State private var selectedMessage: ChatMessage?
    @State private var scrollUpdateTask: Task<Void, Never>?
    @State private var selectedLibraryItem: PhotosPickerItem?
    @State private var pendingMedia: PendingMedia?
    @State private var showCamera = false
    @State private var showDocumentPicker = false
    @State private var mediaErrorMessage: String?
    @State private var previewAttachment: ChatAttachment?
    @State private var isSending = false
    @State private var mediaLoadTask: Task<Void, Never>?
    @State private var viewUserSessionID: UUID?
    @State private var inboxObservationToken: UUID?
    @State private var draftRevision: UUID?
    @State private var visibleReadTask: Task<Void, Never>?
    @State private var visibleMessageIDs: Set<UUID> = []
    @State private var isNearBottom = true
    @State private var isViewActive = false
    @State private var highlightedMessageID: UUID?

    private var currentConversation: StoredConversation {
        service.conversations.first { $0.id == storedConversation.id } ?? storedConversation
    }

    private var isPeerConversation: Bool {
        currentConversation.conversation.peerID != nil
    }

    private var peerTrustState: TrustState? {
        guard let peerID = currentConversation.conversation.peerID else { return nil }
        return service.trustedPeers.first(where: { $0.id == peerID })?.trustState
    }

    private var sendRestrictionMessage: String? {
        guard isPeerConversation else { return nil }
        switch peerTrustState {
        case .blocked:
            return "Dieser Kontakt ist blockiert. Unter Kontakte kannst du ihn für eine erneute Identitätsprüfung freigeben."
        case .unverified:
            return "Die Identität ist noch nicht geprüft. Vergleicht eure Sicherheitsnummern über einen vertrauten zweiten Kanal und bestätigt den Kontakt."
        case nil:
            return "Dieser Kontakt ist nicht verfügbar. Füge ihn unter Kontakte hinzu und prüfe seine Identität erneut."
        case .verified:
            return service.securityState.transportMode == .localOnly
                ? "Du bist im lokalen Modus. Verbinde PrivateRoom unter Privatsphäre, um mit diesem Kontakt zu schreiben."
                : nil
        }
    }

    private var displayedMessages: [ChatMessage] {
        let needle = messageSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.isEmpty == false else {
            return currentConversation.messages
        }
        return currentConversation.messages.filter { message in
            message.body.localizedCaseInsensitiveContains(needle)
                || (message.attachment?.fileName.localizedCaseInsensitiveContains(needle) ?? false)
                || message.status.localizedTitle.localizedCaseInsensitiveContains(needle)
                || message.id.uuidString.localizedCaseInsensitiveContains(needle)
        }
    }

    private var isMessageSearchActive: Bool {
        messageSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private var isPresentingOverlay: Bool {
        showDetails || selectedMessage != nil || showCamera || showDocumentPicker || previewAttachment != nil
    }

    private var legacyDraftStorageKey: String {
        "PrivateChat.Draft.\(currentConversation.id.uuidString)"
    }

    private var canSend: Bool {
        !isSending && service.isCurrentUserSession(viewUserSessionID) &&
        (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false || pendingMedia != nil) &&
        (!isPeerConversation || (peerTrustState == .verified && service.securityState.transportMode == .relayAllowed))
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { draft },
            set: { newValue in
                updateDraft(newValue, persist: true)
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if highlightedMessageID != nil, !initialSearchQuery.isEmpty {
                HStack(spacing: 12) {
                    Label("Suchtreffer", systemImage: "magnifyingglass")
                    Text(initialSearchQuery).lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        highlightedMessageID = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Suchtreffer-Markierung schließen")
                }
                .font(.footnote)
                .padding(.horizontal)
                .background(PrivateChatDesign.canvasHigh)
            }
            ScrollViewReader { proxy in
                GeometryReader { viewport in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            if currentConversation.messages.isEmpty {
                                EmptyChatState(
                                    isPeerConversation: isPeerConversation,
                                    peerTrustState: peerTrustState,
                                    isRelayAllowed: service.securityState.transportMode == .relayAllowed
                                )
                                .padding(.top, 48)
                            } else if displayedMessages.isEmpty {
                                EmptySearchState(query: messageSearchText).padding(.top, 48)
                            }

                            ForEach(ChatPresentationPolicy.days(messages: displayedMessages)) { section in
                                Section {
                                    ForEach(section.messages) { message in
                                        MessageBubble(
                                            service: service,
                                            conversationID: currentConversation.id,
                                            message: message,
                                            isLocalNote: !isPeerConversation,
                                            onShowDetails: { selectedMessage = message },
                                            onPreviewAttachment: { previewAttachment = $0 }
                                        )
                                        .padding(4)
                                        .background(highlightedMessageID == message.id ? PrivateChatDesign.brandCyan.opacity(0.14) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 22))
                                        .background {
                                            GeometryReader { messageGeometry in
                                                Color.clear.preference(key: ChatMessageFramesPreference.self,
                                                    value: [message.id: messageGeometry.frame(in: .named(currentConversation.id))])
                                            }
                                        }
                                        .id(message.id)
                                    }
                                } header: {
                                    Text(section.day, format: .dateTime.weekday(.wide).day().month(.wide).year())
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(PrivateChatDesign.textSecondary)
                                        .padding(.vertical, 12)
                                        .accessibilityAddTraits(.isHeader)
                                }
                            }
                            Color.clear.frame(height: 1)
                                .background {
                                    GeometryReader { bottom in
                                        Color.clear.preference(key: ChatBottomPreference.self,
                                            value: bottom.frame(in: .named(currentConversation.id)).maxY)
                                    }
                                }
                                .id("chat-bottom")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 14)
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity)
                    }
                    .coordinateSpace(name: currentConversation.id)
                    .onPreferenceChange(ChatBottomPreference.self) { bottom in
                        isNearBottom = ChatPresentationPolicy.isNearBottom(bottom: bottom, viewportHeight: viewport.size.height)
                    }
                    .onPreferenceChange(ChatMessageFramesPreference.self) { frames in
                        let visible = Set(frames.compactMap { id, frame in
                            ChatPresentationPolicy.isVisible(frame, viewportHeight: viewport.size.height) ? id : nil
                        })
                        updateVisibleMessages(visible)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !isNearBottom && !isMessageSearchActive {
                            Button {
                                highlightedMessageID = nil
                                scrollToBottom(proxy: proxy)
                            } label: {
                                Label(service.unreadCount(for: currentConversation.id) > 0
                                      ? "\(service.unreadCount(for: currentConversation.id)) ungelesen" : "Neueste Nachrichten",
                                      systemImage: "arrow.down")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 44)
                                    .background(PrivateChatDesign.canvasElevated, in: Capsule())
                                    .overlay(Capsule().stroke(PrivateChatDesign.subtleBorder))
                            }
                            .buttonStyle(.plain)
                            .padding(16)
                        }
                    }
                    .onChange(of: currentConversation.messages.last?.id) { _ in
                        guard ChatPresentationPolicy.shouldFollowNewMessage(isNearBottom: isNearBottom,
                                isSearching: isMessageSearchActive, hasSearchDestination: highlightedMessageID != nil) else { return }
                        scheduleScroll(proxy: proxy, target: nil)
                    }
                    .task(id: currentConversation.id) {
                        guard !Task.isCancelled else { return }
                        if viewUserSessionID == nil { viewUserSessionID = service.currentUserSessionID }
                        restoreDraftIfAvailable()
                        highlightedMessageID = initialMessageID
                        scheduleScroll(proxy: proxy, target: initialMessageID)
                    }
                }
                .background(PrivateChatDesign.pageGradient)
            }

            composer
        }
        .onAppear {
            isViewActive = true
            viewUserSessionID = service.currentUserSessionID
            if inboxObservationToken == nil {
                inboxObservationToken = service.beginObservingChat(conversationID: storedConversation.id)
            }
        }
        .navigationTitle(currentConversation.conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $messageSearchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "In diesem Chat suchen")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showDetails = true
                } label: {
                    Image(systemName: "info.circle")
                }
                .accessibilityLabel("Chat-Details")
            }
        }
        .sheet(isPresented: $showDetails) {
            ChatDetailsView(service: service, conversationID: currentConversation.id)
        }
        .sheet(item: $selectedMessage) { message in
            MessageDetailView(service: service, conversationID: currentConversation.id, message: message)
        }
        .sheet(isPresented: $showCamera) {
            CameraMediaPicker(
                onCancel: { showCamera = false },
                onResult: { result in
                    showCamera = false
                    handleCameraResult(result)
                }
            )
            .ignoresSafeArea()
        }
        .sheet(item: $previewAttachment) { attachment in
            AttachmentPreviewSheet(service: service, attachment: attachment, userSessionID: viewUserSessionID)
        }
        .fileImporter(
            isPresented: $showDocumentPicker,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            handleDocumentSelection(result)
        }
        .alert("Anhang konnte nicht vorbereitet werden", isPresented: Binding(
            get: { mediaErrorMessage != nil },
            set: { if $0 == false { mediaErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { mediaErrorMessage = nil }
        } message: {
            Text(mediaErrorMessage ?? "Unbekannter Fehler")
        }
        .onChange(of: selectedLibraryItem) { item in
            guard let item else { return }
            mediaLoadTask?.cancel()
            let sessionID = viewUserSessionID
            mediaLoadTask = Task { await loadLibraryItem(item, sessionID: sessionID) }
        }
        .onChange(of: scenePhase) { phase in
            guard phase != .active else { return }
            persistDraftValue(draft)
            visibleReadTask?.cancel()
            visibleReadTask = nil
        }
        .onChange(of: service.draftRevision(conversationID: currentConversation.id)) { revision in
            guard draftRevision != nil, revision != draftRevision else { return }
            draftRevision = revision
            draft = ""
        }
        .onChange(of: isPresentingOverlay) { _ in scheduleVisibleRead() }
        .onDisappear {
            isViewActive = false
            service.endObservingChat(inboxObservationToken)
            inboxObservationToken = nil
            persistDraftValue(draft)
            mediaLoadTask?.cancel()
            mediaLoadTask = nil
            pendingMedia = nil
            showCamera = false
            showDocumentPicker = false
            previewAttachment = nil
            viewUserSessionID = nil
            scrollUpdateTask?.cancel()
            scrollUpdateTask = nil
            visibleReadTask?.cancel()
            visibleReadTask = nil
            visibleMessageIDs = []
        }
        .privateChatErrorAlert(service: service, isActive: isViewActive && !isPresentingOverlay)
    }

    private var composer: some View {
        VStack(spacing: 8) {
            Divider()

            if let sendRestrictionMessage {
                Label(sendRestrictionMessage, systemImage: peerTrustState == .blocked ? "hand.raised" : "info.circle")
                    .font(.caption)
                    .foregroundStyle(PrivateChatDesign.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
            }

            if let pendingMedia {
                HStack(spacing: 10) {
                    Image(systemName: pendingMedia.kind.systemImageName)
                        .foregroundStyle(PrivateChatDesign.brandCyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pendingMedia.fileName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(pendingMedia.data.count), countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(PrivateChatDesign.textSecondary)
                    }
                    Spacer()
                    Button {
                        self.pendingMedia = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PrivateChatDesign.textSecondary)
                    .accessibilityLabel("Ausgewählten Anhang entfernen")
                }
                .padding(.horizontal)

                if pendingMedia.kind != .image {
                    Text(isPeerConversation
                         ? "Videos und Dokumente können Zusatzinformationen wie Aufnahmeort oder Autor enthalten. Prüfe den Anhang vor dem Senden; dein Kontakt erhält die Datei."
                         : "Videos und Dokumente können Zusatzinformationen wie Aufnahmeort oder Autor enthalten. In dieser lokalen Notiz bleibt der Anhang auf diesem Gerät.")
                        .font(.caption)
                        .foregroundStyle(PrivateChatDesign.textSecondary)
                        .padding(.horizontal)
                }
            }

            HStack(alignment: .bottom, spacing: 10) {
                Menu {
                    PhotosPicker(
                        selection: $selectedLibraryItem,
                        matching: .any(of: [.images, .videos])
                    ) {
                        Label("Foto oder Video auswählen", systemImage: "photo.on.rectangle")
                    }

                    Button {
                        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                            mediaErrorMessage = "Auf diesem Gerät ist keine Kamera verfügbar."
                            return
                        }
                        showCamera = true
                    } label: {
                        Label("Kamera öffnen", systemImage: "camera")
                    }

                    Button {
                        showDocumentPicker = true
                    } label: {
                        Label("Datei oder Dokument auswählen", systemImage: "doc.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(PrivateChatDesign.brandCyan)
                .accessibilityLabel("Anhang hinzufügen")

                composerInput

                Button {
                    sendDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.45))
                .disabled(canSend == false)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel(isPeerConversation
                    ? (isSending ? "Nachricht wird angenommen" : "Nachricht senden")
                    : (isSending ? "Notiz wird lokal gespeichert" : "Notiz lokal speichern"))
            }
            .padding(.horizontal)
            .padding(.bottom, 10)
            .frame(maxWidth: 760)
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PrivateChatDesign.subtleBorder)
                .frame(height: 1)
        }
    }


    @ViewBuilder
    private var composerInput: some View {
        if service.securityState.reduceKeyboardSuggestions {
            PrivacyComposerTextField(
                text: draftBinding,
                placeholder: "Nachricht",
                onSubmit: {
                    if canSend {
                        sendDraft()
                    }
                }
            )
            .frame(minHeight: 44)
            .overlay(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("Nachricht")
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(PrivateChatDesign.subtleBorder, lineWidth: 1)
            }
        } else {
            TextField("Nachricht", text: draftBinding, axis: .vertical)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.sentences)
                .autocorrectionDisabled(false)
                .submitLabel(.send)
                .lineLimit(1...6)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(PrivateChatDesign.subtleBorder, lineWidth: 1)
            }
        }
    }

    private func sendDraft() {
        guard canSend else { return }
        let body = draft
        let media = pendingMedia
        let conversationID = currentConversation.id
        isSending = true
        defer { isSending = false }
        let accepted: Bool
        if let media {
            accepted = service.enqueueAttachment(
                conversationID: conversationID, body: body, data: media.data,
                kind: media.kind, fileName: media.fileName, mimeType: media.mimeType
            )
        } else {
            accepted = service.enqueueMessage(conversationID: conversationID, body: body)
        }
        guard accepted else { persistDraftValue(body); return }
        draftRevision = service.draftRevision(conversationID: conversationID)
        draft = ""
        pendingMedia = nil
        highlightedMessageID = nil
        isNearBottom = true
    }

    @MainActor
    private func loadLibraryItem(_ item: PhotosPickerItem, sessionID: UUID?) async {
        defer { if selectedLibraryItem == item { selectedLibraryItem = nil } }
        do {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let transfer = try await item.loadTransferable(type: VideoTransfer.self) else {
                    throw PrivateChatError.attachmentUnavailable
                }
                guard !Task.isCancelled, service.isCurrentUserSession(sessionID) else { return }
                let contentType = item.supportedContentTypes.first(where: { $0.conforms(to: .movie) })
                let fileExtension = contentType?.preferredFilenameExtension ?? "mov"
                pendingMedia = try PendingMedia.video(
                    data: transfer.data,
                    fileName: "Video-\(Self.mediaTimestamp()).\(fileExtension)",
                    mimeType: contentType?.preferredMIMEType ?? "video/quicktime"
                )
            } else {
                guard let transfer = try await item.loadTransferable(type: ImageTransfer.self) else {
                    throw PrivateChatError.attachmentUnavailable
                }
                guard !Task.isCancelled, service.isCurrentUserSession(sessionID) else { return }
                pendingMedia = try PendingMedia.image(
                    data: transfer.data,
                    fileName: "Foto-\(Self.mediaTimestamp()).jpg"
                )
            }
        } catch {
            if service.isCurrentUserSession(sessionID), !Task.isCancelled {
                mediaErrorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func handleCameraResult(_ result: Result<CameraCapture, Error>) {
        guard service.isCurrentUserSession(viewUserSessionID) else { return }
        do {
            switch try result.get() {
            case .image(let image):
                pendingMedia = try PendingMedia.image(
                    image: image,
                    fileName: "Kamera-\(Self.mediaTimestamp()).jpg"
                )
            case .video(let data):
                pendingMedia = try PendingMedia.video(
                    data: data,
                    fileName: "Kamera-\(Self.mediaTimestamp()).mov"
                )
            }
        } catch {
            mediaErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleDocumentSelection(_ result: Result<[URL], Error>) {
        guard service.isCurrentUserSession(viewUserSessionID) else { return }
        do {
            guard let url = try result.get().first else {
                return
            }
            let hasSecurityScope = url.startAccessingSecurityScopedResource()
            defer {
                if hasSecurityScope {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let resourceValues = try url.resourceValues(forKeys: [
                .contentTypeKey,
                .fileSizeKey,
                .isDirectoryKey
            ])
            guard resourceValues.isDirectory != true else {
                throw PrivateChatError.unsupportedAttachment
            }
            if let fileSize = resourceValues.fileSize,
               fileSize > ConversationService.maximumAttachmentBytes {
                throw PrivateChatError.attachmentTooLarge(
                    maximumBytes: ConversationService.maximumAttachmentBytes
                )
            }

            let data = try PrivateRoomAttachmentImport.readBounded(url, maximumBytes: ConversationService.maximumAttachmentBytes)
            let contentType = resourceValues.contentType
                ?? UTType(filenameExtension: url.pathExtension)
                ?? .data
            pendingMedia = try PendingMedia.document(
                data: data,
                fileName: url.lastPathComponent,
                mimeType: contentType.preferredMIMEType ?? "application/octet-stream"
            )
        } catch {
            mediaErrorMessage = error.localizedDescription
        }
    }

    private static func mediaTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    private func restoreDraftIfAvailable() {
        draftRevision = service.draftRevision(conversationID: currentConversation.id)
        guard draft.isEmpty else { return }
        let legacyValue = UserDefaults.standard.string(forKey: legacyDraftStorageKey)
        let restoredDraft = service.loadDraft(conversationID: currentConversation.id, legacyUserDefaultsValue: legacyValue) {
            if legacyValue != nil { UserDefaults.standard.removeObject(forKey: legacyDraftStorageKey) }
        }
        updateDraft(restoredDraft, persist: false)
    }

    private func updateDraft(_ newValue: String, persist: Bool) {
        guard service.isCurrentUserSession(viewUserSessionID) else { return }
        guard draft != newValue else { return }
        draft = newValue
        if persist {
            scheduleDraftPersistence(newValue)
        }
    }

    private func scheduleDraftPersistence(_ value: String) {
        guard service.isCurrentUserSession(viewUserSessionID), let draftRevision else { return }
        _ = service.stageDraft(value, conversationID: currentConversation.id, expectedRevision: draftRevision)
    }

    private func persistDraftValue(_ value: String) {
        guard service.isCurrentUserSession(viewUserSessionID), let draftRevision else { return }
        let trimmedDraft = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let committed: Bool
        if trimmedDraft.isEmpty {
            committed = service.deleteDraft(conversationID: currentConversation.id, expectedRevision: draftRevision)
        } else {
            committed = service.saveDraft(value, conversationID: currentConversation.id, expectedRevision: draftRevision)
        }
        if committed { UserDefaults.standard.removeObject(forKey: legacyDraftStorageKey) }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool = true) {
        if animated && !reduceMotion {
            withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo("chat-bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("chat-bottom", anchor: .bottom)
        }
    }

    private func scheduleScroll(proxy: ScrollViewProxy, target: UUID?) {
        let sessionID = viewUserSessionID
        let conversationID = currentConversation.id
        scrollUpdateTask?.cancel()
        scrollUpdateTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 80_000_000) }
            catch { return }
            guard !Task.isCancelled, isViewActive, service.isCurrentUserSession(sessionID),
                  currentConversation.id == conversationID else { return }
            if let target, currentConversation.messages.contains(where: { $0.id == target }) {
                proxy.scrollTo(target, anchor: .center)
            } else if !isMessageSearchActive {
                scrollToBottom(proxy: proxy, animated: false)
            }
        }
    }

    private func updateVisibleMessages(_ ids: Set<UUID>) {
        guard visibleMessageIDs != ids else { return }
        visibleMessageIDs = ids
        scheduleVisibleRead()
    }

    private func scheduleVisibleRead() {
        visibleReadTask?.cancel()
        guard isViewActive, scenePhase == .active, !isPresentingOverlay else { return }
        let incomingIDs = Set(currentConversation.messages.filter {
            visibleMessageIDs.contains($0.id) && $0.isIncoming && $0.readAt == nil
        }.map(\.id))
        guard !incomingIDs.isEmpty else { return }
        let conversationID = currentConversation.id
        let sessionID = viewUserSessionID
        visibleReadTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 200_000_000) }
            catch { return }
            guard !Task.isCancelled, isViewActive, scenePhase == .active, !isPresentingOverlay,
                  service.isCurrentUserSession(sessionID) else { return }
            service.markMessagesRead(ids: incomingIDs.intersection(visibleMessageIDs), conversationID: conversationID)
        }
    }
}

private struct ChatMessageFramesPreference: PreferenceKey {
    static var defaultValue: [UUID: CGRect] { [:] }
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct ChatBottomPreference: PreferenceKey {
    static var defaultValue: CGFloat { .infinity }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}

private struct EmptyChatState: View {
    let isPeerConversation: Bool
    let peerTrustState: TrustState?
    let isRelayAllowed: Bool

    private var title: String {
        guard isPeerConversation else { return "Lokale Notiz bereit" }
        switch peerTrustState {
        case .blocked: return "Kontakt blockiert"
        case .unverified: return "Identität noch prüfen"
        case nil: return "Kontakt nicht verfügbar"
        case .verified: return isRelayAllowed ? "Chat bereit" : "Verbindung ist pausiert"
        }
    }

    private var message: String {
        guard isPeerConversation else { return "Deine Notiz bleibt auf diesem Gerät und wird an niemanden gesendet." }
        switch peerTrustState {
        case .blocked: return "An diesen Kontakt kannst du derzeit nicht senden. Eine erneute Freigabe und Prüfung findest du unter Kontakte."
        case .unverified: return "Vergleicht und bestätigt eure Sicherheitsnummern, bevor du eine Nachricht sendest."
        case nil: return "Füge den Kontakt hinzu und prüfe seine Identität über einen vertrauten zweiten Kanal."
        case .verified: return isRelayAllowed ? "Schreibe deine erste Nachricht." : "Aktiviere die Verbindung unter Privatsphäre, um mit diesem Kontakt zu schreiben."
        }
    }

    private var icon: String {
        guard isPeerConversation else { return "note.text" }
        switch peerTrustState {
        case .blocked: return "hand.raised"
        case .unverified, nil: return "person.crop.circle.badge.questionmark"
        case .verified: return isRelayAllowed ? "bubble.left.and.bubble.right" : "pause.circle"
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 48, weight: .semibold))
                .foregroundStyle(Color.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
    }
}

private struct EmptySearchState: View {
    let query: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(Color.secondary)
            Text("Keine Treffer")
                .font(.headline)
            Text("Für „\(query.trimmingCharacters(in: .whitespacesAndNewlines))“ wurde in diesem Chat nichts gefunden.")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
    }
}

private struct MessageBubble: View {
    @ObservedObject var service: ConversationService
    let conversationID: UUID
    let message: ChatMessage
    let isLocalNote: Bool
    let onShowDetails: () -> Void
    let onPreviewAttachment: (ChatAttachment) -> Void
    @State private var attachmentImage: UIImage?
    @State private var showDeleteConfirmation = false

    var body: some View {
        HStack(alignment: .bottom) {
            if message.isIncoming == false {
                Spacer(minLength: 48)
            }

            VStack(alignment: message.isIncoming ? .leading : .trailing, spacing: 5) {
                VStack(alignment: message.isIncoming ? .leading : .trailing, spacing: 4) {
                    if message.isStarred {
                        Label("Markiert", systemImage: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(PrivateChatDesign.brandPurple)
                    }

                    if let attachment = message.attachment {
                        Button {
                            onPreviewAttachment(attachment)
                        } label: {
                            attachmentLabel(attachment)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(attachment.kind.localizedTitle) öffnen")
                    }

                    if message.body.isEmpty == false {
                        Text(message.body)
                            .font(.body)
                            .foregroundStyle(PrivateChatDesign.textPrimary)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(bubbleBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(message.isIncoming ? PrivateChatDesign.subtleBorder : statusTint.opacity(0.35), lineWidth: 1)
                }
                .contextMenu {
                    Button {
                        PrivateRoomClipboard.copy(message.body)
                    } label: {
                        Label("Kopieren", systemImage: "doc.on.doc")
                    }

                    Button {
                        service.toggleMessageStarred(messageID: message.id, conversationID: conversationID)
                    } label: {
                        Label(message.isStarred ? "Markierung entfernen" : "Markieren", systemImage: message.isStarred ? "star.slash" : "star")
                    }

                    Button {
                        onShowDetails()
                    } label: {
                        Label("Details", systemImage: "info.circle")
                    }

                    if message.isIncoming == false && (message.status == .failed || message.status == .queued) {
                        Button {
                            Task { await service.retryMessage(messageID: message.id, conversationID: conversationID) }
                        } label: {
                            Label("Erneut senden", systemImage: "arrow.clockwise")
                        }
                    }

                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Label("Lokal löschen …", systemImage: "trash")
                    }
                }

                HStack(spacing: 5) {
                    Text(message.createdAt, style: .time)
                    if message.isIncoming == false {
                        Label(statusTitle, systemImage: statusIcon)
                            .foregroundStyle(statusTint)
                            .accessibilityLabel(statusTitle)
                    } else if message.readAt != nil {
                        Image(systemName: "eye")
                    }
                }
                .font(.caption2)
                .foregroundStyle(Color.secondary)
            }
            .task(id: message.attachment?.id) {
                guard let attachment = message.attachment, attachment.kind == .image else {
                    attachmentImage = nil
                    return
                }
                attachmentImage = (try? service.attachmentData(for: attachment)).flatMap {
                    try? PrivateRoomImageDecoder.thumbnail(from: $0, maximumDimension: 880)
                }
            }

            if message.isIncoming {
                Spacer(minLength: 48)
            }
        }
        .confirmationDialog("Nachricht lokal löschen?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Auf diesem Gerät löschen", role: .destructive) {
                service.deleteMessage(messageID: message.id, conversationID: conversationID)
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Diese Nachricht und ihr zugehöriger lokaler Anhang werden entfernt. Bereits erhaltene Kopien beim Kontakt werden nicht gelöscht. Die Aktion kann nicht rückgängig gemacht werden.")
        }
    }

    private var bubbleBackground: some ShapeStyle {
        AnyShapeStyle(message.isIncoming ? PrivateChatDesign.canvasHigh : PrivateChatDesign.canvasElevated)
    }

    private var statusTitle: String {
        if isLocalNote { return message.status == .failed ? "Lokaler Fehler" : "Lokal gespeichert" }
        return message.status.localizedTitle
    }

    private var statusIcon: String {
        if isLocalNote { return message.status == .failed ? "exclamationmark.triangle" : "lock.doc" }
        return message.status.systemImageName
    }

    private var statusTint: Color {
        switch message.status {
        case .failed: return PrivateChatDesign.danger
        case .queued, .sending: return isLocalNote ? PrivateChatDesign.brandCyan : PrivateChatDesign.warning
        case .sentToRelay, .sent, .delivered: return PrivateChatDesign.brandCyan
        }
    }

    @ViewBuilder
    private func attachmentLabel(_ attachment: ChatAttachment) -> some View {
        if attachment.kind == .image, let attachmentImage {
            Image(uiImage: attachmentImage)
                .resizable()
                .scaledToFill()
                .frame(width: 220, height: 165)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        } else {
            HStack(spacing: 12) {
                Image(systemName: attachment.kind.systemImageName)
                    .font(.title2)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(attachment.fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file))
                        .font(.caption)
                        .opacity(0.78)
                }
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption)
                    .opacity(0.72)
            }
            .foregroundStyle(PrivateChatDesign.textPrimary)
            .frame(maxWidth: 220, alignment: .leading)
            .padding(.vertical, 4)
        }
    }
}

private struct MessageDetailView: View {
    @ObservedObject var service: ConversationService
    let conversationID: UUID
    let message: ChatMessage
    @Environment(\.dismiss) private var dismiss

    private var isLocalNote: Bool {
        guard let conversation = service.conversations.first(where: { $0.id == conversationID }) else { return false }
        return conversation.conversation.peerID == nil
    }

    var body: some View {
        NavigationStack {
            List {
                SwiftUI.Section {
                    Text(message.body)
                        .textSelection(.enabled)
                    if let attachment = message.attachment {
                        LabeledContent("Anhang", value: attachment.fileName)
                        LabeledContent("Anhangstyp", value: attachment.kind.localizedTitle)
                        LabeledContent(
                            "Größe",
                            value: ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file)
                        )
                    }
                    LabeledContent("Richtung", value: message.isIncoming ? "Eingehend" : "Ausgehend")
                    LabeledContent("Status", value: isLocalNote
                        ? (message.status == .failed ? "Lokaler Fehler" : "Lokal gespeichert")
                        : message.status.localizedTitle)
                    LabeledContent("Erstellt") {
                        Text(message.createdAt, format: .dateTime.day().month().year().hour().minute().second())
                    }
                    if let readAt = message.readAt {
                        LabeledContent("Gelesen") {
                            Text(readAt, format: .dateTime.day().month().year().hour().minute().second())
                        }
                    }
                    LabeledContent("Message ID") {
                        Text(message.id.uuidString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("Nachricht")
                }

                SwiftUI.Section {
                    Button {
                        PrivateRoomClipboard.copy(message.body)
                    } label: {
                        Label("Text kopieren", systemImage: "doc.on.doc")
                    }

                    Button {
                        service.toggleMessageStarred(messageID: message.id, conversationID: conversationID)
                        dismiss()
                    } label: {
                        Label(message.isStarred ? "Markierung entfernen" : "Nachricht markieren", systemImage: message.isStarred ? "star.slash" : "star")
                    }

                    if message.isIncoming == false && (message.status == .failed || message.status == .queued) {
                        Button {
                            Task {
                                await service.retryMessage(messageID: message.id, conversationID: conversationID)
                                dismiss()
                            }
                        } label: {
                            Label("Erneut senden", systemImage: "arrow.clockwise")
                        }
                    }
                } header: {
                    Text("Aktionen")
                }
            }
            .navigationTitle("Nachricht")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }
}

private struct PendingMedia: Identifiable {
    let id = UUID()
    let data: Data
    let kind: ChatAttachmentKind
    let fileName: String
    let mimeType: String

    static func image(data: Data, fileName: String) throws -> PendingMedia {
        let image = try PrivateRoomImageDecoder.thumbnail(from: data)
        return try Self.image(image: image, fileName: fileName)
    }

    static func image(image: UIImage, fileName: String) throws -> PendingMedia {
        let maximumDimension: CGFloat = 2_048
        let scale = min(1, maximumDimension / max(image.size.width, image.size.height))
        let targetSize = CGSize(
            width: max(1, image.size.width * scale),
            height: max(1, image.size.height * scale)
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let normalized = renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        var quality: CGFloat = 0.84
        var encoded = normalized.jpegData(compressionQuality: quality)
        while let current = encoded,
              current.count > ConversationService.maximumAttachmentBytes,
              quality > 0.34 {
            quality -= 0.10
            encoded = normalized.jpegData(compressionQuality: quality)
        }
        guard let encoded, encoded.count <= ConversationService.maximumAttachmentBytes else {
            throw PrivateChatError.attachmentTooLarge(maximumBytes: ConversationService.maximumAttachmentBytes)
        }
        return PendingMedia(data: encoded, kind: .image, fileName: fileName, mimeType: "image/jpeg")
    }

    static func video(
        data: Data,
        fileName: String,
        mimeType: String = "video/quicktime"
    ) throws -> PendingMedia {
        guard data.isEmpty == false else {
            throw PrivateChatError.attachmentUnavailable
        }
        guard data.count <= ConversationService.maximumAttachmentBytes else {
            throw PrivateChatError.attachmentTooLarge(maximumBytes: ConversationService.maximumAttachmentBytes)
        }
        return PendingMedia(data: data, kind: .video, fileName: fileName, mimeType: mimeType)
    }

    static func document(data: Data, fileName: String, mimeType: String) throws -> PendingMedia {
        guard data.isEmpty == false else {
            throw PrivateChatError.attachmentUnavailable
        }
        guard data.count <= ConversationService.maximumAttachmentBytes else {
            throw PrivateChatError.attachmentTooLarge(maximumBytes: ConversationService.maximumAttachmentBytes)
        }
        let normalizedName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedName.isEmpty == false else {
            throw PrivateChatError.unsupportedAttachment
        }
        return PendingMedia(
            data: data,
            kind: .document,
            fileName: normalizedName,
            mimeType: mimeType
        )
    }
}

private extension ChatAttachmentKind {
    var localizedTitle: String {
        switch self {
        case .image:
            return "Foto"
        case .video:
            return "Video"
        case .document:
            return "Datei"
        }
    }

    var systemImageName: String {
        switch self {
        case .image:
            return "photo.fill"
        case .video:
            return "play.rectangle.fill"
        case .document:
            return "doc.fill"
        }
    }

    var fallbackFileExtension: String {
        switch self {
        case .image:
            return "jpg"
        case .video:
            return "mov"
        case .document:
            return "bin"
        }
    }
}

private struct VideoTransfer: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { transfer in
            VideoTransfer(data: try await PrivateRoomAttachmentImport.readBounded(
                transfer.file, maximumBytes: ConversationService.maximumAttachmentBytes))
        }
    }
}

private struct ImageTransfer: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { transfer in
            ImageTransfer(data: try await PrivateRoomAttachmentImport.readBounded(
                transfer.file, maximumBytes: 32 * 1_048_576))
        }
    }
}

/// File size can change after a metadata check. Bound the actual read too.
enum PrivateRoomAttachmentImport {
    static func readBounded(_ url: URL, maximumBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var result = Data()
        while let chunk = try handle.read(upToCount: min(65_536, maximumBytes + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= maximumBytes else {
                throw PrivateChatError.attachmentTooLarge(maximumBytes: maximumBytes)
            }
        }
        guard !result.isEmpty else { throw PrivateChatError.attachmentUnavailable }
        return result
    }
}

private enum CameraCapture {
    case image(UIImage)
    case video(Data)
}

private enum CameraCaptureError: LocalizedError {
    case missingResult

    var errorDescription: String? {
        "Die Kameraaufnahme konnte nicht gelesen werden."
    }
}

private struct CameraMediaPicker: UIViewControllerRepresentable {
    let onCancel: () -> Void
    let onResult: (Result<CameraCapture, Error>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCancel: onCancel, onResult: onResult)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.delegate = context.coordinator
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeMedium
        picker.videoMaximumDuration = 10
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onCancel: () -> Void
        let onResult: (Result<CameraCapture, Error>) -> Void

        init(onCancel: @escaping () -> Void, onResult: @escaping (Result<CameraCapture, Error>) -> Void) {
            self.onCancel = onCancel
            self.onResult = onResult
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onCancel()
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                onResult(.success(.image(image)))
                return
            }
            if let url = info[.mediaURL] as? URL {
                do {
                    let data = try PrivateRoomAttachmentImport.readBounded(url, maximumBytes: ConversationService.maximumAttachmentBytes)
                    onResult(.success(.video(data)))
                } catch {
                    onResult(.failure(error))
                }
                return
            }
            onResult(.failure(CameraCaptureError.missingResult))
        }
    }
}

private struct AttachmentPreviewSheet: View {
    @ObservedObject var service: ConversationService
    let attachment: ChatAttachment
    let userSessionID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var previewURL: URL?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if let previewURL {
                    QuickLookPreview(url: previewURL)
                } else if let errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle)
                        Text("Vorschau nicht verfügbar")
                            .font(.headline)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                } else {
                    ProgressView("Anhang wird entschlüsselt …")
                }
            }
            .navigationTitle(attachment.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .task(id: attachment.id) {
            guard !Task.isCancelled, service.isCurrentUserSession(userSessionID) else { return }
            preparePreview()
        }
        .onDisappear {
            removePreviewFile()
        }
    }

    private func preparePreview() {
        do {
            let data = try service.attachmentData(for: attachment)
            let fileExtension = URL(fileURLWithPath: attachment.fileName).pathExtension
            let suffix = fileExtension.isEmpty ? attachment.kind.fallbackFileExtension : fileExtension
            previewURL = try PrivateRoomPreviewFiles.write(data, fileExtension: suffix)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removePreviewFile() {
        guard let previewURL else { return }
        PrivateRoomPreviewFiles.remove(previewURL)
        self.previewURL = nil
    }
}

private struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {
        context.coordinator.url = url
        uiViewController.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}


private struct PrivacyComposerTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .label
        view.tintColor = UIColor(SecureChatDesign.brandCyan)
        view.autocapitalizationType = .sentences
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.textContentType = nil
        view.dataDetectorTypes = []
        view.returnKeyType = .default
        view.font = UIFont.preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = true
        view.accessibilityLabel = placeholder
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.text = $text
        if uiView.text != text { uiView.text = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(140, max(44, height)))
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textViewDidChange(_ textView: UITextView) {
            if text.wrappedValue != textView.text { text.wrappedValue = textView.text }
        }
    }
}
