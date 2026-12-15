# PrivateRoom

<img src="PrivateChat/Assets.xcassets/AppIcon.appiconset/securechat-appicon-1024.png" width="112" height="112" alt="PrivateRoom: a room inside a speech bubble">

A private space for conversations: an iPhone/iPad messenger with encrypted local storage, deliberate contact verification and a clear account of its limits.

**Development status, 13 December 2026:** the current remediation candidate is **1.5.3 (20)**, based on the unmerged 1.5.2 (19) security branch. It updates vodozemac to 0.11.2, repairs receipt/outbox and deletion lifecycles, delays sensitive-state loading until unlock, and improves the adaptive chat/pairing interface. Implementation details, migration rules, current validation evidence and remaining work are recorded in [the remediation report](Docs/REMEDIATION-2026-12-13.md). The owner has requested TestFlight delivery after technical validation; the actual [Apple/compliance and upload preparation status](Docs/RELEASE-1.5.3-TESTFLIGHT.md) is tracked separately.

This is a source candidate, not an accepted production release. The existing security/distribution gate remains closed: independent integration review, physical two-device interoperability, coordinated relay rollout and Apple encryption declarations require separate evidence. Historical simulator/build results are not acceptance of candidate 20. No independent audit, TestFlight availability or live backend upgrade is claimed by this change.

The October implementation and release history remains in [the forward-secrecy design](Docs/FORWARD-SECRECY-2026-10-18.md), [candidate-19 release status](Docs/RELEASE-1.5.2-SECURITY.md) and [October review](Docs/PRIVATEROOM-REVIEW-2026-10-13.md). Distributed legacy builds used static pairwise encryption; they do not gain forward secrecy from a source change in this branch.

## What the candidate implements

- **Chats and private notes:** conversations with verified contacts, local notes, drafts, search, stars, pins and archive. Local notes have no external recipient.
- **Media:** photos, short videos and files, with encrypted local storage and encrypted chunked relay transfer; the attachment limit is 8 MiB.
- **Deliberate trust:** signed version-3 contact codes and SC3 safety numbers bind both parties' signing and key-agreement keys. Both users compare the number through a trusted second channel before enabling contact messaging.
- **App access:** device-owner authentication, manual lock, inactive-screen privacy cover, background relock and user-session checks around sensitive actions. Failed or stale authentication must not reopen a locked session.
- **Clear delivery state:** queued, sending, accepted by the relay, delivered and failed are distinct. Relay acceptance is not delivery; delivery is not a read receipt. Local notes display **Lokal gespeichert**, not a claim of external delivery; these presentation labels do not alter persisted protocol states.
- **Privacy controls:** optional list-preview masking, reduced keyboard suggestions, encrypted drafts, local retention controls and explicit local deletion confirmations. List masking does not prevent screenshots.
- **Intentional sharing:** transcripts are plaintext exports. The app shows the content and warning before sharing. Its explicit clipboard-copy actions remain local to the device and expire after one minute.
- **A focused interface:** animated introduction with Reduce Motion support, Chats / Kontakte / Privatsphäre, direct contact-to-chat actions and technical configuration outside the ordinary messaging flow.

Current validation is tracked in the dated remediation report and exact-commit GitHub Actions runs. The iOS workflow rebuilds device and simulator cryptographic libraries from the locked sources, checks their source/artifact manifest, runs the hosted Swift tests and compiles Release. The dependency workflow runs Rust regressions, current RustSec advisories and a complete Cargo dependency-graph SBOM. These checks do not replace physical-device or independent integration acceptance.

## Data and trust boundaries

```mermaid
flowchart LR
    A[Device A: keys and encrypted local stores] -->|HTTPS: signed encrypted packets| R[Relay: ciphertext and delivery metadata]
    R -->|HTTPS: encrypted packets| B[Device B: keys and encrypted local stores]
    A <-. SC3 comparison through a trusted second channel .-> B
```

The relay is not given message or attachment plaintext by the intended client path. It still processes peer identifiers, packet identifiers, timestamps, recipient routing, ciphertext sizes and acknowledgements. Its network connection can reveal IP addresses and operational metadata. Encryption does not provide complete anonymity or resistance to traffic analysis.

Local message, draft and attachment stores use AES-GCM with device-bound Keychain keys and are excluded from cloud backup. There is no accepted device-transfer or recovery workflow yet: device loss, reinstalling or changing devices can mean permanent data loss. New routine server backups exclude live message queues, acknowledgement tombstones and nonce state; historical encrypted backup and recovery copies still exist. Deleting a local copy does not erase copies retained by recipients or immediately erase those historical copies. Sanitized relay logging also does not eliminate operational metadata retained by the shared reverse proxy's global error logging.

Camera and microphone access follows user-initiated QR, photo or video actions. No advertising or third-party analytics SDK is included in the active client. Diagnostic reports omit chat text, private keys and access tokens, but their technical metadata still deserves review before sharing.

## Active cryptography, without inflated claims

New remote messages in this source candidate use **vodozemac 0.11.2 Olm** through the bounded Rust bridge. It supplies the existing reviewed Olm construction; PrivateRoom's integration and lifecycle still need their own independent review.

| Purpose | Current source candidate |
|---|---|
| Device signing identity and signed contact codes | Ed25519 through CryptoKit |
| New remote message encryption | vodozemac Olm, signed prekey binding and persisted ratchet state |
| Retry behavior | Persisted identical packet ID, ciphertext and signature |
| Local encrypted stores | AES-GCM with device-bound Keychain keys |
| Contact verification | Full SC3 fingerprint; 16 variable hexadecimal groups, with the SC3 format prefix shown separately |
| Relay requests | Peer-bound Ed25519 signatures; signed enrollment proves key possession |

Legacy protocol helpers remain for explicit compatibility tests and migration boundaries. They are not an automatic fallback for failed Olm sends. The disabled experimental custom ratchet does not justify additional security claims. Olm integration does not make this app Signal, anonymous or independently audited.

## Testing the owner beta

1. Build on a trusted Mac with an installed Xcode toolchain and the matching iOS SDK. Follow [the source/artifact verification instructions](Docs/SBOM.md#building-the-cryptographic-libraries); open `PrivateChat.xcodeproj`, scheme `PrivateChat`.
2. Keep the existing registered bundle identity `org.francois.PrivateChat` for the owner's app. A separate developer fork needs its own signing identity; changing an identifier is not a security migration strategy.
3. Start with local notes. Connecting PrivateRoom is an explicit user action, not an automatic effect of saving a URL.
4. For remote tests, use the approved beta relay contract and two separate approved test identities. Share both contact codes and compare the full SC3 number on both devices through a trusted second channel.
5. Test text, attachment, interruption/retry, relaunch, local deletion and background lock. A local loopback test alone does not establish genuine two-device compatibility.

When the TestFlight build becomes available, relay admission is a **separate explicit beta step**. Each of the two device installations must provide its own **public signed contact code** for approval through the supported contact route. Private keys, passwords and operator secrets are never requested. After admission, compare the full SC3 number on both devices over a trusted second channel. Use only synthetic, non-sensitive test content. Uploading a build or joining TestFlight does not by itself approve a device for relay access.

The canonical public host is [securechat.team](https://securechat.team/). Its public health endpoint reports **0.2.2+4ad9d06** on 13 December; candidate 20 requires the prepared **0.3 consent/prekey/protocol-4 contract**. A compatible production rollout has not been performed in this work. The prepared server also requires consent from older clients, so a shared-host upgrade must be coordinated with the test devices or performed in an isolated compatible test environment. See [current relay compatibility](Docs/RELAY-1.5.3-COMPATIBILITY.md) before remote testing. Approved owner-beta devices authenticate with their own signing identity; the canonical-host client uses no consumer or operator bearer token. A custom relay remains an advanced, explicitly configured feature.

Messages are polled while the app is open and unlocked. There is no shipping promise of background camera activity, guaranteed background delivery, push alerts, calls, group chats or device sync. Muting currently controls local unread-badge behavior.

## Public source and private operations

This repository contains the client, protocol-facing models and tests. Source visibility is not a substitute for an audit; hiding a cryptographic algorithm is not a security boundary.

Keep real private keys, access tokens, operator configuration, deployment credentials, infrastructure addresses, backups, device/peer allowlists, production logs and personal test messages outside this repository. Public design and protocol documentation may explain algorithms, data fields and threat-model limits without exposing those secrets. Do not paste a diagnostic report into a public issue without reviewing its metadata.

The public product name is **PrivateRoom**. Public static project-site source is mirrored in `Website/`; runtime operator configuration and backend state remain private. `SecureChat`, `PrivateChat`, existing source paths, bundle identifiers and protocol header names may remain as technical compatibility names. Existing phase/sprint notes, earlier release listings and old runbooks describe historical work; they do not establish current release or security status. This README, [SECURITY.md](SECURITY.md) and the dated review take precedence for current product claims.

## Help, privacy and security reports

- [Project site](https://securechat.team/)
- [Privacy in German](https://securechat.team/privacy-de.html) · [Privacy in English](https://securechat.team/privacy.html)
- [Support](https://securechat.team/support.html) · [Security model](https://securechat.team/security.html)
- Security reports: follow [SECURITY.md](SECURITY.md); supported contact **miggu69@gmail.com**. Do not disclose vulnerabilities, keys or real messages in public issues.

The repository retains its existing [AGPL-3.0-or-later license](LICENSE). This documentation does not change the license or certify a future distribution arrangement.

## Published website and declaration evidence

The product/support/privacy pages for PrivateRoom and ParaRoam are live on miggu69.info. See [published websites and compatible server patch](Docs/PUBLIC-WEBSITES-2026-10-18.md), the [catalogue source overlay](Website/CatalogueDelta-20261018/README.md), and [actual Apple declaration requirements](Docs/EXPORT-COMPLIANCE-2026-10-18.md). These publications do not authorize distribution of candidate 19.
