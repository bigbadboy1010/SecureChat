import Foundation
import CoreGraphics

/// A search result carries its exact destination; opening a chat must not lose
/// the message the person selected.
struct ChatNavigationTarget: Hashable {
    let conversationID: UUID
    var messageID: UUID? = nil
    var searchQuery: String = ""
}

struct ChatSearchResult: Equatable {
    let messageID: UUID
    let matchingMessageCount: Int
    let preview: String
}

struct ChatDaySection: Identifiable {
    let id: UUID
    let day: Date
    var messages: [ChatMessage]
}

enum ChatPresentationPolicy {
    static func search(messages: [ChatMessage], query: String) -> ChatSearchResult? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let matches = messages.filter {
            $0.body.localizedCaseInsensitiveContains(query)
                || ($0.attachment?.fileName.localizedCaseInsensitiveContains(query) ?? false)
        }
        guard let latest = matches.last else { return nil }
        return ChatSearchResult(
            messageID: latest.id,
            matchingMessageCount: matches.count,
            preview: latest.body.isEmpty ? (latest.attachment?.fileName ?? "") : latest.body
        )
    }

    static func days(messages: [ChatMessage], calendar: Calendar = .current) -> [ChatDaySection] {
        var sections: [ChatDaySection] = []
        for message in messages {
            let day = calendar.startOfDay(for: message.createdAt)
            if sections.last?.day == day {
                sections[sections.count - 1].messages.append(message)
            } else {
                sections.append(ChatDaySection(id: message.id, day: day, messages: [message]))
            }
        }
        return sections
    }

    static func isNearBottom(bottom: CGFloat, viewportHeight: CGFloat, tolerance: CGFloat = 88) -> Bool {
        guard bottom.isFinite, viewportHeight.isFinite, viewportHeight > 0 else { return false }
        return bottom <= viewportHeight + tolerance
    }

    /// Lazy layout alone is not visibility. Require a meaningful portion of the
    /// message inside the actual scroll viewport, including for very tall text.
    static func isVisible(_ frame: CGRect, viewportHeight: CGFloat) -> Bool {
        guard !frame.isNull, frame.height.isFinite, frame.height > 0,
              frame.minY.isFinite, viewportHeight.isFinite, viewportHeight > 0 else { return false }
        let visibleHeight = max(0, min(frame.maxY, viewportHeight) - max(frame.minY, 0))
        return visibleHeight >= min(frame.height, 120) * 0.6
    }

    static func shouldFollowNewMessage(isNearBottom: Bool, isSearching: Bool, hasSearchDestination: Bool) -> Bool {
        isNearBottom && !isSearching && !hasSearchDestination
    }
}
