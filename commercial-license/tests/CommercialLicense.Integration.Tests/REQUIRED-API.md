# Phase 2 integration test contract

These failure-first tests freeze the smallest cross-component API needed to close Phase 2. The
Windows agent remains the authority; callers cannot inject license-derived authorization bindings.

## Windows agent authority

- `IInstalledLicenseStore.Read() -> byte[]?` and `ReplaceAtomically(byte[])`.
- `PersistentInstalledLicenseStore(string path)` implements that interface using same-directory
  temporary write, flush, and atomic replace/rename. A failed validation must never invoke replace.
- `ITrustedTimeJournal.LoadRequired()`, `Initialize(TrustedTimeState)`, and `Save(TrustedTimeState)`.
- `IAgentClock.UtcNow`.
- `IAgentActivationStore` persists `AgentActivationRecord(phase, candidateDigest)` through atomic
  `WritePendingAtomically` and `MarkActiveAtomically` transitions. `AgentActivationPhase` contains
  `Pending` and `Active`.
- `AgentLicenseAuthority(store, activationStore, journal, machine, deviceSigner, embeddedIssuerKeys, clock,
  attestationLifetime)` with:
  - `Install(byte[])`: strict parse, issuer verification, product/purpose/audience verification,
    machine-code and device-public-key binding, and time policy validation all happen before mutation;
  - first valid installation initializes trusted time and atomically persists the license as one
    successful install transaction;
  - before journal initialization it persists a `Pending` record bound to the exact candidate digest;
    after the license write it transitions that record to `Active`;
  - if journal initialization succeeds but the license write fails, restart reports
    `AgentLockReason.ActivationPending`. Only the byte-identical pending candidate may resume, using the
    original trusted-time state without calling `Initialize` again;
  - invalid installation changes neither journal nor installed license;
  - `GetSnapshot()` reparses the installed bytes and derives SHA-256 digest, machine code, device key,
    license expiry/state and trusted time internally;
  - an installed license with missing/invalid journal throws `AgentLockedException` with
    `AgentLockReason.TrustedTimeMissingOrInvalid`; it must never silently reinitialize state;
  - reinstalling the same active license after journal deletion remains locked and cannot initialize
    a new journal;
  - `Attest(AgentChallengeRequest)` uses the same internally derived snapshot.
- `AgentLicenseSnapshot` exposes `LicenseDigest` bytes, `MachineCode`, `DevicePublicKey` bytes,
  `LicenseExpiresAt`, `TrustedTime`, and `LicenseState`.

## HTTP protocol

- `MapCommercialLicenseAgent(AgentLicenseAuthority)` maps the authenticated Agent challenge endpoint.
- `HttpAgentAttestationClient(HttpClient)` implements Gateway `IAgentAttestationClient`.
- The challenge-controlled fields are only protocol version, purpose, audience, nonce and gateway
  identity. Even while the legacy Gateway `AttestationChallenge` record still carries digest, machine
  and device fields, the Agent endpoint must ignore those three caller values and derive them from the
  installed license, local hardware and DPAPI-backed device key.
- `AgentLicenseAuthority` owns one nonce replay cache for its whole lifetime. It must not create a new
  cache for each `Attest` invocation; the second use of the same nonce is rejected.
- Attestation purpose, audience, and gateway identity are fixed public constants on
  `AgentLicenseAuthority`. A request differing from any one of those constants is rejected.
- The returned JSON must map byte-for-byte to Gateway `AgentAttestation.GetSigningPayload()`, including
  protocol version, purpose, audience, nonce, caller/gateway identity, derived license digest, derived
  machine code, derived device public key, issued time and expiry.

The test project uses only published RFC 8032 test vectors. It contains no production issuer key.
