import Foundation

final class InMemoryMessageStore: MessageStoring {
    private var conversations: [StoredConversation]
    private var snapshot = MessageStoreSnapshot()

    init(conversations: [StoredConversation] = []) {
        self.conversations = conversations
        self.snapshot.conversations = conversations
    }

    func load() throws -> [StoredConversation] {
        conversations
    }

    func save(_ conversations: [StoredConversation]) throws {
        self.conversations = conversations
        self.snapshot.conversations = conversations
    }

    func loadSnapshot() throws -> MessageStoreSnapshot { snapshot }

    func saveSnapshot(_ snapshot: MessageStoreSnapshot) throws {
        self.snapshot = snapshot
        conversations = snapshot.conversations
    }
}
