# Required Gateway API

Namespace: `Dify.CommercialLicense.Gateway`

The failure-first tests freeze the following minimum public contract. Names and observable behavior are binding; implementation details remain private.

## Application and route boundary

- `GatewayApplication.Build(...)` builds the ASP.NET Core gateway without starting it. The implementation may accept a dependency/options record so tests can supply fakes.
- `RecoveryRoutePolicy.IsAllowedWhileLocked(string method, string path) : bool`
  - exact allowed pairs: `GET /health/live`, `GET /license`, `GET /license/status`, `GET /license/machine`, `POST /license/upload`;
  - comparison is case-sensitive after safe path normalization;
  - traversal, alternate methods and all Dify business paths are denied.

## Authorization

- `GatewayAuthorizer(IAgentAttestationClient, IAttestationReplayStore, IGatewayClock, GatewayAuthorizationBinding)`
- `Task<GatewayAuthorizationResult> GatewayAuthorizer.AuthorizeAsync(string method, string path, CancellationToken)`
- `GatewayAuthorizationResult` exposes `IsAuthorized` and `GatewayDenialReason DenialReason`.
- `GatewayDenialReason` includes `None`, `AgentUnavailable`, `InvalidAttestation`.
- `IAgentAttestationClient.AttestAsync(AttestationChallenge, CancellationToken)` returns `AgentAttestation`.
- `IGatewayClock.UtcNow : DateTimeOffset`.
- Every exception and every invalid/stale attestation denies business traffic.

## Upload

- `LicenseUploadService(ILicenseStore, ILicenseCandidateValidator, int maximumUploadBytes)`
- `Task<LicenseUploadResult> InstallAsync(Stream content, string contentType, long declaredLength, CancellationToken)`
- `LicenseUploadResult` exposes `IsInstalled` and `LicenseUploadFailure Failure`.
- `LicenseUploadFailure` includes `UnsupportedContentType`, `TooLarge`, `InvalidLicense`.
- `ILicenseCandidateValidator.IsValidAsync(ReadOnlyMemory<byte>, CancellationToken)` validates the complete candidate without mutation.
- `ILicenseStore.ReplaceAtomicallyAsync(ReadOnlyMemory<byte>, CancellationToken)` is called exactly once only after validation succeeds.
- Accepted media type is JSON, optionally with a charset parameter. The maximum is enforced from the declared length before reading and again while reading.

## Status projection

- `GatewayStatusPresenter.Create(GatewayInternalSnapshot)` returns a JSON-serializable public DTO.
- `GatewayInternalSnapshot` carries state/customer/expiry/grace/machine code plus internal evidence required by the service.
- The public DTO must not contain raw MachineGuid, BIOS UUID, board serial, issuer/device signatures, attestation signature or the complete license document.
- `GatewayLicenseState` includes `Valid` and serializes to a stable non-secret state value.

## Agent attestation

- `AgentAttestation` is an immutable record with protocol version, purpose, audience, nonce, caller, license digest, machine code, device public key, issue time, expiry and 64-byte signature.
- `byte[] AgentAttestation.GetSigningPayload()` returns deterministic domain-separated canonical UTF-8 bytes and excludes only the signature field.
- `AttestationExpectation` is an immutable record for all binding fields except time/signature.
- `AgentAttestationVerifier.Verify(AgentAttestation, AttestationExpectation, byte[] devicePublicKey, IAttestationReplayStore, DateTimeOffset now)` returns `AttestationVerificationResult`.
- `AttestationVerificationResult` exposes `IsValid` and `AttestationFailure Failure`.
- `AttestationFailure` includes `BindingMismatch`, `Expired`, `NotYetValid`, `Replay`, `InvalidSignature`.
- `IAttestationReplayStore.TryConsume(string nonce, DateTimeOffset expiresAt) : bool` consumes a nonce exactly once.
- Verification must reject the wrong purpose, audience, nonce, caller, license digest, machine code, device public key, issue/expiry time, signature and replay.

All embedded Ed25519 seeds in the test project are published RFC 8032-style test-only vectors. No production issuer or customer private key is accepted by this contract.
