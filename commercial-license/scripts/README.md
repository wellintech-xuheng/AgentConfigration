# Windows Agent deployment scripts

All scripts require PowerShell 7.4 or later. Run them with `pwsh`; Windows PowerShell 5.1 is deliberately rejected
before any deployment mutation.

Run `Prepare-CommercialDeployment.ps1` once from the repository root to create Git-ignored Docker configuration with
fresh database, Redis, Sandbox and plugin internal secrets. It refuses to overwrite existing configuration.

Run `Test-ReleaseSafety.ps1` before each commit/tag. It rejects runtime state, Docker volumes, private certificate/key
containers, local `.env` files and credential-like DSL values from the release file set.

Release maintainers create the customer package only from a reviewed, clean worktree:

- Git must be installed and the source must be a real Git worktree;
- PowerShell 7.4 or later must run the build;
- the release machine must have the .NET 8 SDK and access to the configured NuGet/build sources;
- `OutputRoot` must be outside the source repository.

```powershell
pwsh -File .\commercial-license\scripts\Build-OnlineRelease.ps1 `
  -OutputRoot D:\AgentConfiguration-Releases `
  -ReleaseName dify-commercial-online-<version>
```

The command runs release safety first, exports an immutable `git archive HEAD` into an isolated staging directory,
builds the self-contained `win-x64` Agent from that frozen snapshot, writes `release-manifest.json`, and emits a complete
ZIP plus `.zip.sha256`. A dirty worktree is rejected by default. `-AllowDirty` copies reviewed working-tree files only for
development contract testing and must not be used for a customer release. Publish a customer ZIP only for a commit whose
`commercial-release-validation` workflow is fully green. GitHub clone/Source code archives do not contain the generated
Agent payload; upload the ZIP and checksum produced by this command to GitHub Releases.

Customer machines do not need the .NET SDK or .NET Runtime. They must install only from the generated release ZIP after
verifying its `.zip.sha256`; the Agent payload size and hash are recorded in `payload/windows-agent/manifest.json`.

Run `Install-WindowsAgent.ps1` once from an elevated PowerShell 7 (`pwsh`) window on the licensed Docker Desktop host.
The installer deliberately refuses to overwrite an existing service or state directory: reprovisioning rotates the device
key and invalidates every existing license.

For the specifically reviewed legacy Agent build whose service was installed but never activated and whose old Compose
project has no containers, use `Migrate-UnactivatedWindowsAgent.ps1` from the new release directory instead of rerunning
the installer. It accepts only the embedded legacy executable SHA-256 allowlist, uses the candidate Agent's read-only
`migration-status` command to prove the protected lifecycle is still `provisioned`, copies and cryptographically validates
the three Gateway mTLS files, atomically replaces the Agent, changes only the service Gateway-CA path, and ends at
`AwaitingGatewayProof`. After preparing and starting the new Compose deployment, run
`Finalize-UnactivatedWindowsAgentMigration.ps1 -PublicBaseUri <loopback-origin>` to verify listener ownership, exact
Compose mounts, live mTLS identity, HTTP 423 locked status and internal HTTP 403 denial. It records `CommitRecorded`
while uploads are quiesced, then records `Committed` only after the Agent listener is restored. Before that commit boundary,
`Recover-UnactivatedWindowsAgentMigration.ps1` restores the authenticated previous Agent, original service environment
and pre-migration no-Gateway state. At or after `CommitRecorded`, the same command performs only idempotent forward repair
of the new Agent listener and never rolls the committed migration backward. None of these tools deletes the legacy repository.

The installer:

- validates the manifest, size and SHA-256 of the precompiled self-contained `win-x64` Agent before persistent changes;
- provisions the DPAPI-protected device key and activation-history marker;
- creates a per-machine, non-exportable local CA and separate Agent-server/Gateway-client certificates;
- stores Agent secrets below `%ProgramData%` with inherited ACLs removed;
- copies only the Gateway client certificate, its random password and the public CA certificate to the Git-ignored Docker secrets directory;
- installs the Agent as an automatic LocalSystem Windows service;
- adds a program/port firewall rule restricted to detected Docker Desktop or WSL virtual networks;
- verifies the Windows service is running and owns a TCP listener on port 19443.

Run `Get-MachineCode.ps1` from the same elevated PowerShell 7 (`pwsh`) window used for installation. The provisioned
device identity is intentionally readable only by LocalSystem and local Administrators, so the tool fails early with an
explicit elevation error in a normal terminal. It prints a strict JSON license request containing the request version,
product identifier, existing machine code and device public key. Pass `-OutputPath .\license-request.json` to save the
same UTF-8 JSON for transfer to the offline issuer. It never rotates the machine identity.

The local mTLS certificates have a ten-year transport lifetime; this is independent of the commercial license term.
Before they expire, run `Renew-WindowsAgentMtls.ps1` from an elevated PowerShell 7 (`pwsh`) window. The tool stages and validates
a new CA/server/client set, backs up the existing files, restarts only the Windows Agent and license Gateway, and proves
the renewed Agent-Gateway path through `/license/machine`. It never provisions or changes the device key, machine code,
activation history, trusted-time journal, installed license, database, or Docker data volumes. Use `-ComposeProject`
and `-LicenseMachineUri` when the deployment uses non-default values.

`Upgrade-WindowsAgent.ps1` and `Finalize-WindowsAgentUpgrade.ps1` form the supported two-phase path for an already
activated installation. The component phase validates the actual SCM executable/environment binding, takes hashed Agent
and offline Gateway-image backups, persists phase transitions, atomically replaces the Agent from the install volume,
and proves baseline/candidate/rollback listener, health, identity and license state. It ends at `AwaitingLicense`
without claiming final success. The component transaction records the exact candidate Agent and Gateway image IDs.
The finalizer accepts only a loopback `PublicBaseUri` and does not use it as commit evidence: it verifies the SCM
binding, candidate Agent hash, Compose project/service labels and candidate Gateway image ID, then performs license
upload, status validation and the 204 empty authorization proof from the verified local `api` container to that Gateway
service before recording `Committed`. Install, mTLS renewal, component upgrade and finalization share one machine-wide
maintenance mutex.

Before an upgrade, verify the new generated release ZIP and merge its contents into the original deployment directory
without deleting or replacing that directory. Preserve `docker/.env`, `docker/envs/commercial-license.env`,
`docker/volumes`, the Docker mTLS files and `%ProgramData%\DifyCommercialLicense`; then run the upgrade from that original
directory so it consumes the new `payload/windows-agent` together with the existing deployment configuration and data.

If Windows, Docker Desktop or the host loses power after a component mutation phase was persisted, run
`Recover-WindowsAgentUpgrade.ps1` with the printed transaction directory and the same public base URI. Recovery accepts
only `Prepared`, `AgentReplacing`, `AgentReplaced`, `GatewayReplacing`, `GatewayReplaced` or a retryable
`RecoveryInProgress`. Before changing either component it
requires the protected installed-license SHA-256 to equal the baseline hash recorded before the upgrade, verifies the
current Agent is exactly the previous or candidate binary, and validates both rollback artifacts. It then restores the
previous Agent and exact previous Gateway image and proves listener ownership, Gateway health, unchanged identity,
baseline license state and API-network authorization. If license state is missing, unreadable or changed, or the
replacement license is already observable as valid, grace or expired, recovery records `ForwardRepairRequired` and
does not roll components back. Each attempt is durably recorded before runtime mutation, so another interruption can
be retried from the same transaction. A missing or unhealthy interrupted Gateway does not block recovery: the tool can
rebuild it from the authenticated offline image archive after proving the baseline license hash and local Agent identity.
The recovery tool never writes the protected license file.
