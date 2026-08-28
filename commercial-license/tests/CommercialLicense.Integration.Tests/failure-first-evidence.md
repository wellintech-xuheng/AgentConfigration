# Phase 2 integration failure-first evidence

## Command

```powershell
dotnet test .\tests\CommercialLicense.Integration.Tests\CommercialLicense.Integration.Tests.csproj `
  --disable-build-servers -m:1 -p:UseSharedCompilation=false `
  --logger "console;verbosity=minimal"
```

## Result before production implementation

- Exit code: `1`.
- Core, Gateway, and the existing WindowsAgent projects built.
- The integration test project failed to compile because the authoritative orchestration and
  persistence API did not yet exist.
- First missing symbols reported by the compiler:
  - `IAgentClock`;
  - `ITrustedTimeJournal`;
  - `IInstalledLicenseStore`;
  - `AgentLicenseAuthority`.
- The full frozen contract, including the symbols reached after these first compile blockers, is in
  `REQUIRED-API.md`.
- NuGet emitted `NU1900` because the vulnerability-data endpoint was unavailable. Restore itself
  completed and this warning was not the failure cause.

This is a compile-red baseline by design. No production source was changed by this test task.

## Pending-to-active and replay extension

After the first orchestration API was added, the integration suite was extended with four additional
failure-first requirements:

- one authority instance rejects a second `Attest` using the same nonce;
- a license-write failure after journal initialization leaves a durable candidate-bound `Pending`
  activation, and restart can only resume that identical candidate without a new journal timestamp;
- reinstalling the active license after journal deletion cannot initialize trusted time again;
- purpose, audience, and gateway identity must match fixed authority constants.

The same command with `--no-restore` exited `1`. Core, Gateway, and WindowsAgent built; compilation then
failed because `IAgentActivationStore` and `AgentActivationRecord` did not exist. This is the intended
red baseline for the minimal durable Pending-to-Active coordinator. No production source was changed.
