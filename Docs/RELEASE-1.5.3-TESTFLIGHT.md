# PrivateRoom 1.5.3 (20): TestFlight-Vorbereitung

Stand: 13. Dezember 2026. Dies ist der neue Quellkandidat, noch keine Behauptung eines akzeptierten oder installierbaren Apple-Builds.

**Aktueller Lieferstand:** **1.5.3 (20)** ist auf dem Besitzer-Mac archiviert und als Distributions-IPA vollständig vom Helper geprüft. Die gezielte System-PATH-Korrektur behebt den belegten Konflikt zwischen Apples `openrsync` und Homebrew-rsync. Der anschließende Uploadversuch endete mit Exit **70** und Apples ausdrücklicher Meldung **Invalid Export Compliance Code**. Das am 20.10. hochgeladene Verschlüsselungsdokument steht bei der erneuten Live-Prüfung weiterhin auf **In Review**, ohne genehmigten Schlüsselwert. Der Helper speichert den Upload konservativ als **`uncertain`** und sperrt eine Wiederholung. Build 20 ist in der aktuellen Upload-/TestFlight-Ansicht nicht sichtbar; erfolgreich abgeschlossene Apple-Verarbeitung und Testerverfügbarkeit sind nicht bestätigt.

## Eigentümerauftrag

Nach der Beauftragung der technischen und optischen Korrekturen hat der Eigentümer ausdrücklich verlangt, den neuen Build nach erfolgreicher technischer Prüfung zu TestFlight hochzuladen, damit er getestet werden kann. Die buildbezogene Upload-Autorisierung in `Config/SecurityReleaseGate.json` ist deshalb auf **1.5.3 (20)** aktualisiert. Der frühere tatsächliche Uploadfehler von Build 19 bleibt als Historie erhalten.

Die Autorisierung ist von technischen Prüfungen, Apple-Compliance und tatsächlicher Tester-Verfügbarkeit getrennt. Es werden weder eine unabhängige Sicherheitsprüfung noch eine Apple-Freigabe behauptet. Der allgemeine Distributions-Gate bleibt geschlossen, solange seine Nachweise fehlen. Der Upload-only-Check lässt ausschließlich den explizit autorisierten Build und die ehrliche Erklärung nicht ausgenommener Verschlüsselung zu.

## Tatsächlich in App Store Connect beobachtet

- App: PrivateRoom, Bundle `org.francois.PrivateChat`, Apple-App-ID `6779635165`.
- Aktuell testbar: **1.5.1 (18)**, Status **Testing**, mit bestehenden internen und externen Gruppen.
- Build 19 ist nicht als erfolgreich verarbeiteter Upload sichtbar.
- Auch **Build 20** erscheint bei der erneuten Live-Prüfung nach dem Uploadfehler nicht in der nach neuestem Datum geordneten Uploadliste. Diese Momentaufnahme allein beweist keinen endgültigen Verarbeitungszustand; die ausdrückliche Fehlermeldung stammt aus dem zugehörigen Besitzer-Uploadlog.
- Das ANSSI-Dokument ist inzwischen **vorhanden** und wurde am **20.10.2026** hochgeladen. Die historische Aussage, die Unterlage fehle, ist überholt.
- Apple zeigt für dieses Dokument weiterhin **In Review** und keinen genehmigten Key Value. Der private Nachweis und seine Referenznummer werden nicht in dieses öffentliche Repository kopiert.
- Die von Apple genannten Metadatenvoraussetzungen wurden zusätzlich gelesen: Die deutsche App-Beschreibung ist ausgefüllt, und **175 Länder/Regionen** werden unter Verfügbarkeit als verfügbar angezeigt. Das bestätigt vorhandene Angaben, nicht deren rechtliche oder fachliche Anerkennung durch Apple. Es wurden dabei keine Metadaten oder Länder geändert.
- Der vorhandene Xcode-Cloud-Workflow **PrivateRoom — iOS Simulator QA** verwendet ein separates QA-Repository, baut einen Simulator und hat keine Archive-/TestFlight-Postaktion. Er ist daher kein bereits vorhandener signierter Uploadweg für diesen SecureChat-Branch.

Quellen: [TestFlight](https://appstoreconnect.apple.com/apps/6779635165/testflight/ios), [App-Information und Verschlüsselungsunterlagen](https://appstoreconnect.apple.com/apps/6779635165/distribution/info). Die Aussagen beschreiben die am 13.12. tatsächlich sichtbare Oberfläche; sie sind keine neue behördliche oder rechtliche Einstufung.

## Technischer Lieferstand

Die Quelländerungen, neuen Regressionen und Grenzen stehen im [Remediation-Bericht](REMEDIATION-2026-12-13.md). Die Kryptobibliotheken für Gerät und beide Simulatorarchitekturen sind aus den gepinnten Quellen gebaut und mit einem Schema-2-Manifest an genau diese Quellen gebunden. Der Build prüft diese Bindung auch lokal vor dem Kompilieren.

Der native [Run 49133738902](https://github.com/bigbadboy1010/SecureChat/actions/runs/49133738902) ist für den Quellstand **`1faa2632aff9d2413321f87265c2a5a5bd47fca6`** abgeschlossen: **233 Tests, 0 Fehler**, erfolgreiche Debug-/Testbundle- und iPhoneOS-Release-Kompilierung. Zwölf neue native Renderings wurden geprüft; die zuvor gefundenen Avatar-/Listenmängel und der abgeschnittene Composer sind korrigiert. Diese Belege betreffen den App-Quellstand, noch kein lokal signiertes oder bei Apple verarbeitetes Archiv.

Der neue Workflow **PrivateRoom — Manual TestFlight Review** wurde im bestehenden Produkt gespeichert:

- Repository: `bigbadboy1010/SecureChat`; exakter manueller Branch `fix/privateroom-review-20261213`.
- Projekt/Scheme: `PrivateChat.xcodeproj` / `PrivateChat`.
- Aktion: **Archive – iOS**, Distribution Preparation **App Store Connect**.
- Nächste produktweite Buildnummer bei der damaligen Workflow-Vorbereitung **vor dem lokalen Uploadversuch**: **20**, von Apple angezeigt. Das ist keine neue Aussage über die heutige Wiederverwendbarkeit der Nummer nach diesem Versuch.
- Clean Build; angezeigte aktuelle Release-Umgebung Xcode 27.2 / macOS 27.2.1.
- Keine automatische Testergruppenaktion. Der ältere Simulator-QA-Workflow blieb unverändert.

[Vorbereiteter Cloud-Workflow](https://appstoreconnect.apple.com/teams/c0f24b9e-ebab-4ce8-b18c-8f089b9c1b8c/xcode-cloud/products/d6214269-52b9-4f25-9865-ec668c5efed4/workflows/e6004f88-9adf-44e9-ba6d-1a056ecde75b).

### Tatsächliche Cloud-Blockade

Die anschließende Live-Prüfung der [Cloud-Buildübersicht](https://appstoreconnect.apple.com/teams/c0f24b9e-ebab-4ce8-b18c-8f089b9c1b8c/xcode-cloud/products/d6214269-52b9-4f25-9865-ec668c5efed4/groups) am 13.12. zeigte **Usage Limit Reached**. Laut Apple ist das Monatskontingent ausgeschöpft und wird am **11. Januar 2027** zurückgesetzt. Es wurde kein kostenpflichtiges Upgrade vorgenommen und noch kein neuer Cloud-Build gestartet. Die Produktnummer 20 blieb bei dieser früheren Prüfung vor dem lokalen Uploadversuch verfügbar. Diese Kontingentsperre ist von Apples noch offener Verschlüsselungsprüfung getrennt.

Als alternativer Lieferweg wurde ein vollständiger lokaler Mac-Helper implementiert, der an den geprüften Commit gebunden ist. Dabei bleiben Projektidentität, Buildnummer, Verschlüsselungsdeklaration und Prüfnachweise erhalten; ein neues Cloud-Abonnement ist dafür nicht erforderlich. Zum Zeitpunkt dieser ersten Implementierung bestanden **75/75 portable Python-Tests**, einschließlich 71 neuer Liefer-/Resume-Prüfungen und vier bestehender Kryptomanifest-Tests; der lokale Mac-Lauf stand damals noch aus. Seine späteren Ergebnisse und Korrekturen sind unten protokolliert. Der konkrete lokale Ablauf steht im [TestFlight-Runbook](IOS-TESTFLIGHT-RUNBOOK.md).

Ein Simulator-Erfolg gilt nicht als signiertes Archiv, und ein Archiv gilt nicht als von Apple akzeptierter Upload. Die neue TestFlight-Anforderung wird erst als erledigt bezeichnet, wenn Apple den konkreten Build tatsächlich verarbeitet hat und er für die beabsichtigten Tester verfügbar ist.

## Unveränderte korrekte Deklaration

`ITSAppUsesNonExemptEncryption` bleibt **true**. Kein erfundener `ITSEncryptionExportComplianceCode` wird hinzugefügt. Die inzwischen eingereichte Unterlage wird nicht durch eine technische Zusammenfassung ersetzt. Der aktuelle Uploadversuch von Build 20 meldet **Invalid Export Compliance Code**, jedoch ohne numerischen ITMS-Code im bereitgestellten Xcode-Output. Der historische Fehler **90592** von Build 19 wird damit nicht als neuer numerischer Fehlercode ausgegeben. Ein tatsächlich von Apple genehmigter Schlüssel muss zuerst der richtigen App und Dokumentation zugeordnet und anschließend in einem regulär geprüften neuen Quellkandidaten berücksichtigt werden.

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

Der ergänzte native [Run 49146489546](https://github.com/bigbadboy1010/SecureChat/actions/runs/49146489546), Job `151183265878`, endete am **13.12.2026 um 19:24 Uhr Europe/Vienna** mit **success**, Xcode **26.6 (17F113)**. Der geprüfte Helper `74633382b98d5d6babb6a54b5eda9a2285bc12a4` und der ausgeführte PR-Merge `c4ed2ed62e6ceeb35b0575ce91973fc84da412d4` besitzen denselben Tree `830b81d3b647c2ab0560334fa81ad49c517505d5`. Der unsichere PATH rief den kontrollierten Gegenprozess mit `--server` und `--extended-attributes` auf und scheiterte. Mit dem Produktions-Environment endete der echte Kopieraufruf mit Exit **0**, erhielt Dateiinhalt und Extended Attribute und startete keinen fremden Gegenprozess. Beide echten Xcode-Preflights, State-/Quellhash-Erhaltung und die Signatur-CLI-Prüfungen bestehen weiterhin. [Bereinigte Evidenz einschließlich verifizierter Artefaktprüfsumme](evidence/testflight-rsync-environment-2026-12-13.json).

### Tatsächlicher Besitzerexport mit korrigiertem Prozess-PATH

Der unmittelbar bereitgestellte Aufruf des bisherigen geprüften Starters mit `PATH=/usr/bin:/bin:/usr/sbin:/sbin` bestand auf **Xcode 27.0** den lokalen Export und die vollständige IPA-Prüfung. Das gespeicherte Archive `20261213T181312Z-archive-a8e97ce4` wurde wiederverwendet; Exportversuch `20261213T181907Z-export-de60890a`. Der Helper bestätigte die Distribution-Signatur einschließlich Apple-Distribution-OID, Team-/App-Entitlements, `get-task-allow=false` und App-Store-Profil. Der Besitzer meldete `Verified archive`, `Verified IPA` und IPA-SHA-256 **`fc948dfc9fbf2f9ed7c7a094df0873d5e5f0e93e44a2463407a90d5664fc133d`**.

Danach begann der autorisierte Uploadexport `20261213T181924Z-upload-eb182cb5`, Log `20261213T181924Z-a3a0e29b-upload.log`. Er lief über die 120-Sekunden-Fortschrittsmeldung hinaus und endete mit Exit **70**. Die anschließend rein lesend bereitgestellte Ausgabe belegt um **19:21:28 Europe/Vienna** Apples Meldung **Invalid Export Compliance Code**: Der leere Schlüsselwert in der App stimmt laut Apple nicht mit ihrer Verschlüsselungsdokumentation überein. Apple-Request-IDs und private Zertifikatdetails werden hier nicht veröffentlicht. Dieser tatsächliche Distributions-IPA-Nachweis wird nicht mit einer erfolgreichen Apple-Annahme oder installierbaren TestFlight-Version gleichgesetzt.

## Aktuelle Uploadsperre und nächster belegbarer Schritt

Der Besitzer las anschließend `upload_status=uncertain`, `uploaded_at=null` und den ursprünglichen Exit-70-Fehler aus dem gespeicherten State. Der derzeitige Helper erkennt nur das strukturierte Format `ERROR ITMS-90592` als eindeutige Compliance-Ablehnung. Die vorliegende Xcode-Meldung enthält diese numerische Form nicht; deshalb greift der konservative Schutz für einen bereits gestarteten Upload. Auch `--retry-failed-upload` hebt `uncertain` nicht auf. Der aktuelle Starter und die PATH-Korrektur ändern diese Entscheidung nicht.

Die erneute Live-Prüfung bestätigt ein am **20. Oktober 2026** hochgeladenes Dokument mit Status **In Review** und Key Value **„–“**. Build **1.5.1 (18)** bleibt **Testing**. App-Beschreibung und Verfügbarkeit sind vorhanden. Diese Beobachtungen stützen den fehlenden genehmigten Schlüssel als aktuellen Uploadblocker; sie erklären nicht, warum Apple die Dokumentprüfung noch nicht abgeschlossen hat. Die [offizielle Apple-Anleitung](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation) beschreibt die Ausgabe des Schlüsselwerts nach Genehmigung der Dokumentation.

Die vollständige [Supportanfrage an Apple](APPLE-EXPORT-COMPLIANCE-SUPPORT-DRAFT.md) wurde am **13.12.2026 nach ausdrücklicher Eigentümerfreigabe gesendet**. Apple bestätigt den Eingang mit einer neuen Fallnummer und kündigt eine Antwort per E-Mail an. Die Anfrage klärt Prüfstatus, gegebenenfalls fehlende Angaben und die Zuordnung der bestehenden Unterlage zum aktuellen Kandidaten. [Separater Versandbeleg](evidence/testflight-apple-support-submission-2026-12-13.json); die Fallnummer bleibt außerhalb des öffentlichen Repositorys. Diese Eingangsbestätigung ist keine Verschlüsselungsfreigabe und keine erfolgreiche Build-Annahme. Kein zweiter identischer Supportfall und kein weiterer Upload wurden ausgelöst.

Bis ein genehmigter, passender Code beziehungsweise eine konkrete Apple-Klärung vorliegt, erfolgt kein neuer Upload. Die vorhandenen signierten Artefakte und der State bleiben erhalten. Vor einer späteren Wiederaufnahme muss der konkrete alte Versuch anhand unveränderter Originalbelege und des Apple-Status abgeglichen werden. Eine bloße Matcher-Erweiterung würde den bereits gespeicherten `uncertain`-Zustand nicht auflösen. Der bestehende Helper besitzt keinen unterstützten Reconciliation-Befehl; erforderliche Recovery muss separat implementiert und geprüft werden, statt State manuell zu ändern. Da der aktuelle App-Pin einen nachträglich ergänzten Compliance-Code ausdrücklich ablehnt, erfordert dessen korrekte Aufnahme einen neuen überprüften Quellstand und ein neu signiertes Artefakt. Eine notwendige Buildnummer wird erst anhand des dann aktuellen Apple-Stands festgelegt.

## Nachtrag vom 14. Dezember 2026: ANSSI-Bescheinigung und Apple-Prüfung getrennt

Die nachträglich eingesehene behördliche Annahmemitteilung vom **20.10.2026** bestätigt die Annahme der Erklärung für PrivateRoom durch ANSSI und verweist auf eine separat abrufbare Bescheinigung (attestation). Die Annahmemitteilung selbst enthält keinen PDF-Anhang. Die eigentliche Bescheinigung und der exakte Inhalt des am 20.10. in App Store Connect hochgeladenen Dokuments konnten in dieser Nachprüfung nicht eingesehen und daher nicht miteinander verglichen werden. Eine Verwechslung von Eingangsbestätigung und endgültiger Bescheinigung ist eine zu prüfende Hypothese, keine nachgewiesene Ursache der Apple-Ablehnung.

Die ANSSI-Mitteilung ist weder eine unabhängige Sicherheitsabnahme noch Apples Freigabe oder Export-Compliance-Key. Vor einer etwaigen Korrektur der Apple-Unterlagen zuerst das endgültige Original aus dem authentifizierten Behördenportal abrufen, die Produktzuordnung und Geltung für den aktuellen Kandidaten (einschließlich der aktualisierten Kryptobibliotheken) prüfen und das tatsächlich hinterlegte Apple-Dokument vergleichen. Private Dokumente, Behördenreferenzen und Portal-URLs bleiben außerhalb dieses öffentlichen Repositorys. Der bestehende Supportfall bleibt der Klärungsweg; kein zweiter Fall, keine neue Dokumentübermittlung und keine Änderung der Einstufung allein aufgrund der Annahmemitteilung.

Bei der E-Mail-Prüfung am 14.12. wurde keine neue fachliche Antwort auf die bestehende Apple-Anfrage gefunden. Eine neue authentifizierte Apple-UI-Prüfung war nicht möglich; die Beobachtung vom 13.12. wird deshalb nicht als neuer Live-Status ausgegeben. Die vorhandenen Artefakte und der Uploadzustand `uncertain` bleiben unberührt. Keine Änderung der App-Quelle, des Build-Pins oder der Freigabegates.

## Nachtrag vom 14. Dezember 2026: Eigentümerbelege und Upstream-Releasevergleich

Der Eigentümer hat am 14.12. die endgültige, lokal archivierte ANSSI-Bescheinigung vom 20.10.2026 und das dazugehörige eingereichte Dossier für PrivateRoom bereitgestellt. Die Bescheinigung bestätigt die erfüllte Deklarationspflicht, gilt für Folgeversionen nur bei unveränderten kryptologischen Eigenschaften und ist keine Sicherheitszertifizierung. Die ursprüngliche Annahmemail ist damit nicht mehr unser einziger Behördenbeleg. Das Dossier benennt 1.5.2 (19), Olm 1:1, vodozemac 0.11.1, Protokoll 4, SC3, X25519, Ed25519, AES-256-CBC/GCM, HMAC/HKDF/SHA-256 und System-TLS.

Der Eigentümer hat außerdem die aktuelle Textansicht von App Store Connect übermittelt: Der angezeigte Dokumentdateiname stimmt exakt mit dem bereitgestellten offiziellen PDF überein; Upload 20.10.2026, Status **In Review**, Schlüsselwert **–**. Dies ist ein aktueller Eigentümerbeleg, keine eigene authentifizierte Browserabfrage oder Byteprüfung der Apple-Kopie. Die vorherige Hypothese einer Dateiverwechslung ist damit nicht gestützt. Keine Löschung, kein Ersatz und kein erneuter Upload des Dokuments; private Unterlagen und Referenzen bleiben außerhalb des Repositorys.

### Technischer Vergleich des festgeschriebenen Kandidaten

[Vergleich Build 19 → Build 20](https://github.com/bigbadboy1010/SecureChat/compare/53ee6f0d1ac33d66b3a99a1dc1a0671ca09736b9...1faa2632aff9d2413321f87265c2a5a5bd47fca6): sieben zusätzliche Commits, kein Rückstand. Die Cargo-Lockdateien zeigen vier Versionsänderungen. In der Rust-Bridge bleiben ausgehende und eingehende Sitzungen bei `SessionConfig::version_1()`. Die Swift-Integration behält Paketprotokoll 4 und die Signaturprüfung bei; die neue explizite `forget_peer`-Operation entfernt Peer-Sitzungen, ohne das lokale Konto oder verbrauchte One-Time-Keys zurückzusetzen. Die geänderte Aufbewahrung, Sperrung und Löschung kryptografischer Zustände ist ausdrücklich Teil der Bewertung.

| Paket | Delta | Veröffentlichte Upstream-Änderungen |
|---|---|---|
| vodozemac | 0.11.1 → 0.11.2 | [Changelog](https://github.com/matrix-org/vodozemac/blob/main/CHANGELOG.md), Release 05.11.2026: Schutz vor Panic bei fehlerhaften Ed25519-Schlüsseln; verbesserte Zeroization von RustCrypto-Abhängigkeiten und Ratchet-Material; weniger temporäre Schlüsselkopien. [RustSec](https://rustsec.org/advisories/RUSTSEC-2026-0445.html). |
| curve25519-dalek | 5.0.0 → 5.1.0 | [Changelog](https://docs.rs/crate/curve25519-dalek/latest/source/CHANGELOG.md), Release 29.11.2026: AVX-512-Korrektur, zusätzliche Punkt-/Schlüsselvalidierung und arithmetische Verbesserungen. |
| ctutils | 0.4.3 → 0.4.4 | [Changelog](https://docs.rs/crate/ctutils/0.4.6/source/CHANGELOG.md), Release 23.10.2026: Korrekturen der Constant-Time-Maskenerzeugung und 32-Bit-u128-Vergleiche. |
| serde_json | 1.0.154 → 1.0.157 | [1.0.155](https://github.com/serde-rs/json/releases/tag/v1.0.155), [1.0.156](https://github.com/serde-rs/json/releases/tag/v1.0.156), [1.0.157](https://github.com/serde-rs/json/releases/tag/v1.0.157), 06.–07.12.2026: Zahlenpräzision, Ausgabe-Pufferung, UTF-8-Fehlerdiagnostik, RawValue-Validierung und Schutz vor Stacküberlauf. |

Die veröffentlichten Release Notes aller vier Versionsdeltas sind damit abgedeckt. Kein Wechsel des verwendeten Olm-Protokolls oder der deklarierten Grundalgorithmen ist aus den geprüften Integrationsstellen und Release Notes erkennbar. Das ist keine vollständige Upstream-Quellcodeprüfung, kein unabhängiger Audit und keine rechtsverbindliche Feststellung unveränderter kryptologischer Eigenschaften; insbesondere Zeroization und Session-Lifecycle wurden tatsächlich verändert. Kein Downgrade auf die bekannte ältere Bibliotheksversion. Die Anwendbarkeit der vorhandenen Bescheinigung auf den aktuellen Kandidaten bleibt bis zur sachlichen Klärung offen. Die bereits gesendete Apple-Anfrage umfasst diese Frage. Kein neuer Fall und keine weitere Nachricht ohne konkrete Versandfreigabe.

Die Suche am 14.12. in den drei verbundenen Postfächern seit 12.12. nach dem bestehenden Fall, PrivateRoom und Export-Compliance-Begriffen ergab keine neue fachliche Antwort und keine TestFlight-Einladung für Build 20. Kein eigener authentifizierter Live-Zugriff auf Apple, kein neuer Mac-/Relay-/Zwei-Geräte-Nachweis. App-Pin, Helper, Gates, vorhandene IPA und der Uploadstatus `uncertain` bleiben unverändert. Kein Retry und kein neuer Build. Diese reine Dokumentationsänderung ersetzt keine native Prüfung.
