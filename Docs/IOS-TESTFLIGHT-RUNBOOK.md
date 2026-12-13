# PrivateRoom 1.5.3 (20): iOS- und TestFlight-Runbook

Stand: 13. Dezember 2026. Aktuelle Arbeitsanleitung für den beauftragten Uploadversuch und die anschließende Prüfung. Ein vorbereiteter Workflow oder grüner Simulatorlauf belegt noch keinen installierbaren TestFlight-Build. Den jeweiligen tatsächlichen Stand im [Release-Protokoll](RELEASE-1.5.3-TESTFLIGHT.md) festhalten.

## 1. Kandidat und technische Freigabe

| Eigenschaft | Sollwert |
|---|---|
| Repository | `bigbadboy1010/SecureChat` |
| Branch | `fix/privateroom-review-20261213` |
| Marketing-Version / Build | **1.5.3 / 20** |
| Projekt | `PrivateChat.xcodeproj` |
| Scheme / App-Target | `PrivateChat` |
| Bundle ID | `org.francois.PrivateChat` |
| Apple-App-ID | `6779635165` |

Alle Befehle im Repository-Stamm ausführen. Für lokale Xcode-Prüfungen ist ein Mac erforderlich:

```bash
git fetch origin
git switch fix/privateroom-review-20261213
git pull --ff-only origin fix/privateroom-review-20261213
git status --short
git rev-parse HEAD
./scripts/preflight-testflight.sh
python3 scripts/crypto-artifacts.py verify
python3 scripts/check-security-release-gate.py --staging-upload-only
```

Vor dem Archivieren müssen Arbeitsverzeichnis und Commit eindeutig sein. Der Preflight prüft Projekt, Scheme, Bundle, vorhandenes Signing-Team, Plists und Build-Einstellungen; den ausgegebenen Versionswert zusätzlich mit **1.5.3 (20)** vergleichen. Der Upload-only-Check bestätigt ausschließlich die buildgebundene Eigentümerautorisierung und die unveränderte Deklaration nicht ausgenommener Verschlüsselung. Er öffnet keinen allgemeinen Distributions-Gate.

Den [Workflow `ios-ci`](../.github/workflows/e2e.yml) für den aktuellen Kandidaten vollständig abwarten. Er muss den Neubau der gepinnten Kryptobibliotheken, die App-/Test-Kompilierung, die Release-Kompilierung und die nativen XCTest-Prüfungen erfolgreich abschließen. Ein bloßer Compile-Erfolg, abgebrochener Simulatorstart oder älterer grüner Lauf genügt nicht. Bei einer Änderung nach dem geprüften Commit den Bezug zum neuen Quellstand erneut herstellen.

Die Gerätebibliothek und beide Simulatorarchitekturen sind durch das Schema-2-Manifest `Crypto/PrivateRoomOlm/ARTIFACTS.json` an die gepinnten Rust-/Cargo-Quellen gebunden. Xcodes Buildphase verifiziert diese Bindung nochmals. Fehlende oder abweichende Artefakte aus den aktuellen Quellen neu bauen; nicht durch Abschalten der Verifikation, Script-Sandbox oder durch Neuschreiben eines Manifests über ungeprüfte Bibliotheken umgehen. Vorgehen und Inventar: [SBOM und Build-Anleitung](SBOM.md).

CI-Belege sichern: Commit, Workflow-Link, XCTest-Ergebnis, Release-Log, Quell-/Artefaktmanifest und native Rendering-Anhänge. Die Rendering-Tests zeigen synthetische SwiftUI-Ansichten in Hell/Dunkel und iPhone-/iPad-Viewportgrößen. Sie ersetzen keinen physischen iPad-, VoiceOver- oder Bedienungstest.

## 2. Vorbereiteten manuellen Cloud-Workflow ausführen

Im bestehenden Xcode-Cloud-Produkt `PrivateChat` ist **PrivateRoom — Manual TestFlight Review** gespeichert. Der direkte Link steht im [Release-Protokoll](RELEASE-1.5.3-TESTFLIGHT.md). Den vorhandenen Simulator-QA-Workflow unverändert lassen.

Vor **Start Build** kontrollieren:

1. Die native CI des vorgesehenen Quellstands ist vollständig erfolgreich.
2. Repository ist `SecureChat`; der manuelle Start verwendet exakt `fix/privateroom-review-20261213` und dessen geprüften Commit.
3. Projekt/Scheme sind `PrivateChat.xcodeproj` / `PrivateChat`; Aktion ist **Archive – iOS**, Distribution Preparation **App Store Connect**.
4. Clean Build ist aktiviert. Die vorbereitete Einstellung folgt **Latest Release**; am 13.12. wurden Xcode 27.2 und macOS 27.2.1 angezeigt. Die tatsächlich verwendeten Versionen im Lauf protokollieren.
5. Unter den Produkteinstellungen steht **Next Build Number 20**. Diese Nummer gilt produktweit; ein zwischenzeitlicher Lauf eines anderen Workflows kann sie verbrauchen. Bei Abweichung Versions-, Manifest- und Uploadautorisierungsprüfung für die konkret vorgesehene Buildnummer aktualisieren, statt ein anderes Artefakt als Build 20 auszugeben.
6. Es sind keine automatischen Testergruppen-Postaktionen konfiguriert. Bestehende Tester- oder Compliance-Einstellungen nicht als Nebenwirkung verändern.

Den manuellen Lauf starten und dessen Commit, Buildnummer und Ergebnis aufzeichnen. Xcode Cloud verwendet die vorhandene App-/Team-Zuordnung für die Signierung. Erfolgreiches Signing ist erst durch das konkrete Archive-Ergebnis belegt. Bei einem Signing-Fehler die Ursache beheben; Bundle ID, Team oder Entitlements nicht zur Umgehung wechseln.

### Lokaler Mac-Fallback bei ausgeschöpftem Cloud-Kontingent

Beim Preflight am 13.12.2026 meldete Xcode Cloud **Usage Limit Reached** und nannte den **11. Januar 2027** als Kontingent-Neustart. Der vorbereitete Workflow wurde deshalb nicht gestartet; ein kostenpflichtiges Upgrade wurde nicht beauftragt. Der lokale Weg benötigt einen Mac mit vollständigem Xcode und bereits eingerichtetem Apple-Account für Team `355NB9T8RJ`.

Der neue [Python-Helper](../scripts/build-testflight-candidate.py) ist fest an App-Commit `1faa2632aff9d2413321f87265c2a5a5bd47fca6` und den [erfolgreichen nativen Lauf 49133738902](https://github.com/bigbadboy1010/SecureChat/actions/runs/49133738902) gebunden. Er prüft diesen Beleg bei jeder Ausführung live, einschließlich Kryptoneubau, Release-Kompilierung und ausgeführter XCTest-Prüfung. Spätere Änderungen am Branch werden nicht still übernommen. Der Helper erstellt einen eigenen Checkout unter `~/Library/Application Support/PrivateRoom/BuildCandidates/`; vorhandene Projekte bleiben unberührt.

```bash
# Nur lesender Preflight; noch kein Checkout, Archive oder Upload.
python3 scripts/build-testflight-candidate.py

# Signiertes Release-Archive und Distributions-IPA erstellen und prüfen.
python3 scripts/build-testflight-candidate.py --archive-only

# Dasselbe geprüfte Archive zu Apple übertragen; einmaliger autorisierter Versuch.
python3 scripts/build-testflight-candidate.py --execute
```

Der ausführbare [Mac-Launcher](../scripts/PrivateRoom-Build20.command) startet die letzte Variante und funktioniert auch als einzeln heruntergeladene Datei. Liegt der Helper daneben, wird seine SHA-256 zwingend geprüft. Andernfalls lädt der Launcher ausschließlich die fest gepinnte Helper-Version aus Commit `af0144eb84be8ff160337e91ec26e6068df20746` über HTTPS in ein privates temporäres Verzeichnis. Nur bei SHA-256 `7802e293c877b1bf6c38e4f74cf458ef9e545b2b0ff01333c292a42df9fe458e` wird sie ausgeführt; danach wird die temporäre Kopie entfernt. Der Helper-Publish verändert den App-Pin `1faa2632` nicht. `./PrivateRoom-Build20.command --help` prüft den Bootstrap und zeigt die Hilfe, ohne zu bauen oder hochzuladen. Standardmäßig verwendet Xcode seinen vorhandenen Account mit `-allowProvisioningUpdates`. Alternativ können ausschließlich ausdrücklich gewählte API-Zugangsdaten als vollständige Gruppe `--asc-key-id`, `--asc-issuer-id`, `--asc-key-path` oder `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH` gesetzt werden. Keine Kombination unvollständiger Gruppen; der Helper sucht keine Zugangsdaten, liest keinen privaten Schlüsselinhalt und kopiert keinen Schlüssel.

Geprüft werden das Quell-/Kryptomanifest, der Upload-only-Gate, feste Bundle-/Team-/Versionswerte, Apple-Signatur und Profil sowie `get-task-allow=false` in der **exportierten Distributions-App**. Das ursprüngliche Archive darf von Xcode zunächst mit einer Development-Identität signiert sein. `ITSAppUsesNonExemptEncryption=true` bleibt erhalten; ein Compliance-Code wird nicht ergänzt. Die automatische Buildnummernanpassung ist abgeschaltet. Für den Upload exportiert Xcode dasselbe unveränderte Archive erneut mit `destination=upload`; identische IPA-Bytes zum lokalen Prüfexport werden nicht behauptet.

State, SHA-256-Nachweise und Logs bleiben im isolierten Build-Verzeichnis erhalten. Ein erfolgreich protokollierter Upload wird nicht erneut ausgeführt. Bei Apple **90592** bleibt die Ablehnung nachvollziehbar bestehen; erst nach geklärter Ursache ist ein ausdrückliches `--execute --retry-failed-upload` möglich. Nach Unterbrechung oder unklarem Uploadausgang sperrt der Helper automatische Wiederholung: zuerst den tatsächlichen Apple-Stand prüfen. State-Dateien oder alte Archive nicht löschen, um diese Sperre zu umgehen. Ein erfolgreicher lokaler Upload bestätigt weder abgeschlossene Apple-Verarbeitung noch Verfügbarkeit für Tester. Der Besitzerlauf hat inzwischen ein Archive erstellt. Die zusätzlich geprüfte App-Signatur bestand auf dem Mac mit der korrigierten Inline-Regel; der aktualisierte Helper übergibt das erforderliche führende `=` an `codesign -R` und zeigt bei Fehlern eine begrenzte Diagnose. Diese Korrektur verändert die geforderten Signatur-, Team-, Entitlement- oder Profilregeln nicht.

Die portable Prüfung des Helpers besteht mit **97 Liefer-/Source-/Signaturtests**; zusammen mit den vier Kryptomanifest-Tests sind es **101/101**. Darunter sind 17 echte Git-Regressionen für die vom ersten Mac-Lauf aufgedeckten leeren SwiftPM-Verzeichnisse. Der aktualisierte Helper übernimmt den vorhandenen Zustand und entfernt nur die drei belegten leeren Ordner vor der unverändert strengen Quellprüfung; keine Datei wird von der Prüfung ausgenommen. Der tatsächliche native [Run 49144739919](https://github.com/bigbadboy1010/SecureChat/actions/runs/49144739919) bestätigt Preflight/Wiederanlauf sowie positive und negative `codesign`-Fälle und das Parsen beider Produktionsregeln. Einzelheiten stehen im [Release-Protokoll](RELEASE-1.5.3-TESTFLIGHT.md). Python-Kompilierung, Bash-Syntaxprüfung und `git diff --check` bestehen ebenfalls. Der echte GitHub-API-Preflight wurde erfolgreich ausgeführt. Im ursprünglichen App-PR-Lauf wurde Mergecommit `4bd792aa8c5e19a5ab588ae8e43f6f0ed0826f6e` getestet; sein Tree `944d2cbe395a7e6115fa6a20da2b1ae089179d15` entspricht exakt dem gepinnten App-Commit. Die CI-Nachweise sind getrennt vom tatsächlichen Besitzer-Archive und dessen App-Signaturnachweis; ein Apple-Upload ist noch nicht belegt.

## 3. Archiv, Upload, Verarbeitung und Testerverfügbarkeit getrennt prüfen

| Zustand | Erforderlicher Beleg |
|---|---|
| Technisch geprüft | Vollständiger nativer CI-Erfolg für den vorgesehenen Quellstand einschließlich XCTest und Release-Kompilierung |
| Archiviert | Erfolgreiches signiertes iOS-Archive mit korrektem Bundle, Version und Buildnummer |
| Hochgeladen | Konkreter erfolgreicher Übertragungsschritt zu App Store Connect; Fehler und Apple-Codes vollständig protokollieren |
| Verarbeitet | Der konkrete Build erscheint nach Apples Verarbeitung ohne blockierenden Verarbeitungsfehler in TestFlight |
| Für Tester verfügbar | Apples Voraussetzungen und der Distributions-Gate sind erfüllt; der vorgesehene Tester sieht und installiert genau diesen Build |

Bei einem Fehler bleibt nur der zuletzt belegte Zustand erreicht. Ein erfolgreiches Archive garantiert keine erfolgreiche Übertragung; ein verarbeiteter Build ist nicht automatisch einer Testgruppe verfügbar. Einen weiteren Lauf erst nach Behebung der konkreten Ursache starten und eine gegebenenfalls bereits verbrauchte Buildnummer berücksichtigen.

`Config/SecurityReleaseGate.json` enthält die ausdrückliche Autorisierung für den Uploadversuch von **1.5.3 (20)**. Der allgemeine Distributions-Gate und die darin genannten unabhängigen Sicherheits-/Interoperabilitätsnachweise bleiben davon getrennt. Keine Prüffelder ohne den zugehörigen Nachweis auf erfolgreich setzen. Auch nach erfolgreicher Apple-Verarbeitung keine zusätzliche Gruppenfreigabe aus einem technischen Build-Ergebnis ableiten.

## 4. Verschlüsselungsdeklaration

Der am 13.12.2026 beobachtete Apple-Stand: Das ANSSI-Dokument ist seit dem 20.10.2026 eingereicht, steht auf **In Review**, und es ist kein genehmigter Key Value sichtbar. Der bislang testbare Build ist **1.5.1 (18)**; daraus folgt keine Freigabe des neuen Kandidaten.

`ITSAppUsesNonExemptEncryption` bleibt **true**. Keinen erfundenen oder ungeprüften `ITSEncryptionExportComplianceCode` eintragen und nicht auf die frühere OS-only-Erklärung zurückstellen. Einen neuen Apple-Fehler als Ergebnis dieses konkreten Versuchs dokumentieren; ein historischer Fehler ist kein aktueller Uploadnachweis. Private Nachweise, Referenznummern und Zugangsdaten gehören nicht in dieses öffentliche Repository.

## 5. Voraussetzungen für Remote-Gerätetests

Lokale UI-/Persistenzprüfungen sind separat möglich. Für echte Nachrichtenübertragung müssen vor Testbeginn alle folgenden Voraussetzungen belegt sein:

- **Kompatibler Relay-Stand 0.3 oder neuer** mit dem für den Kandidaten vorgesehenen Olm-/Prekey- und Empfängerzustimmungs-Vertrag. Eine Versionsnummer oder ein grüner Healthcheck allein belegt diese Funktionen nicht.
- Beide physischen Geräte verwenden den aktuellen kompatiblen Kandidaten. Neue Netzwerkpakete verwenden den Olm-Pfad; es gibt keinen stillen Rückfall auf die statische ältere Verschlüsselung. Ältere lokale Historie darf weiterhin lesbar bleiben.
- Beide Geräte besitzen die notwendige Betreiberfreigabe und gegenseitige Empfängerzustimmung. Kontaktimport, lokale Identitätsprüfung und Relay-Zulassung sind unterschiedliche Schritte.
- Aktuelle Kontaktcodes beidseitig importieren. Die **SC3-Sicherheitsnummer** persönlich oder über einen bereits vertrauten zweiten Kanal vergleichen: **16 tatsächliche Fingerprint-Gruppen** auf jedem Gerät bestätigen sowie den Kanalvergleich bestätigen. `SC3` ist die Formatkennung, keine zusätzliche Fingerprint-Gruppe.
- Bei abweichender Nummer, Identitätswechsel oder fehlendem Zugriff den konkreten Fehler klären. Keine automatische Neuverifikation, kein stilles Identitätsreset und kein schwächerer Netzwerkpfad als Workaround.

Am 13.12. lieferte der öffentliche Healthcheck **0.2.2+4ad9d06**. Die öffentliche Policy wies keine Olm-/Prekey-/Consent-Capabilities aus. Damit ist der erforderliche Remote-Teststand derzeit nicht belegt; aus fehlenden Policy-Feldern allein lässt sich keine vollständige Funktionsliste ableiten. Vor Remote-Abnahme den tatsächlich ausgerollten kompatiblen Stand nachweisen. Nur öffentliche Status-/Versionsinformationen ins Testprotokoll übernehmen; keine fremden Nachrichten, Teilnehmer- oder Verkehrsdaten erheben.

## 6. Konkrete Gerätesmokes für diesen Kandidaten

Frische Installation auf einer entbehrlichen Testidentität und Upgrade einer bestehenden Testinstallation getrennt prüfen. Neuinstallation nicht als Ersatz für den Migrationstest verwenden. Remote-Fälle benötigen die Voraussetzungen aus Abschnitt 5; mindestens zwei physische Geräte und unterschiedliche Netzwerke vorsehen.

| Prüfung | Erwartetes Ergebnis |
|---|---|
| Start, Upgrade und Sperren | Vor erfolgreicher Geräteauthentifizierung keine Historie, Kontakte oder Entwürfe sichtbar. Nach Inaktivität/Rückkehr bleibt die bestehende Sperrpflicht erhalten. Vorhandene lokale Historie lässt sich nach dem Entsperren lesen. |
| Entwurf unmittelbar vor Sperre | Text eingeben und innerhalb des Debounce-Fensters die App inaktiv machen. Nach Rückkehr und Entsperren ist die letzte Eingabe erhalten. Wiederholen mit Navigation zurück zur Liste und erneutem Öffnen. |
| Entwurf nach Senden/Löschen | Nachricht senden bzw. den betroffenen Verlauf lokal löschen, anschließend navigieren, sperren und neu öffnen. Der alte Entwurf erscheint nicht erneut. |
| Senden und Navigation | Text und einen größeren unterstützten Anhang senden, sofort die Ansicht wechseln und zurückkehren. Die dauerhafte lokale Annahme wird angezeigt; Navigation erzeugt kein dauerhaft hängendes „Senden“. Der Composer ist nach lokaler Annahme wieder nutzbar. |
| Offline, Sperre und Wiederanlauf | Vorübergehend die Verbindung unterbrechen, senden, sperren und später entsperrt verbinden. Ausstehende Inhalte bleiben nachvollziehbar und werden wieder aufgenommen. Keine garantierte Hintergrundzustellung erwarten. |
| Wiederholung und Bestätigung | Eine Übertragung unterbrechen und erneut zustellen lassen. Keine zweite sichtbare Nachricht oder doppelte vollständige Anhangskopie; Empfangsbestätigungen führen zum passenden Status. Längere wechselseitige Serien dürfen nicht wegen dauerhaft angesammelter alter Receipt-Pakete blockieren. |
| Lokale Löschung bei Wiederzustellung | Bereits empfangenen Testinhalt lokal löschen und einen regulären Retry/Wiederanlauf zulassen. Der gelöschte Inhalt kehrt nicht zurück. Kopien auf dem anderen Gerät bleiben davon unberührt. Deterministische Speicherfehler-/Replayfälle zusätzlich über die Regressionstests belegen. |
| Kontakte und Vertrauen | QR anzeigen, gegenseitig scannen/importieren, geführten SC3-Vergleich abschließen. Import allein erlaubt keine Verifikation. Blockieren stoppt den Kontakt; ausdrückliches Löschen und späteres Neuimportieren erfordern den vorgesehenen erneuten Vertrauensablauf. |
| Globale Suche | Einen älteren Text- oder Dateinamentreffer öffnen. Der richtige Chat öffnet an der konkreten Nachricht mit Hervorhebung, statt nur am neuesten Ende. |
| Verlauf und Gelesenstatus | Beim Lesen älterer Inhalte neue Nachrichten empfangen. Die Position bleibt erhalten; der Weg zu neuen Nachrichten ist sichtbar. Nicht sichtbare eingehende Nachrichten werden nicht allein durch Öffnen des Chats gelesen. Beim tatsächlichen Anzeigen aktualisiert sich der lokale Status. Tagesgrenzen und ältere Datumsangaben sind erkennbar. |
| Anhänge | Foto, kurzes Video, PDF und Textdatei in beide Richtungen senden; Medien aus Bibliothek und Kamera testen. Empfangene Dateien öffnen und nach Neustart erneut öffnen. Unzulässige Größen oder eine zu große Gesamtnutzlast erzeugen einen verständlichen Fehler. |
| Manuelle Bereinigung | Unter **Privatsphäre → Manuelle Bereinigung** eine Frist wählen. Die Frist allein löscht nichts. Erst die bestätigte Aktion entfernt passende lokale Testnachrichten; jüngere Inhalte bleiben erhalten. |
| iPhone und iPad | Auf iPhone sowie einem physischen iPad in breiter und schmaler Fenstergröße Liste, Chat und Kontaktprüfung bedienen. Kein abgeschnittener Composer oder verdeckter Bestätigungsbutton; passende Listen-/Detailnavigation. |
| Darstellung und Accessibility | System, Hell und Dunkel sowie große Dynamic-Type-Stufen prüfen. Mit VoiceOver Navigation, Suchtreffer, Nachrichtenstatus, QR-Aktionen und Fingerprint-Gruppen bedienen; Kontrast, Reihenfolge und verständliche Labels prüfen. |
| Sprachen | Deutsch, Englisch und Französisch für die übersetzten Kernabläufe prüfen. Platzbedarf und abgeschnittene Texte dokumentieren. Dynamische Diagnose-/Fehlermeldungen sind noch nicht vollständig lokalisiert. |

## 7. Abnahmeprotokoll und Historie

Zu jedem Fall Commit, App-Version/Build, Geräte-/OS-Version, verwendeten Relay-Stand, Schritte, Erwartung und tatsächliches Ergebnis festhalten. Screenshots ausschließlich mit synthetischen Testinhalten erstellen. Fehlschläge und nicht ausführbare Voraussetzungen ausdrücklich benennen; unabhängige Sicherheitsprüfung und physische Interoperabilität nur mit tatsächlichem Beleg als abgeschlossen markieren.

Aktuelle Implementierungs- und Testdetails: [Remediation-Bericht](REMEDIATION-2026-12-13.md). Historische Entscheidungen und ältere Uploadversuche bleiben in [Release 1.5.2](RELEASE-1.5.2-SECURITY.md), [Forward-Secrecy-Arbeit vom 18.10.](FORWARD-SECRECY-2026-10-18.md) und [Export-Compliance vom 18.10.](EXPORT-COMPLIANCE-2026-10-18.md) nachvollziehbar. Deren damalige Versionen, Bibliotheksstände und Freigabeaussagen sind keine aktuelle Ausführungsanleitung.
