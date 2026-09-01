[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$script:Failures = [Collections.Generic.List[string]]::new()
$script:Passes = [Collections.Generic.List[string]]::new()
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$migrationPath = Join-Path $repoRoot 'commercial-license\scripts\Migrate-UnactivatedWindowsAgent.ps1'
$finalizerPath = Join-Path $repoRoot 'commercial-license\scripts\Finalize-UnactivatedWindowsAgentMigration.ps1'
$recoveryPath = Join-Path $repoRoot 'commercial-license\scripts\Recover-UnactivatedWindowsAgentMigration.ps1'
$hostProgramPath = Join-Path $repoRoot 'commercial-license\src\CommercialLicense.WindowsAgent.Host\Program.cs'

function Assert-True([bool]$Condition, [string]$Message) {
    if ($Condition) { $script:Passes.Add($Message) }
    else { $script:Failures.Add($Message) }
}

function Assert-Matches([string]$Text, [string]$Pattern, [string]$Message) {
    Assert-True -Condition ($Text -match $Pattern) -Message $Message
}

function Assert-NotMatches([string]$Text, [string]$Pattern, [string]$Message) {
    Assert-True -Condition ($Text -notmatch $Pattern) -Message $Message
}

function Assert-OccursBefore([string]$Text, [string]$EarlierPattern, [string]$LaterPattern, [string]$Message) {
    $earlier = [regex]::Match($Text, $EarlierPattern)
    $later = [regex]::Match($Text, $LaterPattern)
    Assert-True -Condition ($earlier.Success -and $later.Success -and $earlier.Index -lt $later.Index) -Message $Message
}

function Read-PowerShell([string]$Path, [string]$Label) {
    Assert-True -Condition (Test-Path -LiteralPath $Path -PathType Leaf) -Message "$Label exists"
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $text = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    Assert-True -Condition (@($errors).Count -eq 0) -Message "$Label parses as PowerShell"
    return $text
}

$hostProgram = [IO.File]::ReadAllText($hostProgramPath, [Text.UTF8Encoding]::new($false, $true))
Assert-Matches -Text $hostProgram -Pattern 'migration-status' -Message 'Agent exposes a read-only migration status command'
Assert-Matches -Text $hostProgram -Pattern 'activation_history_phase' -Message 'Migration status reports the protected activation-history phase'
Assert-Matches -Text $hostProgram -Pattern 'trusted_time_present' -Message 'Migration status reports trusted-time presence'
Assert-Matches -Text $hostProgram -Pattern 'File\.Exists\(trustedTimeRoot\)\s*\|\|\s*Directory\.Exists\(trustedTimeRoot\)' -Message 'Any trusted-time placeholder path blocks migration'
Assert-Matches -Text $hostProgram -Pattern 'license_present\s*=\s*PathExists' -Message 'A license file or same-name directory blocks migration'
Assert-Matches -Text $hostProgram -Pattern 'activation_present\s*=\s*PathExists' -Message 'An activation file or same-name directory blocks migration'

$migration = Read-PowerShell -Path $migrationPath -Label 'Unactivated migration script'
$finalizer = Read-PowerShell -Path $finalizerPath -Label 'Unactivated migration finalizer'
$recovery = Read-PowerShell -Path $recoveryPath -Label 'Unactivated migration recovery script'

if ($null -ne $migration) {
    Assert-Matches -Text $migration -Pattern 'PowerShell 7\.4 or later' -Message 'Migration requires PowerShell 7.4 or later'
    Assert-Matches -Text $migration -Pattern 'WindowsBuiltInRole.*Administrator' -Message 'Migration requires administrator privileges'
    Assert-Matches -Text $migration -Pattern '9373388DABA658B324E6661B6B6871814076E3367F5BD0E3E2036C419436F190' -Message 'Migration accepts only the reviewed legacy Agent hash'
    Assert-Matches -Text $migration -Pattern 'Copy-ValidatedWindowsAgentPayload' -Message 'Migration consumes the strict release payload validator'
    Assert-Matches -Text $migration -Pattern 'migration-status' -Message 'Migration proves the protected state is never activated'
    Assert-Matches -Text $migration -Pattern "activation_history_phase[^\r\n]*provisioned" -Message 'Migration requires the provisioned never-activated phase'
    Assert-Matches -Text $migration -Pattern 'Global\\DifyCommercialLicenseMaintenance' -Message 'Migration shares the global maintenance mutex'
    Assert-Matches -Text $migration -Pattern '\[string\]\$ComposeProject\s*=\s*''dify-commercial''' -Message 'Migration receives the Compose project explicitly'
    Assert-Matches -Text $migration -Pattern 'compose_project\s*=\s*\$ComposeProject' -Message 'Migration persists the Compose project in the transaction'
    Assert-Matches -Text $migration -Pattern 'target_secrets_root_preexisting\s*=\s*\$targetSecretsRootPreexisting' -Message 'Migration records whether the release already contained the target secret directory'
    Assert-Matches -Text $migration -Pattern 'New-Item[^\r\n]*\$targetSecretsRoot' -Message 'Migration safely creates the exact missing release secret directory'
    Assert-Matches -Text $migration -Pattern '(?s)(?:if|elseif).*?target_secrets_root_preexisting.*?Get-ChildItem\s+-LiteralPath\s+\$targetSecretsRoot.*?Remove-Item\s+-LiteralPath\s+\$targetSecretsRoot' -Message 'Rollback removes only an empty exact target directory created by the transaction'
    foreach ($terminalField in @('committed_at', 'gateway_container_id', 'gateway_image_id', 'rolled_back_at', 'aborted_at')) {
        Assert-Matches -Text $migration -Pattern ($terminalField + '\s*=\s*\$null') -Message "Migration predeclares terminal manifest field $terminalField"
    }
    Assert-Matches -Text $migration -Pattern 'commit_recorded_at\s*=\s*\$null' -Message 'Migration predeclares the restart-recoverable commit boundary timestamp'
    Assert-Matches -Text $migration -Pattern 'original_service_start_value\s*=\s*\$originalServiceStartValue' -Message 'Migration records the exact Windows service startup value'
    Assert-Matches -Text $migration -Pattern '\$originalServiceStartValue\s+-notin\s*@\(2,\s*3\)' -Message 'Migration rejects a running service configured as disabled'
    Assert-Matches -Text $migration -Pattern 'secret_reader_sid\s*=\s*\$secretReaderSid' -Message 'Migration records the exact secret reader SID'
    Assert-Matches -Text $migration -Pattern 'migration_firewall_rule_name\s*=\s*\$migrationFirewallRuleName' -Message 'Migration records a unique persistent upload gate name'
    Assert-Matches -Text $migration -Pattern 'agent-ca\.cer' -Message 'Migration handles the Gateway CA file'
    Assert-Matches -Text $migration -Pattern 'gateway-client\.pfx' -Message 'Migration handles the Gateway client PFX'
    Assert-Matches -Text $migration -Pattern 'gateway-client-password' -Message 'Migration handles the Gateway client password'
    Assert-Matches -Text $migration -Pattern 'CustomRootTrust' -Message 'Migration validates the certificate chain against the copied CA'
    Assert-Matches -Text $migration -Pattern '1\.3\.6\.1\.5\.5\.7\.3\.2' -Message 'Migration validates the Gateway client-auth EKU'
    Assert-Matches -Text $migration -Pattern 'COMMERCIAL_LICENSE_GATEWAY_CA_CERT' -Message 'Migration transaction updates the service CA path'
    Assert-Matches -Text $migration -Pattern '\[IO\.File\]::Replace' -Message 'Migration atomically replaces the Agent executable'
    Assert-Matches -Text $migration -Pattern 'Wait-AgentListener' -Message 'Migration proves listener ownership after replacement'
    Assert-Matches -Text $migration -Pattern "phase\s*=\s*'AwaitingGatewayProof'" -Message 'Migration does not commit before live Gateway proof'
    Assert-Matches -Text $migration -Pattern "phase\s*=\s*'RolledBack'" -Message 'Migration persists successful rollback'
    Assert-Matches -Text $migration -Pattern "phase\s*=\s*'RecoveryRequired'" -Message 'Migration fails closed when rollback cannot be completed'
    Assert-NotMatches -Text $migration -Pattern '(?im)^\s*&[^\r\n]*\sprovision\s*$' -Message 'Migration never provisions a replacement identity'
    Assert-NotMatches -Text $migration -Pattern 'docker\s+(?:image\s+save|tag)' -Message 'Migration does not require an old Gateway image'
    Assert-NotMatches -Text $migration -Pattern 'Remove-Item\s+[^\r\n]*(?:\*|\?)' -Message 'Migration never deletes wildcard-selected paths'
    Assert-OccursBefore -Text $migration -EarlierPattern 'Copy-ValidatedWindowsAgentPayload' -LaterPattern 'Stop-Service' -Message 'Payload validation happens before service mutation'
    Assert-OccursBefore -Text $migration -EarlierPattern 'WaitOne\(0\)' -LaterPattern 'Stop-Service' -Message 'Maintenance lock is acquired before service quiescence'
    Assert-OccursBefore -Text $migration -EarlierPattern 'Stop-Service' -LaterPattern 'offlineMigrationStatus\s*=.*migration-status' -Message 'Never-activated proof is repeated while the service is stopped'
    Assert-OccursBefore -Text $migration -EarlierPattern 'offlineMigrationStatus\s*=.*migration-status' -LaterPattern '\$componentMutationStarted\s*=\s*\$true' -Message 'Offline state proof completes before component mutation'
    Assert-Matches -Text $migration -Pattern 'StringComparer\]::OrdinalIgnoreCase' -Message 'Service environment names are handled case-insensitively'
    Assert-Matches -Text $migration -Pattern 'StringComparison\]::OrdinalIgnoreCase' -Message 'Gateway CA environment replacement is case-insensitive'
    Assert-Matches -Text $migration -Pattern 'rollbackCandidate[^\r\n]*SHA-256|rollback candidate failed SHA-256' -Message 'Inline rollback authenticates its copied candidate before replacement'
    Assert-Matches -Text $migration -Pattern 'Get-MigrationGatewayContainerIds' -Message 'Migration probes existing Gateways by Compose labels'
    Assert-Matches -Text $migration -Pattern 'must not already contain a commercial license Gateway' -Message 'Migration refuses a pre-existing Gateway for the transaction project'
    Assert-Matches -Text $migration -Pattern 'Set-PrivateFileAcl' -Message 'Migration assigns explicit ACLs to each copied Gateway secret'
}

if ($null -ne $finalizer) {
    Assert-Matches -Text $finalizer -Pattern 'AwaitingGatewayProof' -Message 'Finalizer accepts only an awaiting-proof transaction'
    Assert-Matches -Text $finalizer -Pattern 'com\.docker\.compose\.project' -Message 'Finalizer verifies the Compose project label'
    Assert-Matches -Text $finalizer -Pattern 'com\.docker\.compose\.service' -Message 'Finalizer verifies the Gateway service label'
    Assert-Matches -Text $finalizer -Pattern 'manifest\.compose_project' -Message 'Finalizer binds proof to the transaction Compose project'
    Assert-Matches -Text $finalizer -Pattern '\.Type\s*-cne\s*''bind''' -Message 'Finalizer requires bind mounts'
    Assert-Matches -Text $finalizer -Pattern '\.RW\s*-ne\s*\$false' -Message 'Finalizer requires read-only secret mounts'
    Assert-Matches -Text $finalizer -Pattern 'Assert-PrivateSecretFileAcl' -Message 'Finalizer validates each migrated secret file ACL'
    Assert-Matches -Text $finalizer -Pattern 'ReaderSid' -Message 'Finalizer validates ACLs against the migration reader SID rather than the current operator'
    Assert-OccursBefore -Text $finalizer -EarlierPattern 'Set-ServiceStartValue\s+-ServiceName\s+\$serviceName\s+-Value\s+4' -LaterPattern 'Stop-Service' -Message 'Finalizer durably disables automatic service startup before stopping Agent'
    Assert-OccursBefore -Text $finalizer -EarlierPattern 'Enable-MigrationFirewallGate' -LaterPattern 'Set-ServiceStartValue\s+-ServiceName\s+\$serviceName\s+-Value\s+4' -Message 'Finalizer persistently blocks Agent uploads before changing service startup'
    Assert-Matches -Text $finalizer -Pattern '(?s)firewallReachabilityProbe.*?Enable-MigrationFirewallGate.*?firewallBlockProbe.*?Set-ServiceStartValue\s+-ServiceName\s+\$serviceName\s+-Value\s+4' -Message 'Finalizer proves reachable-then-blocked API-to-Agent traffic before service mutation'
    Assert-OccursBefore -Text $finalizer -EarlierPattern 'firewallBlockProbe' -LaterPattern 'Set-ServiceStartValue\s+-ServiceName\s+\$serviceName\s+-Value\s+4' -Message 'Finalizer proves the firewall gate from the API container before service mutation'
    Assert-Matches -Text $finalizer -Pattern 'socket\.create_connection' -Message 'Firewall gate proof tests the real Docker-to-Agent TCP path'
    Assert-Matches -Text $finalizer -Pattern 'Disable-MigrationFirewallGate' -Message 'Finalizer removes the persistent upload gate only on forward completion'
    Assert-OccursBefore -Text $finalizer -EarlierPattern 'Stop-Service' -LaterPattern 'finalMigrationStatus\s*=[\s\S]*?migration-status' -Message 'Finalizer repeats state proof while Agent uploads are quiesced'
    Assert-Matches -Text $finalizer -Pattern "(?s)finalMigrationStatus\s*=.*?migration-status.*?phase\s*=\s*'CommitRecorded'" -Message 'Finalizer records the irreversible commit only after quiesced state proof'
    foreach ($secretName in @('agent-ca.cer', 'gateway-client.pfx', 'gateway-client-password')) {
        Assert-Matches -Text $finalizer -Pattern ([regex]::Escape($secretName)) -Message "Finalizer verifies the $secretName bind mount"
    }
    Assert-Matches -Text $finalizer -Pattern '/license/machine' -Message 'Finalizer verifies live machine identity through the Gateway'
    Assert-Matches -Text $finalizer -Pattern '/license/status' -Message 'Finalizer proves the deployment remains unlicensed and locked'
    Assert-Matches -Text $finalizer -Pattern '/internal/authorize' -Message 'Finalizer proves internal authorization remains denied'
    Assert-Matches -Text $finalizer -Pattern "phase\s*=\s*'Committed'" -Message 'Finalizer commits only after live proof'
    Assert-Matches -Text $finalizer -Pattern "phase\s*=\s*'CommitRecorded'" -Message 'Finalizer persists an irreversible but restart-recoverable commit boundary'
    Assert-Matches -Text $finalizer -Pattern "(?s)phase\s*=\s*'CommitRecorded'.*?Write-MigrationManifest.*?Start-Service.*?Wait-AgentListener.*?phase\s*=\s*'Committed'" -Message 'Finalizer records the commit boundary before restart and marks success only after listener proof'
    Assert-Matches -Text $finalizer -Pattern 'commitRecordedDurable' -Message 'Finalizer tracks durable commit state separately from the in-memory manifest'
    Assert-Matches -Text $finalizer -Pattern "Get-Content[^\r\n]*ConvertFrom-Json[\s\S]*?phase\s*-cne\s*'CommitRecorded'" -Message 'Finalizer reads back and verifies the durable commit boundary before allowing restart'
    Assert-Matches -Text $finalizer -Pattern "phase[^\r\n]*-notin\s*@\('AwaitingGatewayProof',\s*'CommitRecorded',\s*'CommitRepairRequired'\)" -Message 'Finalizer can resume a recorded commit after interruption'
}

if ($null -ne $recovery) {
    Assert-Matches -Text $recovery -Pattern 'Global\\DifyCommercialLicenseMaintenance' -Message 'Recovery shares the global maintenance mutex'
    Assert-Matches -Text $recovery -Pattern 'previous_agent_sha256' -Message 'Recovery authenticates the previous Agent backup'
    Assert-Matches -Text $recovery -Pattern 'original_service_environment' -Message 'Recovery restores the exact original service environment'
    Assert-Matches -Text $recovery -Pattern 'baseline_machine_code' -Message 'Recovery verifies the original machine code'
    Assert-Matches -Text $recovery -Pattern 'baseline_device_public_key' -Message 'Recovery verifies the original device public key'
    Assert-Matches -Text $recovery -Pattern 'manifest\.compose_project' -Message 'Recovery uses the transaction Compose project'
    Assert-Matches -Text $recovery -Pattern 'docker\s+ps\s+-aq[\s\S]*?--filter' -Message 'Recovery discovers the Gateway by immutable Compose labels'
    Assert-Matches -Text $recovery -Pattern 'docker\s+rm\s+-f' -Message 'Recovery removes the exact inspected Gateway container'
    Assert-Matches -Text $recovery -Pattern 'Migration target changed after the maintenance lock' -Message 'Recovery rechecks secret hashes after taking the maintenance lock'
    Assert-Matches -Text $recovery -Pattern "(?s)phase\s*-in\s*@\('CommitRecorded',\s*'CommitRepairRequired'\).*?Start-Service.*?Wait-AgentListener.*?phase\s*=\s*'Committed'" -Message 'Recovery routes a recorded commit to forward repair and completes it only after listener proof'
    Assert-Matches -Text $recovery -Pattern '\$forwardRepairMode\s*=' -Message 'Recovery freezes the forward-only decision before mutating the in-memory phase'
    Assert-Matches -Text $recovery -Pattern 'if\s*\(\$forwardRepairMode\)' -Message 'Recovery failure handling cannot fall back to rollback after the commit boundary'
    Assert-Matches -Text $recovery -Pattern 'original_service_start_value' -Message 'Recovery restores the exact service startup value'
    Assert-Matches -Text $recovery -Pattern 'migration_firewall_rule_name' -Message 'Recovery owns the exact persistent upload gate from the transaction'
    Assert-Matches -Text $recovery -Pattern 'rollbackCandidate[^\r\n]*SHA-256|rollback candidate failed SHA-256' -Message 'Recovery authenticates its copied rollback candidate'
    Assert-Matches -Text $recovery -Pattern "phase\s*=\s*'RolledBack'" -Message 'Recovery persists successful rollback'
    Assert-Matches -Text $recovery -Pattern "phase\s*=\s*'RecoveryRequired'" -Message 'Recovery retains a nonterminal state after failed rollback'
    Assert-NotMatches -Text $recovery -Pattern '(?i)license\.json|activation\.dpapi|device-seed\.dpapi|trusted-time' -Message 'Recovery never addresses protected identity or license files directly'
}

$roundTrip = [ordered]@{
    committed_at = $null; gateway_container_id = $null; gateway_image_id = $null
    rolled_back_at = $null; aborted_at = $null
} | ConvertTo-Json | ConvertFrom-Json
try {
    $roundTrip.committed_at = 'now'; $roundTrip.gateway_container_id = 'cid'
    $roundTrip.gateway_image_id = 'iid'; $roundTrip.rolled_back_at = 'later'; $roundTrip.aborted_at = 'never'
    Assert-True -Condition $true -Message 'Serialized transaction supports all terminal property assignments'
}
catch { Assert-True -Condition $false -Message 'Serialized transaction supports all terminal property assignments' }

foreach ($message in $script:Passes) { Write-Host "[PASS] $message" }
foreach ($message in $script:Failures) { Write-Host "[FAIL] $message" }
Write-Host "Windows unactivated migration contract: $($script:Passes.Count) passed, $($script:Failures.Count) failed."
if ($script:Failures.Count -gt 0) { exit 1 }
exit 0
