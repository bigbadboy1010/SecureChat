# PrivateRoom 1.5.3: Relay-Kompatibilität und Testgrenze

Stand: 13. Dezember 2026. Dieses Dokument trennt den benötigten Serververtrag vom tatsächlich beobachteten Betrieb. Ein erfolgreicher iOS-Build oder Apple-Upload ist kein Nachweis eines funktionierenden Remote-Chats.

## Beobachteter öffentlicher Stand

Der konfigurierte Standardhost bleibt `https://securechat.team`. Ein Live-Aufruf von [`/healthz`](https://securechat.team/healthz) am 13.12. ergab `status: ok` und `version: 0.2.2+4ad9d06`. Die öffentliche [Security-Policy](https://securechat.team/v1/relay/security/policy) bestätigt unter anderem signierte Geräteauthentifizierung, Enrollment-Nachweis, gesonderte Gerätefreigabe, HTTPS und ein Paketlimit von 131.072 Bytes. Sie enthält keine Capability-Liste für Olm, Protokollversionen oder Kontaktfreigaben.

Die [Deployment-Notiz vom 18.10.](PUBLIC-WEBSITES-2026-10-18.md) ordnet denselben Runtime-Stand 0.2.2 ausdrücklich dem alten Kanal zu: Protokoll 4, signierte Empfängerfreigabe und Push-Worker wurden dadurch nicht aktiviert. Damit gibt es einen konkreten Versionsabgleich, jedoch keinen neuen 0.3-Rolloutnachweis. In dieser Arbeit wurden keine authentifizierten Produktionsnachrichten erzeugt und keine Server umgestellt.

## Für den neuen Client erforderlicher Vertrag

| Bereich | Erforderliches Verhalten | Clientquelle |
|---|---|---|
| Enrollment und Zugriff | Besitznachweis der Geräteidentität, gesonderte Beta-Zulassung und signierte Folge-Requests | `RelayTransport`, `SecureChatProductionProfile` |
| Kontaktfreigabe | `PUT /v1/relay/contacts`; gespeicherte Freigaben mit passender Ablaufzeit | `RelayTransport` |
| Olm-Schlüssel | Signierte GET-/PUT-Prekeys und idempotentes, an den Anforderer gebundenes `POST /v1/relay/prekeys/claim` | `RelayTransport`, `ForwardSecretService` |
| Nachrichten | Annahme signierter Protokoll-4-Pakete und Rückgabe derselben Paket-ID | `ForwardSecretService`, `RelayTransport` |
| Inbox | Empfängergebundene Abrufseiten mit maximal 40 Paketen und validiertem optionalem Cursor | `RelayTransport` |
| Abschluss | Idempotentes ACK beziehungsweise DELETE; `deleted: false` darf einen authentifiziert bereits abgeschlossenen Vorgang bestätigen | `RelayTransport`, `ConversationService` |

Diese Funktionen bilden den **Relay-0.3-Vertrag**. Eine reine Versionszeichenfolge oder ein grüner Healthcheck ersetzt ihre Prüfung nicht. Vor Fetch und Send muss die Kontaktfreigabe erfolgreich sein; für neue Pakete ist Olm-Vorbereitung zwingend. Der Client fällt bei fehlenden Endpunkten oder unpassenden Identitäten nicht auf den alten statischen Kanal zurück.

Beide Geräte brauchen einen kompatiblen neuen Client, ihre bestehende beziehungsweise ausdrücklich erteilte Relay-Zulassung und gegenseitig geprüfte SC3-Identitäten. Alte lokale Verläufe bleiben lesbar. Historische Protokoll-2/3-Netzpakete werden nicht still in den neuen Kanal übernommen. Push ist keine Voraussetzung für den Nachrichtenfluss bei geöffneter und entsperrter App; eine funktionierende Hintergrundzustellung wird dadurch nicht behauptet.

## Vorliegende Regressionen und ihre Grenze

- Ein Fehler bei Kontaktfreigabe verhindert Fetch/Send und erhält den dauerhaften Ausgang.
- Signierte historische Protokoll-2-Pakete werden weder angehängt noch bestätigt.
- Substituierte beziehungsweise nicht passend signierte Prekeys etablieren keine Sitzung.
- Claim, Publikation, Consent und eigener Prekey-Status werden mit den tatsächlich übertragenen HTTP-Feldern signiert.
- Fehlgeschlagene ACK-Wiederaufnahme bei Authentifizierungs- oder Netzfehler erhält das Eingangsjournal und das exakte Receipt.

Die nativen Tests verwenden kontrollierte Transport-Stubs beziehungsweise synthetische Zustände. Sie sind kein Test gegen das produktive Relay. Insbesondere wird durch diese Ergebnisse keine erfolgreiche Kombination aus neuem Client und altem 0.2.2-Server behauptet.

### Separat ausgeführte Serverprüfung

Der vorbereitete private 0.3-Quellstand wurde unverändert materialisiert und anhand seiner Git-Blob-Hashes geprüft. Nach gezielten Dependency-Updates bestehen Typecheck und **64/64 unveränderte Serverregressionen** sowohl mit **Node 22.23.3** als auch mit **Node 24.24.0**. Vollständiger und reiner Produktions-Audit melden am 13.12. **0 bekannte Schwachstellen**. Paketänderungen, exakte Versionen, Advisory-Quellen und Belege sind ausschließlich im [privaten Relay-PR #5](https://github.com/bigbadboy1010/securechat-server-private/pull/5) dokumentiert; keine Betriebsdateien wurden in das öffentliche Client-Repository kopiert.

Das bestätigt die getesteten Serververträge und die ausgeführten Runtime-Prüfungen. Der Bau und Scan des tatsächlichen Ziel-Images, seine Bereitstellung und der Austausch mit zwei echten iOS-Geräten bleiben getrennte Schritte. Die bestehende Produktion wurde nicht verändert.

## Konsequenz für TestFlight und Serverumstellung

Ein installierbarer Build kann Oberfläche, lokale Notizen, Entsperrung, Persistenz und Bedienung prüfen. Der vollständige Zwei-Geräte-Chat benötigt zusätzlich den nachgewiesen kompatiblen Relay-Stand. Solange dieser fehlt, wird die Remote-Funktion nicht als abgenommen bezeichnet.

Der Relay-Quellcode liegt im separaten privaten Infrastruktur-Repository; dort gibt es bereits einen vorbereiteten Sicherheitszweig. Dessen Consent-, Prekey-, Protokoll-4- und idempotenter ACK-Vertrag passen auf Quelltextebene zum aktuellen Client. Das ist kein Deployment-Nachweis.

Der vorbereitete Server erzwingt Empfängerfreigaben im Produktionsmodus auch für alte Protokoll-2/3-Anfragen. Ein unmittelbarer Wechsel des gemeinsamen Hosts würde daher Build-18-Geräte ohne Consent-Publikation beim Senden und Abrufen blockieren. Erforderlich ist eine koordinierte Aktualisierung der betroffenen Geräte oder eine isolierte, korrekt konfigurierte Testumgebung. Die frühere pauschale Mischbetriebsbeschreibung darf nicht als geprüfte Zusage verwendet werden. Es wurde kein solcher Wechsel durchgeführt.

Die beiden Repository-Seiten `SecureChat` und `securechat-server-private` zeigen keine zugeordneten self-hosted Runner. Der Eigentümer hat seinen privaten Lenovo samt GitHub-Runner angeboten. Die anschließende Prüfung bestätigte **`lenovo-adaptive-linux-security`** und **`lenovo-glidertrackernew`**, jeweils Linux X64 und **Idle/online**, in ihren eigenen Repository-Zuordnungen. Die ursprüngliche Suche nur in den beiden PrivateRoom-Repositories war damit zu eng; die Registrierung des Lenovo ist belegt. Es wurde keine Repository-Zuordnung verändert und kein fremder Projektworkflow für PrivateRoom gestartet.

Der direkte SSH-Verbindungsversuch aus der aktuellen Arbeitsumgebung scheiterte mit `Network is unreachable`, bevor eine Serverauthentifizierung möglich war. Es wurden keine Serverkonfigurationen verändert. Die native App-Prüfung ist unabhängig davon auf GitHub macOS erfolgreich abgeschlossen; das signierte Archiv benötigt den lokalen Mac-Weg, solange das Xcode-Cloud-Kontingent erschöpft ist.

Aktueller Apple-/Build-Status: [Release 1.5.3](RELEASE-1.5.3-TESTFLIGHT.md). Allgemeine Grenzen: [Sicherheitsrichtlinie](../SECURITY.md).
