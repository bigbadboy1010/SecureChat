# PrivateRoom 1.5.3 (20): TestFlight-Vorbereitung

Stand: 13. Dezember 2026. Dies ist der neue Quellkandidat, noch keine Behauptung eines akzeptierten oder installierbaren Apple-Builds.

**Aktueller Lieferstand:** Der Besitzer hat **1.5.3 (20)** auf seinem Mac archiviert. Der vollständige Helper bestätigt das Archive samt App-Signatur und verwendet es beim Wiederanlauf erneut. Der lokale Export scheiterte anschließend beim IPA-Packaging an einem belegten Konflikt zwischen Apples `openrsync` und dem über `PATH` ausgewählten Homebrew-rsync. Die Ursache und Korrektur stehen im letzten Abschnitt. Distributions-IPA, Apple-Upload, Verarbeitung und Testerverfügbarkeit sind weiterhin nicht belegt.

## Eigentümerauftrag

Nach der Beauftragung der technischen und optischen Korrekturen hat der Eigentümer ausdrücklich verlangt, den neuen Build nach erfolgreicher technischer Prüfung zu TestFlight hochzuladen, damit er getestet werden kann. Die buildbezogene Upload-Autorisierung in `Config/SecurityReleaseGate.json` ist deshalb auf **1.5.3 (20)** aktualisiert. Der frühere tatsächliche Uploadfehler von Build 19 bleibt als Historie erhalten.

Die Autorisierung ist von technischen Prüfungen, Apple-Compliance und tatsächlicher Tester-Verfügbarkeit getrennt. Es werden weder eine unabhängige Sicherheitsprüfung noch eine Apple-Freigabe behauptet. Der allgemeine Distributions-Gate bleibt geschlossen, solange seine Nachweise fehlen. Der Upload-only-Check lässt ausschließlich den explizit autorisierten Build und die ehrliche Erklärung nicht ausgenommener Verschlüsselung zu.

## Tatsächlich in App Store Connect beobachtet

- App: PrivateRoom, Bundle `org.francois.PrivateChat`, Apple-App-ID `6779635165`.
- Aktuell testbar: **1.5.1 (18)**, Status **Testing**, mit bestehenden internen und externen Gruppen.
- Build 19 ist nicht als erfolgreich verarbeiteter Upload sichtbar.
- Das ANSSI-Dokument ist inzwischen **vorhanden** und wurde am **20.10.2026** hochgeladen. Die historische Aussage, die Unterlage fehle, ist überholt.
- Apple zeigt für dieses Dokument weiterhin **In Review** und keinen genehmigten Key Value. Der private Nachweis und seine Referenznummer werden nicht in dieses öffentliche Repository kopiert.
- Der vorhandene Xcode-Cloud-Workflow **PrivateRoom — iOS Simulator QA** verwendet ein separates QA-Repository, baut einen Simulator und hat keine Archive-/TestFlight-Postaktion. Er ist daher kein bereits vorhandener signierter Uploadweg für diesen SecureChat-Branch.

Quellen: [TestFlight](https://appstoreconnect.apple.com/apps/6779635165/testflight/ios), [App-Information und Verschlüsselungsunterlagen](https://appstoreconnect.apple.com/apps/6779635165/distribution/info). Die Aussagen beschreiben die am 13.12. tatsächlich sichtbare Oberfläche; sie sind keine neue behördliche oder rechtliche Einstufung.

## Technischer Lieferstand

Die Quelländerungen, neuen Regressionen und Grenzen stehen im [Remediation-Bericht](REMEDIATION-2026-12-13.md). Die Kryptobibliotheken für Gerät und beide Simulatorarchitekturen sind aus den gepinnten Quellen gebaut und mit einem Schema-2-Manifest an genau diese Quellen gebunden. Der Build prüft diese Bindung auch lokal vor dem Kompilieren.

Der native [Run 49133738902](https://github.com/bigbadboy1010/SecureChat/actions/runs/49133738902) ist für den Quellstand **`1faa2632aff9d2413321f87265c2a5a5bd47fca6`** abgeschlossen: **233 Tests, 0 Fehler**, erfolgreiche Debug-/Testbundle- und iPhoneOS-Release-Kompilierung. Zwölf neue native Renderings wurden geprüft; die zuvor gefundenen Avatar-/Listenmängel und der abgeschnittene Composer sind korrigiert. Diese Belege betreffen den App-Quellstand, noch kein lokal signiertes oder bei Apple verarbeitetes Archiv.

Der neue Workflow **PrivateRoom — Manual TestFlight Review** wurde im bestehenden Produkt gespeichert:

- Repository: `bigbadboy1010/SecureChat`; exakter manueller Branch `fix/privateroom-review-20261213`.
- Projekt/Scheme: `PrivateChat.xcodeproj` / `PrivateChat`.
- Aktion: **Archive – iOS**, Distribution Preparation **App Store Connect**.
- Nächste produktweite Buildnummer: **20**, von Apple bestätigt.
- Clean Build; angezeigte aktuelle Release-Umgebung Xcode 27.2 / macOS 27.2.1.
- Keine automatische Testergruppenaktion. Der ältere Simulator-QA-Workflow blieb unverändert.

[Vorbereiteter Cloud-Workflow](https://appstoreconnect.apple.com/teams/c0f24b9e-ebab-4ce8-b18c-8f089b9c1b8c/xcode-cloud/products/d6214269-52b9-4f25-9865-ec668c5efed4/workflows/e6004f88-9adf-44e9-ba6d-1a056ecde75b).

### Tatsächliche Cloud-Blockade

Die anschließende Live-Prüfung der [Cloud-Buildübersicht](https://appstoreconnect.apple.com/teams/c0f24b9e-ebab-4ce8-b18c-8f089b9c1b8c/xcode-cloud/products/d6214269-52b9-4f25-9865-ec668c5efed4/groups) am 13.12. zeigte **Usage Limit Reached**. Laut Apple ist das Monatskontingent ausgeschöpft und wird am **11. Januar 2027** zurückgesetzt. Es wurde kein kostenpflichtiges Upgrade vorgenommen und noch kein neuer Cloud-Build gestartet. Die Produktnummer 20 blieb bei dieser Prüfung verfügbar. Diese Kontingentsperre ist von Apples noch offener Verschlüsselungsprüfung getrennt.

Als alternativer Lieferweg wurde ein vollständiger lokaler Mac-Helper implementiert, der an den geprüften Commit gebunden ist. Dabei bleiben Projektidentität, Buildnummer, Verschlüsselungsdeklaration und Prüfnachweise erhalten; ein neues Cloud-Abonnement ist dafür nicht erforderlich. Zum Zeitpunkt dieser ersten Implementierung bestanden **75/75 portable Python-Tests**, einschließlich 71 neuer Liefer-/Resume-Prüfungen und vier bestehender Kryptomanifest-Tests; der lokale Mac-Lauf stand damals noch aus. Seine späteren Ergebnisse und Korrekturen sind unten protokolliert. Der konkrete lokale Ablauf steht im [TestFlight-Runbook](IOS-TESTFLIGHT-RUNBOOK.md).

Ein Simulator-Erfolg gilt nicht als signiertes Archiv, und ein Archiv gilt nicht als von Apple akzeptierter Upload. Die neue TestFlight-Anforderung wird erst als erledigt bezeichnet, wenn Apple den konkreten Build tatsächlich verarbeitet hat und er für die beabsichtigten Tester verfügbar ist.

## Unveränderte korrekte Deklaration

`ITSAppUsesNonExemptEncryption` bleibt **true**. Kein erfundener `ITSEncryptionExportComplianceCode` wird hinzugefügt. Die inzwischen eingereichte Unterlage wird nicht durch eine technische Zusammenfassung ersetzt. Ob Apple den neuen Upload bereits akzeptiert, muss der tatsächliche Uploadversuch beziehungsweise eine sichtbare Freigabe zeigen; der historische Fehler **90592** allein ist kein neuer Uploadnachweis.

## Runner-Verfügbarkeit

Der Eigentümer hat am 13.12. zusätzlich seinen privaten Lenovo-Server samt registriertem GitHub-Runner angeboten. Die GitHub-Seiten `SecureChat → Settings → Actions → Runners` und die entsprechende Seite des privaten Relay-Repositories zeigen jeweils keine zugeordneten Runner. Nach dem Hinweis des Eigentümers wurde die tatsächliche Zuordnung in anderen Repositories gefunden: **`lenovo-adaptive-linux-security`** und **`lenovo-glidertrackernew`** waren beide **Idle/online**. Beide sind Linux-X64-Runner und an ihr jeweiliges Repository gebunden. Ihre Registrierung ist damit bestätigt; daraus folgt keine automatische Zuordnung zu SecureChat oder eine belegte Server-Administrationsverbindung.

Der direkte SSH-Verbindungsversuch aus der aktuellen Arbeitsumgebung scheiterte mit `Network is unreachable` vor der Serverauthentifizierung. Es wurden weder Runner registriert noch Berechtigungen oder Server verändert. Der erfolgreiche native Durchlauf nutzte GitHub macOS. Der signierte Cloud-Archivweg ist durch das Kontingent blockiert; der lokale Mac-Weg verwendet den vorhandenen Xcode-Account beziehungsweise ausdrücklich übergebene Apple-API-Zugangsdaten.

## Voraussetzung für Nachrichten zwischen zwei Geräten

Der live beobachtete Relay-Stand ist **0.2.2+4ad9d06**. Der neue Client benötigt den vorbereiteten **0.3-Vertrag** für Kontaktfreigabe, Prekeys und Protokoll 4. Ein kompatibler Serverrollout und der tatsächliche Zwei-Geräte-Austausch sind noch nicht belegt. Der vorbereitete neue Server würde alte Build-18-Geräte wegen der erforderlichen Empfängerfreigaben beim Senden/Abrufen blockieren; ein unkoordinierter Austausch des gemeinsamen Hosts ist deshalb kein geeigneter Testweg. Details und aktuelle Grenzen: [Relay-Kompatibilität](RELAY-1.5.3-COMPATIBILITY.md).

## Nachprüfung der veröffentlichten Lieferwerkzeuge

Am 13.12.2026 nach Veröffentlichung des Standalone-Launchers wurde der PR-Head `8fac6bf1752e56e8d9c7dff2bdcdf1837658e9ba` erneut vollständig durch GitHub Actions geprüft. Beide Joblogs weisen Checkout des PR-Mergecommits `67d9bcc81e25bacb0aa2aaa2c72c7f57ef21dab2` aus. Der Vergleich mit dem unveränderlichen App-Pin `1faa2632aff9d2413321f87265c2a5a5bd47fca6` zeigt ausschließlich Änderungen an vier Dokumenten und drei Lieferwerkzeug-/Testdateien.

- [iOS-CI 49136583120](https://github.com/bigbadboy1010/SecureChat/actions/runs/49136583120), Job 151151793631: Crypto-Neubau, Debug/Testbundle, iPhoneOS Release, **233/233 XCTest (0 Fehler)** und Rendering-Export erfolgreich. `TEST EXECUTE SUCCEEDED` am 13.12. um 18:04:16 MEZ; die neuen Renderings wurden in dieser Nachprüfung nicht erneut visuell abgenommen.
- [Dependency-CI 49136583172](https://github.com/bigbadboy1010/SecureChat/actions/runs/49136583172), Job 151151632673: **75/75 Python-Tests**, **7/7 Rust-Tests**, Advisory-/Lizenz-/SBOM- und Secret-Material-Prüfschritte erfolgreich.

Damit ist auch der veröffentlichte Lieferwerkzeugstand durch CI abgesichert. Der App- und Helper-Pin sowie die unveränderten Freigabegates bleiben bestehen. Diese Nachprüfung ist kein signiertes Archive und kein Apple-Uploadbeleg. Bei der Nachprüfung stand kein autorisierter nativer Mac oder authentifizierter App-Store-Connect-Zugriff zur Verfügung; die früheren Apple-UI-Beobachtungen werden daher nicht als erneut live bestätigt ausgegeben. Kein neuer Cloudstart, Upload, Testergruppenwechsel oder Relay-Rollout wurde ausgelöst.

## Korrektur des lokalen Mac-Preflights

Der erste tatsächliche Besitzerlauf mit **Xcode 27.0 (27A266a)** am 13.12. bestand Download-/Helper-Hashprüfung, GitHub-CI-Prüfung, Source-Fetch, Kryptomanifest und Upload-only-Gate. Er stoppte anschließend mit `Preflight changed the isolated source`, noch vor Archive oder Upload.

Die anschließende Besitzerdiagnose zeigte keine geänderte versionierte Datei. `git status --ignored=matching` meldete ausschließlich `PrivateChat.xcodeproj/project.xcworkspace/xcshareddata/`. Die Dateisystemliste belegte genau drei **leere Verzeichnisse**, keine zusätzlichen Dateien:

- `PrivateChat.xcodeproj/project.xcworkspace/xcshareddata`
- `PrivateChat.xcodeproj/project.xcworkspace/xcshareddata/swiftpm`
- `PrivateChat.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/configuration`

Git meldet diese ignorierte Leerhierarchie bereits als Statusänderung. Der bisherige Helper behandelte sie fälschlich wie eine Quelländerung und gab den konkreten Git-Status nach dem Preflight nicht aus.

Der korrigierte Helper prüft zuerst die Checkout-Identität, inspiziert die vollständige bekannte Hierarchie und entfernt ausschließlich diese leeren Ordner mit `rmdir`. Verzeichnisdeskriptoren und `O_NOFOLLOW` verhindern ein Folgen von Symlinks. Dateien, zusätzliche Unterordner, Nutzerschemes und tatsächliche Quelländerungen bleiben gesperrt; ihre relativen Pfade werden bei Ablehnung angezeigt. Anschließend gelten dieselbe strenge Git-Prüfung und derselbe vollständige Source-Hash wie vorher. Archive-/IPA-Hashes, State-Schema, App-Pin `1faa2632` und Buildnummer 20 bleiben unverändert.

**92/92 portable Tests bestehen**, darunter 17 neue Tests mit echten temporären Git-Repositories für den Fehler und den vorhandenen Wiederanlaufzustand. Beim gemeldeten Abbruch war noch kein Source-Hash gespeichert; der bestehende State und die Logs werden übernommen. Die separate macOS-CI hat den tatsächlichen Xcode-Preflight zweimal einschließlich Wiederanlauf erfolgreich geprüft, ohne Signing oder Upload. [Run 49143227241](https://github.com/bigbadboy1010/SecureChat/actions/runs/49143227241), Job `151172757151`, endete am 13.12. um **18:53 Uhr Europe/Vienna** mit **success**. Der Runner verwendete **Xcode 26.6 (17F113)**; der ursprüngliche Besitzerfehler trat mit Xcode 27.0 auf. Beide nativen Vorprüfungen erzeugten exakt dieselbe leere Drei-Ordner-Hierarchie wie der Besitzerlauf. Nach jeder Normalisierung war der vollständige Source-Hash unverändert; ursprünglicher und später gespeicherter State blieben erhalten. Der geprüfte Werkzeugstand ist `2071c99e65e9ec425a39e20e7c267197f9bd9b9f`; der tatsächlich ausgeführte PR-Merge `9679da8ad3b904a8b63ebc5a8650426f1228460b` besitzt denselben Tree. Die [bereinigte native Evidenz](evidence/testflight-preflight-2026-12-13.json) hält Quellhashes, Beobachtungen und die verifizierte Artefaktprüfsumme fest. Der korrigierte Standalone-Starter wurde zusätzlich aus einem neuen Verzeichnis ohne benachbarten Helper erfolgreich heruntergeladen, hashgeprüft und mit `--help` ausgeführt. Der tatsächliche lokale Archive-/Signing-/Uploadlauf bleibt der nächste Schritt.

## Korrektur der Signaturprüfung nach erfolgreichem Archivieren

Der nächste Besitzerlauf mit Xcode 27.0 bestand den reparierten Preflight und erstellte **1.5.3 (20)** erfolgreich als Archive. Die anschließende zusätzliche Signaturprüfung stoppte um 17:59:05 UTC mit `invalid requirement specification`: Der Helper hatte die Regel als `-R`-Wert ohne führendes `=` übergeben. `codesign` behandelte den Text dadurch als Dateinamen. Dieser konkrete Fehler lag im Prüfbefehl und erreichte die Signaturbewertung noch nicht.

Der Besitzer führte denselben rein lesenden Befehl anschließend mit `-R '=anchor apple generic and certificate leaf[subject.OU] = "355NB9T8RJ"'` aus. Die **App im vorhandenen Archive** bestand alle drei angezeigten Prüfungen: `valid on disk`, `satisfies its Designated Requirement` und `explicit requirement satisfied`. Das ist ein belegter App-Signaturnachweis auf dem tatsächlichen Mac, noch kein Distributions-IPA-, Upload- oder TestFlight-Nachweis.

Der gemeinsame Argument-Builder kennzeichnet die Regeln für Archive und Distributions-App nun ausdrücklich als Inline-Text. Apple-Anchor, Team, `--deep`, `--strict`, zusätzliche Distribution-Zertifikatsregel, Entitlements und Profilprüfung bleiben erhalten. Die korrekte Argumentform ist in [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) dokumentiert. Bei einem künftigen `codesign`-Fehler zeigt der Helper außerdem einen begrenzten, um lokale Pfade bereinigten Diagnoseauszug direkt im Terminal; die vollständigen lokalen Logs bleiben verfügbar und der Fehler bricht weiterhin ab.

**101/101 portable Tests bestehen**, einschließlich neun neuer Signatur-/Diagnose-/Kontrollflussprüfungen. Ein nach fehlgeschlagener Zusatzprüfung noch nicht im State bestätigtes Archive wird nicht nachträglich als verifiziert übernommen. Der erneute Besitzerlauf benutzt weiterhin denselben App-Pin und dieselbe Buildnummer; er kann ein neues Archive im vorhandenen Workspace erstellen und die bisherigen Versuche und Logs erhalten.

Die echte native Prüfung [Run 49144739919](https://github.com/bigbadboy1010/SecureChat/actions/runs/49144739919), Job `151177640444`, ist am **13.12.2026 um 19:07 Uhr Europe/Vienna** mit **success** abgeschlossen. Verwendet wurde **Xcode 26.6 (17F113)**. Der geprüfte Helper-Commit `af0144eb84be8ff160337e91ec26e6068df20746` und der ausgeführte PR-Merge `babe8d3a426df559c90664a9756f11003e1ba856` besitzen denselben Tree `b7419282c6184bb06fb7e0eb25e3b95143fbca3d`.

- Ein Apple-signiertes Systemprogramm besteht die korrigierte Inline-Apple-Anchor-Regel mit dem tatsächlichen Produktions-Argument-Builder.
- Ohne das führende `=` wird der gemeldete Dateiname-/Syntaxfehler reproduziert.
- Eine syntaktisch korrekte, aber falsche Identifier-Regel wird von `codesign` inhaltlich abgelehnt.
- Die tatsächlichen Team-/Archive- und Distribution-Regeln werden von `csreq` erfolgreich geparst.
- Zwei reale Xcode-Preflights einschließlich Wiederanlauf erhalten denselben vollständigen Source-Hash und den vorhandenen State.

Die [bereinigte Evidenz](evidence/testflight-signature-cli-2026-12-13.json) enthält alle fünf Signaturbeobachtungen, die Quellhashes, den getrennt gekennzeichneten Besitzerbeleg und die verifizierte SHA-256 des CI-Artefakts. Die CI erzeugt dabei kein App-Archive, keine IPA und keinen Upload; die tatsächliche App-Signaturprüfung stammt aus dem Besitzerlauf. Der neue Standalone-Starter wurde aus einem neuen Verzeichnis ohne benachbarten Helper erfolgreich über HTTPS geladen, gegen Helper-SHA-256 `7802e293c877b1bf6c38e4f74cf458ef9e545b2b0ff01333c292a42df9fe458e` geprüft und mit `--help` ausgeführt. Der nächste Besitzerlauf setzt den autorisierten Archive-/Export-/Uploadablauf fort.

## Korrektur des IPA-Packagings bei Homebrew-rsync im PATH

Der Besitzerlauf am 13.12.2026 um **19:13 Uhr Europe/Vienna** erstellte ein neues Archive und bestand mit dem korrigierten Helper die vollständige Archive-Prüfung. Der Wiederanlauf um **19:14 Uhr** übernahm denselben bestätigten Versuch `20261213T181312Z-archive-a8e97ce4` aus dem vorhandenen State, statt erneut zu archivieren. Beide lokalen Exportversuche endeten mit Exit **70** und `error: exportArchive Copy failed`. Eine geprüfte IPA oder ein Upload wurde dabei nicht protokolliert.

Die daraufhin vom Besitzer bereitgestellten Xcode-Pipeline-Diagnosen grenzen die Ursache eindeutig ein:

- Kopieren der App und der XCFramework-Signaturen durch `/usr/bin/ditto` endete jeweils mit Exit **0**. Die Pipeline führte auch die erneute App-Signierung aus.
- Im Schritt `IDEDistributionCreateIPAStep` startete Xcode `/usr/bin/rsync -8aPhhE` für das lokale Kopieren der Symboldateien mit `--link-dest`.
- Dieser Aufruf scheiterte mit `rsync: on remote machine: --extended-attributes: unknown option`, anschließend `syntax or usage error ... [server=3.5.2]`.
- `/usr/bin/rsync --version` zeigte Apples **openrsync / Protokoll 29 / rsync 2.6.9 compatible**. Die Auflösungsreihenfolge zeigte dagegen `/opt/homebrew/bin/rsync` vor `/usr/bin/rsync`. Auf dem betroffenen Datenvolume waren **86 GiB frei**.

Apples Quellcode erklärt die zunächst widersprüchliche Kombination: [openrsync/fargs.c](https://github.com/apple-oss-distributions/rsync/blob/main/openrsync/fargs.c) setzt den Standardnamen des Gegenprozesses auf `rsync` und ergänzt die Apple-Option `--extended-attributes`; [openrsync/main.c](https://github.com/apple-oss-distributions/rsync/blob/main/openrsync/main.c) startet diesen Prozess über `execvp`. Auch der absolute erste Aufruf `/usr/bin/rsync` kann deshalb einen inkompatiblen Gegenprozess aus dem geerbten `PATH` starten. Die Meldung „on remote machine“ stammt hier aus diesem lokalen Zwei-Prozess-Kopiervorgang und belegt keinen Zugriff auf den Lenovo-Server.

Der Helper setzt für seine Xcode-Prozesse jetzt gezielt `PATH=/usr/bin:/bin:/usr/sbin:/sbin`: Werkzeugprüfung, Build-Einstellungen, Archive, lokaler Export und Uploadexport verwenden dieselbe Umgebung. Die übrige Prozessumgebung, insbesondere Home-Verzeichnis, Xcode-Auswahl und explizite Account-/Signing-Konfiguration, wird übernommen. Die Änderung gilt nur für diese Kindprozesse; der Shell-PATH und die Homebrew-Installation werden nicht bearbeitet. Archive-/Source-/IPA-Hashformat, State-Schema, App-Pin, Buildnummer und Upload-Wiederholungsschutz bleiben erhalten.

Zusätzlich zeigt der Helper bei Archive-/Exportfehlern ausgewählte, begrenzte und bereinigte Xcode-Fehlerdiagnosen. Rohoutput, Fehlerstartstatus und privates Log bleiben unverändert erhalten. Der Uploadpfad wertet weiterhin den ursprünglichen Output aus; eine Diagnosebereinigung verändert keine Einstufung als bestätigt, abgelehnt oder unklar.

**112/112 portable Tests bestehen**, einschließlich elf neuer Environment-, Diagnose- und Export-/Upload-Kontrollflussprüfungen. Harmlose echte Kindprozesse bestätigen den festen PATH und die erhaltene übrige Umgebung; Exportfehler erhalten das bestätigte Archive, die State-Bytes und die bisherigen Logs. Python-3.9-Grammatik und Syntax sowie `git diff --check` bestehen. Der zusätzliche native Test stellt einen kontrollierten fremden rsync-Gegenprozess vor die Systemwerkzeuge und prüft anschließend mit dem Produktions-Environment denselben Kopiervorgang einschließlich Dateiinhalten und Extended Attributes.

Für das bereits bestätigte Besitzer-Archive wurde unmittelbar ein gezielter Aufruf des bisherigen geprüften Starters mit dem festen System-PATH bereitgestellt. Sein tatsächliches Export-/Uploadergebnis und der ergänzte native Regressionstest werden getrennt dokumentiert, sobald sie vorliegen. Eine korrigierte Umgebung allein ist noch kein erfolgreicher IPA- oder Apple-Nachweis.
