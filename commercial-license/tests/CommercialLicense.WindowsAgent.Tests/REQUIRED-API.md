# Windows agent test contract

These failure-first tests intentionally compile against the following production API in
`Dify.CommercialLicense.WindowsAgent`. The production project is not created by this test task.

- `ISecretProtector`: `byte[] Protect(byte[])`, `byte[] Unprotect(byte[])`.
- `DpapiLocalMachineProtector : ISecretProtector` using DPAPI `LocalMachine` scope.
- `ProtectedFileStore(string path, ISecretProtector)`: `Save(byte[])`, `LoadRequired()`;
  missing, corrupt, or undecryptable state throws `ProtectedStateException`.
- `IProtectedBlobStore`: `Read(string) -> byte[]?`, `WriteAtomically(string, byte[])`.
- `DualSlotTrustedTimeJournal(IProtectedBlobStore, byte[] privateSeed, byte[] publicKey)`:
  public slot-name constants, `LoadRequired()`, `Initialize(TrustedTimeState)` and `Save(TrustedTimeState)`.
  Explicit first initialization seeds both slots with the same authenticated state before returning. Both valid slots select the
  highest sequence; either slot missing or invalid fails closed with `TrustedTimeJournalException`.
- `IWindowsHardwareSource`: readers for MachineGuid, BIOS UUID, and baseboard serial.
- `WindowsHardwareIdentityProvider(IWindowsHardwareSource).GetMachineIdentity()` delegates all three
  inputs to `CommercialLicense.Core.MachineIdentity.Create`.
- `ILicenseCandidateValidator.Validate(byte[])`, `IAtomicFileStore.WriteAtomically(byte[])`, and
  `LicenseInstaller(IAtomicFileStore, ILicenseCandidateValidator).Install(byte[])`. Validation must
  complete before the only atomic replacement. Failure throws `LicenseInstallException` without a write.
- `IDeviceAttestationSigner`: `PublicKey` and `Sign(byte[])`.
- `AttestationRequest(audience, gatewayIdentity, nonce, licenseDigest)` and
  `AttestationService(machine, signer, replayCache, lifetime).Create(request, now)`.
  `AttestationEnvelope` exposes canonical `PayloadBytes`, domain-separated `SigningInput`, and `Signature`.
  The frozen payload fields are `version`, `purpose`, `audience`, `gateway_identity`, `nonce`,
  `license_digest`, `machine_code`, `device_public_key`, `issued_at`, and `expires_at`.
  Nonce and license digest are each at least/exactly 32 bytes as appropriate. Invalid requests or replay
  throw `AttestationException`.
- `NonceReplayCache(TimeSpan).TryConsume(byte[], DateTimeOffset)`: one use inside TTL; the exact TTL
  boundary is expired and can be consumed as a fresh challenge.

The embedded Ed25519 seed is the published RFC 8032 test vector and is marked test-only. No issuer or
production private key is used.
