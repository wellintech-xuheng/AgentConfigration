# Gateway failure-first contract tests

These tests freeze the security boundary before the gateway implementation exists.

The expected production namespace is `Dify.CommercialLicense.Gateway`. The tests require the following public contract:

- `RecoveryRoutePolicy.IsAllowedWhileLocked(method, path)` performs exact, case-sensitive recovery-route matching.
- `GatewayAuthorizer.AuthorizeAsync(method, path, cancellationToken)` fails closed for agent errors, stale attestations and internal errors.
- `LicenseUploadService.InstallAsync(stream, contentType, declaredLength, cancellationToken)` validates size and media type before reading, validates the complete candidate before one atomic replacement, and preserves the old license on every failure.
- `GatewayStatusPresenter.Create(snapshot)` returns a DTO that cannot serialize raw hardware evidence, signatures or the complete license document.
- `AgentAttestation.GetSigningPayload()` returns deterministic domain-separated canonical bytes.
- `AgentAttestationVerifier.Verify(...)` binds purpose, audience, nonce, caller, license digest, machine code and device public key; it checks issue/expiry times, verifies Ed25519, and consumes the nonce exactly once.

The first run is expected to fail because `CommercialLicense.Gateway` is deliberately absent. That failure is the Phase 2 implementation baseline, not a passing acceptance result.
