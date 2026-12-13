import Foundation

enum SafetyNumberPresentation {
    /// SC3 is the format label, not fingerprint material. All sixteen
    /// four-character groups must still be compared; malformed input is never
    /// presented as a confirmable identity.
    static func comparisonGroups(for number: String) -> [String] {
        let tokens = number.split(separator: " ").map(String.init)
        guard tokens.count == 17, tokens.first == "SC3" else { return [] }
        let groups = Array(tokens.dropFirst())
        guard groups.allSatisfy({ group in
            group.utf8.count == 4 && group.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...70).contains(byte)
            }
        }) else { return [] }
        return groups
    }
}
