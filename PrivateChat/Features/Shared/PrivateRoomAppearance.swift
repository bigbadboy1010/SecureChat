import SwiftUI

enum PrivateRoomAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let preferenceKey = "PrivateRoom.appearance.v1"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "Wie das Gerät")
        case .light: return String(localized: "Hell")
        case .dark: return String(localized: "Dunkel")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
