# Apple-Supportanfrage: PrivateRoom-Verschlüsselungsprüfung

Stand: **13. Dezember 2026**. **Vollständig vorbereitet, nicht gesendet.** Der Eigentümer hat Entwicklung und TestFlight-Lieferung autorisiert; für die nachstehende Nachricht an Apple Developer Support wird noch seine ausdrückliche Zustimmung benötigt. Es wurde kein Supportfall eröffnet und keine Antwort von Apple behauptet.

## Empfänger und Grundlage

- Empfänger: **Apple Developer Support**, Thema App Store Connect / Export Compliance.
- Offizieller Kontaktweg: [Contact Apple Developer Support](https://developer.apple.com/contact/), verlinkt in Apples Anleitung zur Verschlüsselungsdokumentation. Die tatsächlich gewählte Kategorie ist **App Setup → Encryption → Email**; [Formular](https://developer.apple.com/contact/topic/SC1110/subtopic/30067/solution/CONTACT.EML.SNR/details).
- App: **PrivateRoom**, Apple-App-ID **6779635165**, Bundle **org.francois.PrivateChat**, Team **355NB9T8RJ**.
- [Live-App-Information](https://appstoreconnect.apple.com/apps/6779635165/distribution/info) und [TestFlight](https://appstoreconnect.apple.com/apps/6779635165/testflight/ios).
- Grundlage: Besitzer-Uploadlog vom 13.12.2026 und anschließend gelesene App-Store-Connect-Oberfläche. Das Dokument wurde am 20.10.2026 hochgeladen, sein aktuell sichtbarer Status ist **In Review**, Key Value **„–“**. Daraus wird keine lückenlose Statushistorie seit dem Uploaddatum abgeleitet.

Die [offizielle Apple-Anleitung](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation) nennt App-Beschreibung und Verfügbarkeit als Voraussetzungen und die Ausgabe des Schlüsselwerts nach Dokumentgenehmigung. Beschreibung und Verfügbarkeit sind aktuell vorhanden. Ob Apple ergänzende oder aktualisierte Unterlagen benötigt, ist offen.

## Betreff

PrivateRoom (6779635165): encryption document still In Review; TestFlight upload blocked by Invalid Export Compliance Code

## Vollständiger Nachrichtentext

Dear Apple Developer Support,

Please investigate the export compliance review for our iOS app PrivateRoom:

- Apple app ID: 6779635165
- Bundle ID: org.francois.PrivateChat
- Developer Team ID: 355NB9T8RJ
- Intended TestFlight candidate: version 1.5.3, build 20

An ANSSI document was uploaded in App Store Connect on 20 October 2026. When checked on 13 December 2026, its status was still shown as In Review, and the Key Value column showed a dash. We therefore do not have an approved export compliance key to include in the app.

On 13 December 2026 at 18:21:28 UTC, an upload using Xcode 27.0 (27A266a) failed with Invalid Export Compliance Code. The diagnostic says the empty key value in the app's Info.plist does not match the app's export compliance documentation. The local archive and distribution IPA had passed our signature, provisioning profile, bundle identity and entitlement checks before this upload attempt. ITSAppUsesNonExemptEncryption remains true, and no unapproved compliance key has been inserted.

The App Description is populated, and App Store Connect currently lists 175 countries or regions as available. Version 1.5.1, build 18, remains in Testing. Build 20 was not visible in the latest Build Uploads or TestFlight list when checked after the failed attempt. We have preserved the original upload logs and have not repeated the upload.

Could you please:

1. Check the current state of the submitted encryption documentation and let us know whether any information is missing or requires correction.
2. Confirm whether the existing document is sufficient for the current candidate, or whether an updated declaration or other supporting document is required.
3. If the documentation is approved, make the correct key available for this app or explain the remaining steps required before a new TestFlight upload.

Please let us know which additional information you need. We can provide the relevant original diagnostic and documentation through a private Apple support channel if required.

Thank you,
Francois

## Vollständig vorbereitete Formularfelder

Das authentifizierte Apple-Supportformular ist ausgefüllt und für die Fortsetzung erhalten. **Send message wurde nicht betätigt.** Name und Apple-Account stammen aus den vorhandenen schreibgeschützten Accountfeldern; die Accountadresse wird hier nicht veröffentlicht. Das Formular besitzt kein eigenes Betrefffeld; der oben dokumentierte Betreff dient der Zuordnung des Entwurfs.

| Feld | Eingetragener Wert |
|---|---|
| Apple ID of the App | `6779635165` |
| Date and time issue last occurred | `13 December 2026, 18:21:28 UTC (19:21:28 CET)` |
| Message | Vollständiger unveränderter Nachrichtentext aus dem vorigen Abschnitt |

**Steps to reproduce:**

1. Open App Store Connect for PrivateRoom (app ID 6779635165) and inspect App Information > App Encryption Documentation. The document uploaded on 20 October 2026 currently shows In Review and Key Value '-'.
2. Archive version 1.5.3 (20) with Xcode 27.0 (27A266a). Export a distribution IPA and verify its signing, provisioning profile, bundle identity and entitlements; these local checks pass.
3. Upload the same verified archive using xcodebuild -exportArchive with App Store Connect distribution and destination=upload.
4. After the package/SPI analysis, Xcode reports Invalid Export Compliance Code and exits with code 70.
5. In the subsequent App Store Connect check, build 20 was not shown in the latest Build Uploads/TestFlight list. Build 18 remains Testing.

## Veröffentlichung und Fortsetzung

Dieser Entwurf enthält keine private ANSSI-Referenznummer, kein Zertifikatmaterial, keinen Apple-Request-Identifier und keine Zugangsdaten. Die eigentliche Unterlage und vollständige lokale Logs werden nicht öffentlich angehängt. Eine spätere Zusatzübermittlung wird auf die konkret benötigten Informationen begrenzt.

Die Zustimmung zum Versand dieses Textes wäre keine Zustimmung zur Änderung der Verschlüsselungseinstufung. Ein von Apple genehmigter Code wird erst nach eindeutiger Zuordnung in einen regulär geprüften neuen Quellkandidaten aufgenommen. Der vorhandene `uncertain`-State und die signierten Artefakte bleiben bis zur belegten Klärung erhalten.
