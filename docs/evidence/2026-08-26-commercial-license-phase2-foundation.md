# Commercial license phase 2 foundation evidence

Date: 2026-08-26

## Scope completed

- Added strict license parsing, restricted RFC 8785 canonicalization, Ed25519 verification, permanent/term/grace policy, machine binding and trusted-time primitives in `CommercialLicense.Core`.
- Added Windows hardware identity, LocalMachine DPAPI storage, atomic protected files, license install ordering, nonce replay protection, domain-separated device attestation and strict dual-slot trusted-time journal behavior in `CommercialLicense.WindowsAgent`.
- Added Gateway recovery allowlist, random 256-bit challenges, attestation verification, replay rejection, fail-closed authorization, bounded JSON upload with validation-before-replace and non-secret status projection in `CommercialLicense.Gateway`.
- Corrected two test-infrastructure defects: xUnit 2.9 cancellation compatibility and a supposed alternate Ed25519 public key that was identical to the signing key.

## Current Release test evidence

All commands used single-node MSBuild with node reuse and shared compilation disabled.

- Core: 49 passed, 0 failed, 0 skipped.
- Windows Agent: 24 passed, 0 failed, 0 skipped. The Windows-only DPAPI test executed on this Windows host.
- Gateway: 55 passed, 0 failed, 0 skipped.
- Gateway gap tests first produced four failures for swallowed caller cancellation, declared/body length mismatch, empty upload and negative declared length. The production implementation was then corrected and the complete Gateway suite passed.
- Trusted-time gap tests first proved that initial save wrote only one slot. First initialization now writes both authenticated slots. Independent security review rejected one-slot recovery because it permits rollback to an older valid state; the final behavior follows the approved design and locks when either initialized slot is missing, corrupt or unauthenticated.

## Independent validation boundary

Verified at component level:

- 32-byte random Gateway challenges are unique across tested requests and are bound into the signed attestation.
- Binding, time, Ed25519 signature and replay checks fail closed.
- Recovery routes bypass the Agent intentionally and all tested business routes require authorization.
- Encoded, double-encoded, traversal, query, fragment, case, NUL, backslash and double-slash recovery-route variants are denied.
- Upload rejects unsupported media types, declared or actual overflow, mismatched/empty/negative lengths and invalid candidates without replacing the existing license.

Not yet implemented or proven:

- Executable Windows service and Linux Gateway hosts, mTLS transport and a real `IAgentAttestationClient`.
- Server-owned installed-license validation that derives the digest, machine/device binding and trusted-time state instead of accepting injected bindings.
- Production embedded issuer public-key allowlist and real persistent license store/validator wiring.
- Gateway middleware, complete license recovery portal/routes, nginx `auth_request`, Dify API/task enforcement, single-workspace enforcement and offline frontend.
- Docker build/start, restart persistence, tamper test and the mandatory two-Windows-machine copy test.

Therefore Phase 2 has a tested cryptographic/storage foundation, but the commercial authorization system is not yet an end-to-end security boundary and must not be released.
