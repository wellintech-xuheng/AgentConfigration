[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$script:Failures = [Collections.Generic.List[string]]::new()
$script:Passes = [Collections.Generic.List[string]]::new()
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$upgradePath = Join-Path $repoRoot 'commercial-license\scripts\Upgrade-WindowsAgent.ps1'
$finalizePath = Join-Path $repoRoot 'commercial-license\scripts\Finalize-WindowsAgentUpgrade.ps1'
$recoverPath = Join-Path $repoRoot 'commercial-license\scripts\Recover-WindowsAgentUpgrade.ps1'

function Assert-True([bool]$Condition, [string]$Message) {
    if ($Condition) {
        $script:Passes.Add($Message)
    }
    else {
        $script:Failures.Add($Message)
    }
}

function Assert-Matches([string]$Text, [string]$Pattern, [string]$Message) {
    Assert-True -Condition ($Text -match $Pattern) -Message $Message
}

function Assert-NotMatches([string]$Text, [string]$Pattern, [string]$Message) {
    Assert-True -Condition ($Text -notmatch $Pattern) -Message $Message
}

function Assert-OccursBefore(
    [string]$Text,
    [string]$EarlierPattern,
    [string]$LaterPattern,
    [string]$Message
) {
    $earlier = [regex]::Match($Text, $EarlierPattern)
    $later = [regex]::Match($Text, $LaterPattern)
    Assert-True -Condition ($earlier.Success -and $later.Success -and $earlier.Index -lt $later.Index) -Message $Message
}

function Read-Script([string]$Path, [string]$Label) {
    Assert-True -Condition (Test-Path -LiteralPath $Path -PathType Leaf) -Message "$Label exists"
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }

    $source = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    try {
        [void][scriptblock]::Create($source)
        $script:Passes.Add("$Label parses as PowerShell")
    }
    catch {
        $script:Failures.Add("$Label parses as PowerShell ($($_.Exception.Message))")
    }
    return $source
}

$upgrade = Read-Script -Path $upgradePath -Label 'Upgrade script'
$finalizer = Read-Script -Path $finalizePath -Label 'Finalize script'
$recovery = Read-Script -Path $recoverPath -Label 'Recovery script'

if ($null -ne $upgrade) {
    foreach ($phase in @('Prepared', 'AgentReplacing', 'AgentReplaced', 'GatewayReplacing', 'GatewayReplaced', 'AwaitingLicense')) {
        Assert-Matches -Text $upgrade -Pattern ("phase\s*=\s*'" + [regex]::Escape($phase) + "'") -Message "Upgrade persists the $phase phase"
    }
    Assert-Matches -Text $upgrade -Pattern 'Write-UpgradeManifest' -Message 'Upgrade writes a persistent transaction manifest'
    Assert-Matches -Text $upgrade -Pattern 'baseline_license_sha256' -Message 'Upgrade records the exact baseline license hash before mutation'
    Assert-Matches -Text $upgrade -Pattern 'candidate_gateway_image_id' -Message 'Upgrade manifest records the exact candidate Gateway image id'
    Assert-OccursBefore -Text $upgrade -EarlierPattern 'baseline_license_sha256\s*=' -LaterPattern "phase\s*=\s*'Prepared'" -Message 'Upgrade captures the baseline license hash before persisting Prepared'
    Assert-Matches -Text $upgrade -Pattern '(?s)up\s+-d\s+--build\s+--no-deps\s+--force-recreate\s+commercial_license_gateway.*?ps\s+-q\s+commercial_license_gateway.*?docker\s+inspect\s+--format\s+''\{\{\.Image\}\}''.*?candidate_gateway_image_id' -Message 'Upgrade persists the actual rebuilt Gateway container image id'
    Assert-OccursBefore -Text $upgrade -EarlierPattern "phase\s*=\s*'GatewayReplaced'" -LaterPattern "phase\s*=\s*'AwaitingLicense'" -Message 'Upgrade persists GatewayReplaced before AwaitingLicense'
    Assert-Matches -Text $upgrade -Pattern '\$manifest\.phase\s*=\s*''AwaitingLicense''[\s\S]*?Write-UpgradeManifest' -Message 'Upgrade persists AwaitingLicense only after component verification'
}

if ($null -ne $finalizer) {
    Assert-Matches -Text $finalizer -Pattern "phase\s+-notin\s+@\('AwaitingLicense',\s*'ForwardRepairRequired'\)" -Message 'Finalizer accepts only license-forward phases'
    Assert-Matches -Text $finalizer -Pattern "phase\s*=\s*'ForwardRepairRequired'" -Message 'Finalizer persists forward repair after the new license commit point'
    Assert-NotMatches -Text $finalizer -Pattern "phase\s*=\s*'RolledBack'" -Message 'Finalizer never rolls components back after license finalization starts'
    Assert-Matches -Text $finalizer -Pattern 'schema_version[^\r\n]*-ne\s+1' -Message 'Finalizer rejects unsupported transaction manifest schemas'
    Assert-Matches -Text $finalizer -Pattern 'Split-Path\s+-Parent\s+\$transactionRoot' -Message 'Finalizer requires a direct transaction child of the managed backup root'
    Assert-True -Condition (([regex]::Matches($finalizer, 'ReparsePoint').Count) -ge 2) -Message 'Finalizer rejects reparse points at both managed root and transaction directory'
    Assert-Matches -Text $finalizer -Pattern 'Assert-ServiceBinding' -Message 'Finalizer binds the transaction to the exact Windows Agent service configuration'
    Assert-Matches -Text $finalizer -Pattern 'candidate_agent_sha256' -Message 'Finalizer requires the installed candidate Agent hash'
    Assert-Matches -Text $finalizer -Pattern 'candidate_gateway_image_id' -Message 'Finalizer requires the candidate Gateway image id'
    Assert-Matches -Text $finalizer -Pattern 'Get-VerifiedComposeContainer' -Message 'Finalizer resolves locally verified Compose containers'
    Assert-Matches -Text $finalizer -Pattern 'com\.docker\.compose\.project' -Message 'Finalizer verifies the Gateway Compose project label'
    Assert-Matches -Text $finalizer -Pattern 'com\.docker\.compose\.service' -Message 'Finalizer verifies the Gateway Compose service label'
    Assert-Matches -Text $finalizer -Pattern '(?s)docker\s+inspect\s+--format\s+''\{\{\.Image\}\}''.*?candidate_gateway_image_id' -Message 'Finalizer verifies the actual Gateway container image id'
    Assert-OccursBefore -Text $finalizer -EarlierPattern 'candidate_agent_sha256' -LaterPattern "-Path\s+'/license/upload'" -Message 'Finalizer proves the candidate Agent before license upload'
    Assert-OccursBefore -Text $finalizer -EarlierPattern 'candidate_gateway_image_id' -LaterPattern "-Path\s+'/license/upload'" -Message 'Finalizer proves the candidate Gateway before license upload'
    Assert-Matches -Text $finalizer -Pattern 'http://commercial_license_gateway:8080\$Path' -Message 'Finalizer builds evidence requests only against the local Compose Gateway DNS name'
    foreach ($localRoute in @('/license/status', '/license/upload', '/internal/authorize')) {
        Assert-Matches -Text $finalizer -Pattern ("-Path\s+" + [regex]::Escape("'$localRoute'")) -Message "Finalizer obtains $localRoute evidence from the local Compose Gateway"
    }
    Assert-NotMatches -Text $finalizer -Pattern '\[uri\]::new\(\$PublicBaseUri,\s*''/license/(?:status|upload)''' -Message 'Finalizer never treats an arbitrary public origin as license commit evidence'
    Assert-NotMatches -Text $finalizer -Pattern 'Invoke-WebRequest' -Message 'Finalizer never obtains commit evidence through an arbitrary host HTTP request'
}

if ($null -ne $recovery) {
    Assert-Matches -Text $recovery -Pattern 'Global\\DifyCommercialLicenseMaintenance' -Message 'Recovery shares the global maintenance mutex'
    Assert-Matches -Text $recovery -Pattern 'DifyCommercialLicenseUpgradeBackups' -Message 'Recovery confines transactions to the managed backup root'
    Assert-Matches -Text $recovery -Pattern 'GetFullPath' -Message 'Recovery canonicalizes transaction paths'
    Assert-Matches -Text $recovery -Pattern 'StartsWith\(' -Message 'Recovery verifies that the transaction is a managed-root descendant'
    Assert-Matches -Text $recovery -Pattern 'ReparsePoint' -Message 'Recovery rejects reparse-point transaction paths'
    Assert-Matches -Text $recovery -Pattern 'schema_version' -Message 'Recovery validates the transaction manifest schema'

    foreach ($phase in @('Prepared', 'AgentReplacing', 'AgentReplaced', 'GatewayReplacing', 'GatewayReplaced')) {
        Assert-Matches -Text $recovery -Pattern ([regex]::Escape("'$phase'")) -Message "Recovery recognizes interrupted phase $phase"
    }
    $recoverablePhaseBlock = [regex]::Match($recovery, '(?s)\$recoverablePhases\s*=\s*@\((?<values>.*?)\)')
    $actualRecoverablePhases = @()
    if ($recoverablePhaseBlock.Success) {
        $actualRecoverablePhases = @(
            [regex]::Matches($recoverablePhaseBlock.Groups['values'].Value, "'(?<phase>[^']+)'") |
                ForEach-Object { $_.Groups['phase'].Value }
        )
    }
    $expectedRecoverablePhases = @('Prepared', 'AgentReplacing', 'AgentReplaced', 'GatewayReplacing', 'GatewayReplaced', 'RecoveryInProgress')
    Assert-True -Condition (
        $recoverablePhaseBlock.Success -and
        (($actualRecoverablePhases -join "`n") -ceq ($expectedRecoverablePhases -join "`n"))
    ) -Message 'Recovery phase allowlist excludes AwaitingLicense, ForwardRepairRequired and terminal phases'

    Assert-Matches -Text $recovery -Pattern 'installed_executable' -Message 'Recovery binds the manifest to the installed Agent path'
    Assert-Matches -Text $recovery -Pattern 'state_root' -Message 'Recovery binds the manifest to the service state directory'
    Assert-Matches -Text $recovery -Pattern 'baseline_machine_code' -Message 'Recovery verifies the original machine identity'
    Assert-Matches -Text $recovery -Pattern 'baseline_device_public_key' -Message 'Recovery verifies the original device key'
    Assert-Matches -Text $recovery -Pattern 'baseline_license_sha256' -Message 'Recovery requires the baseline license hash'
    Assert-Matches -Text $recovery -Pattern 'previous_agent_sha256' -Message 'Recovery verifies the previous Agent backup hash'
    Assert-Matches -Text $recovery -Pattern 'gateway_archive_sha256' -Message 'Recovery verifies the Gateway rollback archive hash'
    Assert-Matches -Text $recovery -Pattern 'previous_gateway_image_id' -Message 'Recovery restores the exact previous Gateway image identity'
    Assert-Matches -Text $recovery -Pattern 'Get-FileHash' -Message 'Recovery hashes rollback artifacts before use'
    Assert-Matches -Text $recovery -Pattern 'Join-Path\s+\$stateRoot\s+''license\.json''' -Message 'Recovery reads only the exact installed license path for commit-boundary detection'
    Assert-Matches -Text $recovery -Pattern 'baseline_license_sha256' -Message 'Recovery permits rollback only from the exact baseline license bytes'
    Assert-Matches -Text $recovery -Pattern 'expected_license_sha256' -Message 'Recovery detects the preflighted replacement license bytes'
    Assert-OccursBefore -Text $recovery -EarlierPattern 'observedLicenseHash[^\r\n]*baseline_license_sha256' -LaterPattern 'docker compose[^\r\n]*stop commercial_license_gateway' -Message 'Recovery proves exact baseline license bytes before stopping components'
    Assert-Matches -Text $recovery -Pattern '(?s)stop commercial_license_gateway.*?Get-FileHash\s+-LiteralPath\s+\$installedLicensePath.*?\[IO\.File\]::Replace' -Message 'Recovery rechecks baseline license bytes after stopping Gateway and before Agent replacement'
    Assert-True -Condition (([regex]::Matches($recovery, 'Assert-IdentityMatches\s+-Identity').Count) -ge 2) -Message 'Recovery verifies identity both before mutation and after rollback'
    Assert-True -Condition (([regex]::Matches($recovery, 'Get-LiveIdentity\s+-BaseUri').Count) -ge 2) -Message 'Recovery reads live identity both before mutation and after rollback'
    Assert-Matches -Text $recovery -Pattern '/license/machine' -Message 'Recovery verifies live identity after rollback'
    Assert-Matches -Text $recovery -Pattern '/license/status' -Message 'Recovery verifies the restored license state'
    Assert-Matches -Text $recovery -Pattern 'internal/authorize' -Message 'Recovery proves business authorization after rollback'
    Assert-Matches -Text $recovery -Pattern '(?s)function\s+Get-VerifiedGatewayContainer.*?ps\s+-q\s+commercial_license_gateway.*?com\.docker\.compose\.project.*?com\.docker\.compose\.service' -Message 'Recovery resolves the Gateway by exact Compose project and service labels'
    Assert-Matches -Text $recovery -Pattern '(?s)up\s+-d\s+--no-deps\s+--force-recreate\s+commercial_license_gateway.*?Get-VerifiedGatewayContainer.*?docker\s+inspect\s+--format\s+''\{\{\.Image\}\}''.*?previous_gateway_image_id' -Message 'Recovery verifies the recreated Gateway container uses the exact previous image id'
    Assert-Matches -Text $recovery -Pattern "phase\s*=\s*'RolledBack'" -Message 'Recovery persists RolledBack only on successful recovery'
    Assert-Matches -Text $recovery -Pattern '(?m)^\s*\$(?<flag>[A-Za-z]*ResumingRecovery)\s*=\s*\[string\]\$manifest\.phase\s*-ceq\s*''RecoveryInProgress''\s*$' -Message 'Recovery records whether it is resuming a persisted recovery attempt'
    Assert-Matches -Text $recovery -Pattern '(?s)if\s*\(\s*-not\s+\$[A-Za-z]*ResumingRecovery\s*\)\s*\{.*?Wait-GatewayHealth.*?Get-VerifiedGatewayContainer.*?Get-LiveIdentity.*?Get-LicenseStatus.*?\r?\n\s{4}\}\r?\n\r?\n\s{4}&\s+docker\s+compose[^\r\n]*stop\s+commercial_license_gateway' -Message 'Initial online evidence probes are entirely guarded and end before rollback mutations'
    Assert-OccursBefore -Text $recovery -EarlierPattern 'if\s*\(\s*-not\s+\$[A-Za-z]*ResumingRecovery\s*\)' -LaterPattern 'docker\s+image\s+load\s+--input\s+\$gatewayImageArchive' -Message 'Persisted RecoveryInProgress bypasses guarded probes and can reach offline Gateway reconstruction'
    Assert-OccursBefore -Text $recovery -EarlierPattern 'RecoveryInProgress' -LaterPattern 'docker\s+image\s+load\s+--input\s+\$gatewayImageArchive' -Message 'Recovery can reach the verified Gateway archive path from RecoveryInProgress'

    Assert-NotMatches -Text $recovery -Pattern '/license/upload' -Message 'Recovery never uploads or commits a replacement license'
    Assert-NotMatches -Text $recovery -Pattern '(?i)device-seed\.dpapi|activation-history\.dpapi|activation\.dpapi|trusted-time' -Message 'Recovery never addresses protected identity or trusted-time files directly'
    Assert-NotMatches -Text $recovery -Pattern '(?im)^(?:.*(?:Copy-Item|Move-Item|Remove-Item|WriteAllText|Set-Content|Out-File).*(?:\$installedLicensePath|license\.json).*)$' -Message 'Recovery never writes, moves, replaces, or deletes the installed license'
    Assert-NotMatches -Text $recovery -Pattern 'Remove-Item\s+[^\r\n]*(?:\*|\?)' -Message 'Recovery does not delete wildcard-selected paths'

    $replacementDetector = [regex]::Match(
        $recovery,
        '(?s)function\s+Test-ReplacementLicenseObserved\b.*?\{(?<body>.*?)(?=\r?\n\})'
    )
    Assert-True -Condition $replacementDetector.Success -Message 'Recovery has a replacement-license observation predicate'
    if ($replacementDetector.Success) {
        $detectorBody = $replacementDetector.Groups['body'].Value
        Assert-Matches -Text $detectorBody -Pattern 'expected_license_id' -Message 'Recovery detects the replacement license by exact signed license id'
        foreach ($replacementState in @('valid', 'grace', 'expired')) {
            Assert-Matches -Text $detectorBody -Pattern ([regex]::Escape("'$replacementState'")) -Message "Recovery rejects rollback when the replacement license is $replacementState"
        }
    }
}

foreach ($message in $script:Passes) {
    Write-Host "[PASS] $message"
}
foreach ($message in $script:Failures) {
    Write-Host "[FAIL] $message"
}

Write-Host "Windows upgrade recovery contract: $($script:Passes.Count) passed, $($script:Failures.Count) failed."
if ($script:Failures.Count -gt 0) {
    exit 1
}
exit 0
