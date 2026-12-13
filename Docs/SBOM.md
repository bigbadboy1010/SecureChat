# PrivateRoom dependency and native-artifact evidence

Updated: 13 December 2026. Scope: the iOS client in this repository. Historical references to a WebRTC package or an in-tree RelayServer are not the current client dependency graph.

## Sources of truth

- `Crypto/PrivateRoomOlm/Cargo.toml` pins vodozemac **0.11.2**.
- `Crypto/PrivateRoomOlm/Cargo.lock` fixes the complete resolved Rust graph.
- `Crypto/PrivateRoomOlm/rust-toolchain.toml` fixes **Rust 1.90.0**.
- `Crypto/PrivateRoomOlm/DEPENDENCIES.json` and `licenses/` retain registry-package metadata and upstream license notices.
- `scripts/generate-client-sbom.py` reads `cargo metadata --locked`, including resolved dependency edges, rather than assuming an empty SwiftPM dependency list means the application has no dependencies.

The current lock resolves 79 registry packages plus the local bridge. The CycloneDX 1.5 document includes their identities, versions, package URLs, available SPDX expressions, repository links, dependency edges and the lockfile SHA-256. It does not claim to inventory Apple SDK internals or the separately maintained relay. No private local source paths are emitted. Generation also rejects drift between the actual locked packages and the committed dependency/license inventory. The bundled `ThirdPartyCryptoNotices.txt` is generated from that inventory and the full upstream license texts; CI checks it with `scripts/generate-crypto-notices.py --check`. After a reviewed dependency/license update, regenerate it with `python3 scripts/generate-crypto-notices.py`.

## Running validation

```sh
rustup toolchain install 1.90.0 --profile minimal
cargo +1.90.0 test --locked --manifest-path Crypto/PrivateRoomOlm/Cargo.toml
cargo +1.90.0 install cargo-audit --version 0.23.0 --locked
scripts/dep-audit.sh
scripts/sbom-generate.sh
python3 scripts/generate-crypto-notices.py --check
python3 -m unittest discover -s scripts/tests -p 'test_*.py' -v
```

`build/audit.json` contains the real cargo-audit result and `build/sbom/privateroom-ios.cdx.json` the complete dependency graph. Audit/network/parser errors retain a failing exit status. There are no ignored advisory IDs or severity exclusions in the new workflow. The legacy shell entry points now route to these real client tools; asking them to audit the absent relay fails with an explicit explanation.

The `dependencies` workflow runs on pull requests, main pushes, version tags and a weekly schedule, retaining evidence for 90 days. A clean report describes known advisories at its recorded database revision, not absence of all vulnerabilities.

## Building the cryptographic libraries

On a trusted Mac with Xcode selected:

```sh
rustup toolchain install 1.90.0 --profile minimal --target aarch64-apple-ios,aarch64-apple-ios-sim,x86_64-apple-ios
Crypto/PrivateRoomOlm/build-xcframework.sh /tmp/PrivateRoomOlm-reviewed.xcframework
```

The output path must not already exist. Review the build result, then replace the generated `Vendor/PrivateRoomOlm.xcframework` with that complete framework and record/verify its manifest:

```sh
python3 scripts/crypto-artifacts.py record
python3 scripts/crypto-artifacts.py verify
```

`record` requires the pinned Rust compiler and a real `xcodebuild -version` result. Schema 2 records a canonical digest of the Rust source tree, header/module map, Cargo files, toolchain declaration, build script and verifier. Every shipped framework file is separately hashed and size-checked. Verification rejects stale source bindings, legacy manifests, missing/extra files, symlinks and modified binaries. The app target runs this verification before compilation, including local builds. Merely editing a version string in an old binary manifest cannot satisfy the gate.

The macOS CI workflow builds all three architectures from source, creates and verifies the manifest, saves the complete framework as a commit-named artifact, then runs native tests and unsigned Release compilation. Reviewed generated framework files and the manifest are committed together. Manifest hashes provide consistency evidence, not an independent code-signing or reproducible-build certification.

## Patched dependencies in candidate 20

| Package | Previous | Candidate | Reason |
|---|---:|---:|---|
| vodozemac | 0.11.1 | 0.11.2 | Upstream security patch within the existing API line |
| ctutils | 0.4.3 | 0.4.4 | RUSTSEC-2026-0385 |
| curve25519-dalek | 5.0.0 | 5.1.0 | RUSTSEC-2026-0620 |
| serde_json | 1.0.154 | 1.0.157 | RUSTSEC-2026-0649, -0650, -0659 |

References: [vodozemac 0.11.2 release](https://github.com/matrix-org/vodozemac/releases/tag/0.11.2), [RustSec advisory database](https://github.com/RustSec/advisory-db). See the dated remediation report for executed evidence and remaining release requirements.
