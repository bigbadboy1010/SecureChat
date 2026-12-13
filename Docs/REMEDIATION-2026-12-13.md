# PrivateRoom: technische und optische Korrekturen vom 13. Dezember 2026

## Auftrag und Ausgangspunkt

Der Eigentümer hat die Korrekturen nach dem kritischen Review ausdrücklich beauftragt und die Dokumentation in GitHub verlangt. Dieser Arbeitsstand führt die bestehende, noch nicht gemergte Sicherheitsarbeit aus PR #5 weiter; er ersetzt sie nicht durch den älteren Main-Stand.

- Ausgangscommit des Sicherheitszweigs: `53ee6f0d1ac33d66b3a99a1dc1a0671ca09736b9`.
- Vergleichsstand von Main: `d8fc81be73ab6f1693ed6cb52af6484aab408c90`.
- Neue Quellversion: **1.5.3 (20)**.
- Implementierung, Migrationen und Testbelege werden gemeinsam in diesem Branch geführt. Dieses Dokument behauptet keine Freigabe zur Verteilung.

## Umgesetzte Korrekturen

| Befund | Änderung | Nachweis/prüfbarer Code |
|---|---|---|
| Bestätigungen belegten den gemeinsamen 512-Paket-Speicher bis zum Ablauf | Getrennte Kontingente für 384 Nutzpakete und 128 Empfangsbestätigungen; Abschluss räumt Journal und zugehörige Bestätigung gemeinsam auf | `ForwardSecretService`, `ForwardSecretLifecycleTests` |
| Ein UI-Wechsel konnte einen Sendetask abbrechen und eine Nachricht im Zustand „Senden“ zurücklassen | Dauerhafte lokale Annahme liefert unmittelbar ein Ergebnis; der Service besitzt und dedupliziert den Sendetask. Sperren stellt noch laufende Nachrichten wieder in die Warteschlange | `ConversationService`, `UserSessionPrivacyTests` |
| Ein verspäteter Entwurfsspeichervorgang konnte nach Senden/Löschen alten Text zurückbringen | Service-eigene Entwurfsstufe mit 350-ms-Debounce und Revisionsnummer; Sperren schreibt ausstehende Änderungen vor der Sitzungsinvalidierung | `stageDraft`, `flushPendingDrafts`, Lebenszyklustests |
| Gelöschte Nachrichten konnten durch noch einmal gelieferte Relay-Pakete zurückkehren | Löschmarkierungen werden atomar mit der Historie verschlüsselt gespeichert und bei erneutem Empfang berücksichtigt | `MessageStoreSnapshot`, `EncryptedMessageStore`, Wiederanlauftests |
| Nach Kontakt-/Chatlöschung konnten Entwürfe oder Kryptozustände zurückbleiben | Persistierte Aufräumaufträge erlauben einen sicheren Wiederanlauf über getrennte verschlüsselte Stores und Anhangsdateien hinweg; explizite Kontaktlöschung entfernt Peer-Sitzungen | Snapshot-Journale, `forget_peer`, Fehler-Injektion |
| Historie und Olm-Pickles waren bereits vor erfolgreicher Authentifizierung geladen | Vorher nur Sicherheitskonfiguration; sensible Zustände werden nach dem Entsperren geladen und nach erfolgreichem Sperren aus dem Service entfernt | `AppContainerPrivacyTests`, `prepareUserSession`, `suspendSensitiveState` |
| Anhang und lange Bildunterschrift konnten die verschlüsselte Paketgröße überschreiten | Prüfung der tatsächlichen Nutzlastgrenzen und zusätzliche 128-KiB-Prüfung des fertigen Relay-Pakets; UI wird nach dauerhafter Annahme wieder bedienbar | Anhangs-/Crypto-Grenztests |
| Veraltete Kryptodependencies und unvollständiges Inventar | vodozemac 0.11.2, gezielte transitive Updates, realer Cargo-Graph, RustSec-Scan, vollständige Lizenzdateien | `Cargo.lock`, `Docs/SBOM.md`, `dependencies`-Workflow |
| Alte vorgebaute Kryptobibliotheken konnten trotz neuer Quellen weiterverwendet werden | Quell- und Artefakthashes, vollständiger macOS-Neubau in CI und lokale Xcode-Verifikation | `crypto-artifacts.py`, Manifest-Schema 2, Buildphase |
| Suchtreffer öffneten nur den Chat; Scrollposition und Gelesenstatus waren unpräzise | Navigation zur konkreten Nachricht, Hervorhebung, Tagesabschnitte, tatsächlicher sichtbarer Bereich und zurückhaltendes automatisches Scrollen | `ChatPresentationPolicy`, zugehörige Tests |
| Starre Darstellung und unklarer Kontaktablauf | Adaptive iPad-Spalten, System/Hell/Dunkel, semantische Farben, kompakter Statusbereich, eigener QR-Code und geführte Identitätsprüfung | Chat-, Pairing- und Settings-Views |
| SC3-Präfix wirkte wie ein zu bestätigender Fingerprint-Teil | Präfix separat, 16 tatsächliche Fingerprint-Gruppen; unvollständige oder fehlerhafte Darstellung kann nicht bestätigt werden | `SafetyNumberPresentation`, Parsertests |
| Aufbewahrungsoberfläche suggerierte eine nicht vorhandene Automatik | Manuelle Bereinigung ausdrücklich als solche bezeichnet | `SettingsView`, `ChatDetailsView` |

## Zustands- und Migrationsregeln

### Empfangsbestätigungen und Wiederholung

Solange der Abschluss des ursprünglichen Relay-Pakets nicht bestätigt ist, bleiben das entschlüsselte Eingangsjournal und das bereits erzeugte Bestätigungspaket verfügbar. Eine Wiederholung verwendet dieselbe Paket-ID, denselben Ciphertext und dieselbe Signatur. Vor dem Relay-ACK wird die Abschlussabsicht dauerhaft gespeichert. Aktive Absichten werden nach Lock/Absturz unabhängig von einer erneuten Inbox-Lieferung wiederaufgenommen; ein bereits erfolgreich entfernter Relay-Eintrag lässt sich idempotent abschließen. Nach erfolgreichem Relay-ACK entfernt ein persistierter Zustandsübergang das Originaljournal und, wenn kein weiteres zugehöriges Journal existiert, die Bestätigung. Das gilt auch für mehrteilige Anhänge.

Die Migration behält alte Digest-Kanonisierung bei. Alte Bestätigungen ohne noch aktives Originaljournal werden bereinigt; aktive Vorgänge behalten ihre exakten Pakete. Zusätzlich zu Paketanzahlen begrenzen getrennte Byte-Budgets Nutzpakete, Bestätigungen, Eingangsjournale und Engine-Zustand. Kapazitätsfehler nennen den betroffenen Bereich und bieten einen konkreten nächsten Schritt, statt einen allgemeinen Sitzungsfehler anzuzeigen.

### Lokale Löschung

Der bisherige verschlüsselte Array-Store kann weiter gelesen werden; der neue Snapshot umfasst Historie, Löschmarkierungen und ausstehende Aufräumaufträge. Die Markierungen sind an Sender und Nachrichten-ID gebunden. Ihre Laufzeit deckt die zulässige Paketlebenszeit plus Zeitabweichung ab; abgelaufene Einträge werden entfernt. Die Prüfung ersetzt weder Authentifizierung noch Ablaufprüfung des empfangenen Pakets.

Anhangsdateien haben ebenfalls ein dauerhaftes Löschjournal. Es berücksichtigt verbleibende Referenzen, wiederholt fehlgeschlagene Dateilöschungen nach authentifiziertem Laden und schließt bereits gelöschte Dateien nach einem Absturz idempotent ab.

Löschen ist lokal: bereits beim Empfänger gespeicherte Kopien werden dadurch nicht entfernt. Kontaktblockierung hält Identitätsbindungen fest; nur ausdrückliche Kontaktlöschung räumt die Peer-Sitzungen vollständig auf. Der Rust-Vorgang verändert die eigene Identität und die eigenen Einmalschlüssel dabei nicht.

### Sperren und Fehler

Sensitive Daten werden erst nach erfolgreicher Authentifizierung geladen. Die vorhandene Sperrung bei inaktiver App bleibt erhalten. Der Service schreibt gestufte Entwürfe zuerst, beendet Sitzungstasks und gibt danach erfolgreich gespeicherte sensible Zustände frei. Bei einem Speicherfehler wird nicht so getan, als sei die Änderung erfolgreich gesichert; der notwendige Reparaturzustand bleibt gesperrt erhalten.

Der kritische Fehler-Observer verriegelt die Oberfläche sofort, ruft aber nicht synchron aus einem `@Published`-`willSet` in die Service-Persistenz zurück. Ein nachgelagerter MainActor-Schritt sieht den vollständig gesetzten Fehler; damit bleiben der letzte nicht gespeicherte Entwurf und eine noch nicht gespeicherte Kontaktblockierung für die Reparatur erhalten. Zwei Container-Regressionen prüfen diesen vollständigen Publisher-/Sperrpfad.

Die Langzeitidentität wird weiterhin über den bestehenden gerätegebundenen Schlüsselbundpfad geladen. Diese Änderung behauptet weder hardwaregestützte Zeroization aller Swift-Kopien noch eine neue biometrisch versiegelte Keychain-Architektur.

## Oberfläche und Sprachen

Die Oberfläche verwendet adaptive semantische Farben mit Hell-/Dunkel-Palette, bleibt auf iPhone einspaltig und nutzt auf iPad eine passende Listen-/Detaildarstellung. Suchtreffer transportieren ihre Nachrichten-ID. Datumstrenner und Zeitangaben erleichtern das Lesen längerer Verläufe; eintreffende Nachrichten sollen einen Nutzer beim Lesen älterer Inhalte nicht an das Ende versetzen.

Der Kontaktablauf führt vom eigenen QR-Code bzw. Scan zur vollständigen Sicherheitsnummer. Import ist keine Verifikation. Ein Gerät muss die Identität des anderen weiterhin ausdrücklich prüfen; eine leere/fehlerhafte Sicherheitsnummer lässt sich nicht bestätigen.

Der neue String Catalog verwendet Deutsch als Quellsprache und enthält Englisch/Französisch für zentrale Navigation, Darstellung, Kontakte und Aufbewahrungsaktionen. Das ist eine begonnene Lokalisierung, keine vollständige Übersetzung sämtlicher dynamischer Fehler- und Diagnosemeldungen.

## Ausgeführte Validierung

| Prüfung | Aktueller Beleg |
|---|---|
| Rust, gepinnte Quellen und Lockfile | **7/7 Tests erfolgreich**, Rust 1.90.0; bestehende vier Regressionen und drei neue `forget_peer`-Tests |
| Release-Tooling | **4/4 Tests erfolgreich**: korrekte Bindung akzeptiert, geänderte Quellen/binäre Dateien/Altmanifest abgewiesen |
| cargo-audit 0.23.0 | **0 bekannte Schwachstellen**, keine ignorierten Advisories, keine Warnungen; Datenbankcommit `9af89d8dc6de67777f9d58b78106c8add835ea2b`, Stand 11.12.2026 |
| SBOM | 79 Registry-Pakete und lokale Bridge, mit aufgelöstem Abhängigkeitsgraph erzeugt |
| Native Swift-Tests und Release-Kompilierung | **233/233 XCTest-Tests erfolgreich**, Debug/Testbundle und iPhoneOS-Release erfolgreich; [Run 49133738902](https://github.com/bigbadboy1010/SecureChat/actions/runs/49133738902), Quellcommit `1faa2632aff9d2413321f87265c2a5a5bd47fca6` |
| Native Oberflächenbilder | **12/12 Renderings erzeugt und visuell geprüft**: Chats, Gespräch und Kontakte, jeweils Phone/Tablet und Hell/Dunkel; synthetische Viewports, kein physischer Bedienungstest |
| Dependency-CI desselben Quellcommits | [Run 49133738935 erfolgreich](https://github.com/bigbadboy1010/SecureChat/actions/runs/49133738935) |

Der erste vollständige native Lauf [49128432313](https://github.com/bigbadboy1010/SecureChat/actions/runs/49128432313) stoppte vor XCTest, weil Xcodes Script-Sandbox den Zugriff auf `ARTIFACTS.json` abwies. Die gelesenen Dateien und Verzeichnisse sind nun einzeln als Build-Eingaben deklariert; `ENABLE_USER_SCRIPT_SANDBOXING` bleibt aktiv. Dieser fehlgeschlagene Lauf zählt nicht als Test-Pass. Die CI kompiliert App/Tests und Release vor dem Simulatorstart, verwendet eine frische temporäre Simulator-Datenbasis und begrenzt den Boot auf zehn Minuten. Die neu hinzugefügten Lebenszyklustests decken insbesondere mehr als 1.000 Receipt-Abschlüsse, exakte Wiederholungen nach Neustart, Kapazitätsgrenzen, Fehler beim Speichern, Entwurfsrennen, lokale Löschung/Wiederzustellung und Laden erst nach Authentifizierung ab.

Der nachfolgende Lauf [49131353645](https://github.com/bigbadboy1010/SecureChat/actions/runs/49131353645) auf Commit `74a02f11dea37237bfb62a9ba015ca6c64b63dc4` kompilierte App/Testbundle und die iPhoneOS-Release-Konfiguration erfolgreich. XCTest führte **233 Tests mit zwei Fehlern** aus; dieser Lauf ist ebenfalls kein Gesamt-Pass. Eine Testannahme zum Wiederentsperren innerhalb des zuvor stornierten service-eigenen Sendetasks wurde korrigiert: Der stornierte Task muss abgewiesen werden, der neue authentifizierte UI-Task darf eine neue Sitzung öffnen. Der zweite Fehler deckte eine tatsächlich überschriebene Anhangs-Cleanup-Diagnose auf; beide aufeinanderfolgenden Fehler bleiben jetzt erhalten. Die ursprünglichen Schutz-Assertions wurden beibehalten.

Die vier nativen Renderingtests dieses früheren Laufs erzeugten zwölf synthetische Ansichten. Bei der visuellen Prüfung wurden die Avatarzentrierung und die platzsparende lokale Notizkennzeichnung korrigiert. Der abgeschnittene Phone-Composer ließ sich auf den doppelten festen Viewportrahmen des Testhosts eingrenzen; der SwiftUI-Zwangsrahmen ist entfernt, UIKit gibt weiterhin die geprüfte Ausgabegröße vor.

### Abgeschlossener nativer Lauf und visuelle Nachprüfung

Der korrigierte [Run 49133738902](https://github.com/bigbadboy1010/SecureChat/actions/runs/49133738902), Job `151142617130`, endete am 13.12.2026 um **17:37 Uhr Europe/Vienna** mit **success**. Der Log enthält `Executed 233 tests, with 0 failures (0 unexpected)` und `TEST EXECUTE SUCCEEDED`; darunter bestehen **51/51 UserSessionPrivacyTests**. Beide zuvor fehlgeschlagenen Fälle bestehen mit erhaltenen Schutz-Assertions. Debug/Testbundle und die iPhoneOS-Release-Konfiguration wurden vor der Testausführung erfolgreich kompiliert.

GitHub führte den PR-Mergecommit `4bd792aa8c5e19a5ab588ae8e43f6f0ed0826f6e` aus. Dessen Tree `944d2cbe395a7e6115fa6a20da2b1ae089179d15` ist exakt identisch mit dem Tree des Kandidaten `1faa2632aff9d2413321f87265c2a5a5bd47fca6`. Damit ist der getestete Dateistand dem gepinnten lokalen Archivkandidaten eindeutig zugeordnet. Spätere Änderungen an Dokumentation und Lieferwerkzeugen werden nicht als zusätzliche native App-Prüfung ausgegeben.

Das zugehörige Workflow-Artefakt `securechat-xcode-logs` (ID `16685051473`) enthält Logs, Testresultate, zwölf Originalbilder und deren `manifest.json`. Alle zwölf neuen Ansichten wurden nach dem Download geprüft. In Hell und Dunkel bleiben Phone-/Tablet-Composer vollständig im Bild; Avatare sind zentriert, lokale Notizen haben eine kompakte Statuskennzeichnung, die Tablet-Chatliste verwendet die erwartete Spaltendarstellung. Die Originalbilder wurden nicht verändert. Für die Sichtprüfung wurden separate verkleinerte Vorschauen erzeugt.

Die Renderings laufen in einem `UIHostingController` mit synthetischen Phone-/Tablet-Abmessungen auf einem iPhone-Simulator. Sie belegen daher weder einen physischen iPad-Test noch Tastatur-, Touch- oder VoiceOver-Abnahme. Gemischte Sprache bei einzelnen dynamischen Kontaktstatus-/Zeitangaben bleibt als Teil-Lokalisierung sichtbar. Ein langsamer Tablet-Dark-Test mit Simulator-XPC-/Appearance-Warnungen bestand; daraus wird keine gemessene Geräteperformance abgeleitet.

## Verbleibende Arbeit und klare Grenzen

1. **Freigabe:** `Config/SecurityReleaseGate.json` bleibt unverändert geschlossen. Der Eigentümer hat am 13.12.2026 zusätzlich den Upload des neuen, technisch geprüften Builds zu TestFlight zum Testen ausdrücklich beauftragt. Diese neue Autorisierung ersetzt keine Prüfung und keine Apple-Freigabe; der aktuelle Upload-/Compliance-Status wird separat dokumentiert. Physische Interoperabilität mit zwei Geräten, unabhängiger Integrationsreview, kompatibler Relay-Rollout und Apples Verschlüsselungsdeklaration benötigen eigene belegte Schritte.
2. **Große Verläufe:** Entwurfs-I/O ist entkoppelt und gebündelt. Die übrige Historie wird weiterhin als verschlüsselter Snapshot gespeichert; eine inkrementelle, messbar skalierende Datenbank-/Actor-Migration ist noch nicht enthalten. Vor einer solchen Migration sind große synthetische Verläufe und echte Geräteprofile erforderlich.
3. **Zustellung im Hintergrund:** Diese Änderung führt keinen Push-Dienst und keine garantierte Hintergrundzustellung ein. Ein offener, entsperrter Client und ein kompatibler Relay bleiben für die vorhandenen Abläufe relevant.
4. **Identitätswechsel und Geräteverlust:** Kein automatisches Vertrauensreset, keine stille Entschlüsselungs-Fallbacks. Ein vollständiger Geräteumzug bzw. Recovery-Ablauf bleibt gesonderte Produkt- und Sicherheitsarbeit.
5. **UI-Abnahme:** Native Renderings und Policy-Tests ersetzen weder VoiceOver-Bedienung noch einen vollständigen physischen Test mit großer Schrift. Teil-Lokalisierung bleibt ausdrücklich Teil-Lokalisierung.
6. **Kryptographische Aussage:** Aktuelle Dependencies, automatisierte Tests und Quellhashes sind technische Belege, keine unabhängige Sicherheitszertifizierung. Die verwendete Olm-Bibliothek und die PrivateRoom-Integration sind getrennt zu bewerten.

## Reproduzierbare Einstiegspunkte

- [Dependency- und Build-Anleitung](SBOM.md)
- [iOS-CI](../.github/workflows/e2e.yml)
- [Dependency-CI](../.github/workflows/sbom.yml)
- [Release-Gate](../Config/SecurityReleaseGate.json)
- [Changelog](../CHANGELOG.md)
