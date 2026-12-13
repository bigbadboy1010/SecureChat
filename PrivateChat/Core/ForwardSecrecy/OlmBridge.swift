import Foundation
import PrivateRoomOlm

/// This bridge owns no cryptographic construction: vodozemac performs 3DH,
/// chain advancement, skipped-key handling, authentication, and key erasure.
enum OlmBridge {
    struct Result {
        let state: String
        let identity: String?
        let keys: [String: String]?
        let sessionID: String?
        let message: OlmWireMessage?
        let plaintext: String?
    }
    static func execute(_ action: String, state: String? = nil, parameters: [String: Any] = [:]) throws -> Result {
        var request = parameters
        request["action"] = action
        if let state { request["state"] = try JSONSerialization.jsonObject(with: Data(state.utf8)) }
        let bytes = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
        guard bytes.count <= 16 * 1_048_576 else { throw ForwardSecretError.capacity(.engineState) }
        let pointer = bytes.withUnsafeBytes { buffer in pr_olm_execute(buffer.bindMemory(to: UInt8.self).baseAddress, bytes.count) }
        guard let pointer else { throw ForwardSecretError.engine("unavailable") }
        defer { pr_olm_free(pointer) }
        let response = Data(bytes: pointer, count: strlen(pointer))
        guard let object = try JSONSerialization.jsonObject(with: response) as? [String: Any] else { throw ForwardSecretError.engine("response") }
        if let code = object["error"] as? String {
            switch code {
            case "peer_capacity": throw ForwardSecretError.capacity(.contacts)
            case "session_capacity": throw ForwardSecretError.capacity(.sessions)
            case "key_capacity": throw ForwardSecretError.capacity(.prekeys)
            default: throw ForwardSecretError.engine(code)
            }
        }
        guard let newState = object["state"] else { throw ForwardSecretError.engine("missing_state") }
        let stateBytes = try JSONSerialization.data(withJSONObject: newState, options: [.sortedKeys])
        var message: OlmWireMessage?
        if let value = object["message"] { message = try JSONDecoder().decode(OlmWireMessage.self, from: JSONSerialization.data(withJSONObject: value)) }
        return Result(state: String(decoding: stateBytes, as: UTF8.self), identity: object["identity"] as? String,
                      keys: object["keys"] as? [String: String], sessionID: object["session_id"] as? String,
                      message: message, plaintext: object["plaintext"] as? String)
    }
}

enum ForwardSecretCapacity: Equatable, Sendable {
    case messageOutbox
    case receiptOutbox
    case inboundJournal
    case pendingClaims
    case storedState
    case engineState
    case contacts
    case sessions
    case prekeys

    var localizedDescription: String {
        switch self {
        case .messageOutbox:
            return "Der verschlüsselte Postausgang ist voll. Warte auf Zustellbestätigungen oder lösche nicht mehr benötigte ausstehende Nachrichten."
        case .receiptOutbox:
            return "Zu viele Empfangsbestätigungen warten auf den Relay-Abschluss. Prüfe die Verbindung und versuche den Abruf erneut."
        case .inboundJournal:
            return "Zu viele empfangene Pakete warten auf ihren sicheren Abschluss. Prüfe die Verbindung und versuche den Abruf erneut."
        case .pendingClaims:
            return "Zu viele Kontaktverbindungen warten auf Einmalschlüssel. Schließe bestehende Verbindungen ab oder entferne nicht mehr benötigte Kontakte."
        case .storedState, .engineState:
            return "Der geschützte Sitzungsspeicher hat seine Größenbegrenzung erreicht. Ausstehende Übertragungen müssen zuerst abgeschlossen werden."
        case .contacts:
            return "Die Grenze gespeicherter Kontaktsitzungen ist erreicht. Entferne nicht mehr benötigte Kontakte, bevor du weitere verbindest."
        case .sessions:
            return "Für diesen Kontakt sind zu viele Sitzungen gespeichert. Eine ausdrücklich bestätigte erneute Kontaktprüfung ist erforderlich."
        case .prekeys:
            return "Der Einmalschlüsselspeicher ist vorübergehend voll. Vorhandene Schlüssel müssen zunächst genutzt oder sicher abgelaufen sein."
        }
    }
}

enum ForwardSecretError: LocalizedError {
    case engine(String), unavailable, identityChanged, invalidBundle, persistence
    case capacity(ForwardSecretCapacity)
    case receiptNotPending
    case reverificationRequired
    var errorDescription: String? {
        switch self {
        case .engine: return "Die geschützte Sitzung konnte die Nachricht nicht verarbeiten. Es wird keine schwächere Verschlüsselung verwendet."
        case .unavailable: return "Der Kontakt muss die neue PrivateRoom-Version installieren und einmal online entsperren, damit Einmalschlüssel verfügbar sind."
        case .identityChanged: return "Der Sitzungsschlüssel des Kontakts hat sich geändert. Senden wurde zum Schutz deiner Nachrichten gestoppt."
        case .invalidBundle: return "Die Einmalschlüssel des Kontakts konnten nicht authentifiziert werden."
        case .persistence: return "Der geschützte Sitzungszustand konnte nicht dauerhaft gespeichert werden. PrivateRoom bleibt gesperrt."
        case .capacity(let capacity): return capacity.localizedDescription
        case .receiptNotPending: return "Für diese Nachricht ist keine ausstehende Empfangsbestätigung vorhanden."
        case .reverificationRequired: return "Vergleiche die Sicherheitsnummer dieses Kontakts erneut, bevor du seine geschützte Sitzung zurücksetzt."
        }
    }
}
struct OlmWireMessage: Codable, Equatable { let type: Int; let body: String }
struct OlmWireEnvelope: Codable { let version: Int; let identity: String; let sessionID: String; let message: OlmWireMessage }
struct OlmPrekey: Codable, Equatable { let id: String; let key: String; let expiresAt: String; let signatureBase64: String }
struct OlmPrekeyStatus: Codable { let identity: String?; let sequence: Int; let available: Int }
struct OlmPrekeyBatch: Codable { let identity: String; let identitySignatureBase64: String; let sequence: Int; let keys: [OlmPrekey] }
struct OlmPrekeyClaim: Codable { let requester: String; let recipientID: String; let claimID: UUID; let identity: String; let identitySignatureBase64: String; let prekey: OlmPrekey }

enum OlmCommitment {
    static func data(_ fields: [String]) -> Data {
        var bytes = Data()
        for field in fields {
            let value = Data(field.utf8)
            var size = UInt32(value.count).bigEndian
            withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
            bytes.append(value)
        }
        return bytes
    }
}
