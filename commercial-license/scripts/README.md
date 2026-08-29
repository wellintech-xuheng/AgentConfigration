# Windows Agent deployment scripts

All scripts require PowerShell 7.4 or later. Run them with `pwsh`; Windows PowerShell 5.1 is deliberately rejected
before any deployment mutation.

Run `Prepare-CommercialDeployment.ps1` once from the repository root to create Git-ignored Docker configuration with
fresh database, Redis, Sandbox and plugin internal secrets. It refuses to overwrite existing configuration.

Run `Test-ReleaseSafety.ps1` before each commit/tag. It rejects runtime state, Docker volumes, private certificate/key
containers, local `.env` files and credential-like DSL values from the release file set.

Run `Install-WindowsAgent.ps1` once from an elevated PowerShell 7 (`pwsh`) window on the licensed Docker Desktop host.
The installer deliberately refuses to overwrite an existing service or state directory: reprovisioning rotates the device
key and invalidates every existing license.

The installer:

- publishes a self-contained `win-x64` Agent using locked NuGet dependencies;
- provisions the DPAPI-protected device key and activation-history marker;
- creates a per-machine, non-exportable local CA and separate Agent-server/Gateway-client certificates;
- stores Agent secrets below `%ProgramData%` with inherited ACLs removed;
- copies only the Gateway client certificate, its random password and the public CA certificate to the Git-ignored Docker secrets directory;
- installs the Agent as an automatic LocalSystem Windows service;
- adds a program/port firewall rule restricted to detected Docker Desktop or WSL virtual networks;
- verifies the Windows service is running and owns a TCP listener on port 19443.

`Get-MachineCode.ps1` prints a strict JSON license request containing the existing machine code and device public key.
Pass `-OutputPath .\license-request.json` to save the same UTF-8 JSON for transfer to the offline issuer. It never
rotates the machine identity.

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
