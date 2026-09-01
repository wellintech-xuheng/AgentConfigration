# Phase 3 Compose static acceptance

Run from the repository root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\commercial-license\tests\compose\Test-Phase3StaticAcceptance.ps1
```

The script validates both `docker-compose-template.yaml` and the generated `docker-compose.yaml`. It has no third-party module dependency and fails with an aggregated list instead of stopping at the first missing boundary.

The current test is intentionally failure-first. It must remain red until Phase 3 provides local commercial images, an internal Gateway, a single nginx host entry, exact recovery routes, nginx authorization subrequests and the server-owned `COMMERCIAL_LICENSE_ENABLED` configuration.

Run the Windows Agent release-payload contract from the repository root with:

```powershell
pwsh -NoProfile -File .\commercial-license\tests\compose\Test-WindowsAgentReleasePayloadContract.ps1
```

This contract builds the precompiled Agent into a temporary release root without administrator rights. It verifies the strict payload manifest, requires the customer installer to validate the payload before persistent mutation, and proves that release construction leaves all three source `packages.lock.json` files byte-for-byte unchanged.

Run the complete online-release contract with:

```powershell
pwsh -NoProfile -File .\commercial-license\tests\compose\Test-OnlineReleaseContract.ps1
```

It performs a real release build in a temporary directory, validates the complete source inventory and precompiled Agent payload, verifies every manifest size and SHA-256, opens the generated ZIP, and checks the sidecar checksum. The contract uses `-AllowDirty` only because it validates the current development worktree; customer release builds reject dirty worktrees by default.
