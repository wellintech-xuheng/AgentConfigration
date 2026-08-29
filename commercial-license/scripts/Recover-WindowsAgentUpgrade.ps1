[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$TransactionDirectory,
    [Parameter(Mandatory)]
    [uri]$PublicBaseUri,
    [string]$RepositoryRoot,
    [string]$ComposeProject = 'dify-commercial',
    [int]$Port = 19443
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this recovery tool with pwsh.'
}
if (-not $RepositoryRoot) {
    $RepositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
}

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this recovery tool from an elevated PowerShell window.'
    }
}

function Assert-NoReparsePoint([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Refusing to use a reparse-point path: $Path"
    }
}

function Test-CanonicalPathEquals([string]$Left, [string]$Right) {
    return [IO.Path]::GetFullPath($Left).TrimEnd('\').Equals(
        [IO.Path]::GetFullPath($Right).TrimEnd('\'),
        [StringComparison]::OrdinalIgnoreCase)
}

function Get-ServiceEnvironment([string]$ServiceName) {
    $registryPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
    $values = @((Get-ItemProperty -LiteralPath $registryPath -Name Environment -ErrorAction Stop).Environment)
    $result = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $values) {
        $separator = $entry.IndexOf('=')
        if ($separator -le 0) { throw "Service environment entry is invalid: $entry" }
        $name = $entry.Substring(0, $separator)
        if ($result.ContainsKey($name)) { throw "Duplicate service environment entry: $name" }
        $result.Add($name, $entry.Substring($separator + 1))
    }
    return $result
}

function Assert-ServiceBinding(
    [string]$ServiceName,
    [string]$ExpectedExecutable,
    [string]$ExpectedStateRoot,
    [int]$ExpectedPort
) {
    $definition = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'" -ErrorAction Stop
    $expectedPathName = '"' + [IO.Path]::GetFullPath($ExpectedExecutable) + '"'
    if (-not [string]::Equals($definition.PathName.Trim(), $expectedPathName, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Service $ServiceName does not run the transaction Agent executable."
    }
    $environment = Get-ServiceEnvironment -ServiceName $ServiceName
    if (-not $environment.ContainsKey('COMMERCIAL_LICENSE_STATE_DIR') -or
        -not (Test-CanonicalPathEquals $environment['COMMERCIAL_LICENSE_STATE_DIR'] $ExpectedStateRoot)) {
        throw 'The transaction state directory does not match the Windows service environment.'
    }
    if (-not $environment.ContainsKey('COMMERCIAL_LICENSE_AGENT_PORT') -or
        [int]$environment['COMMERCIAL_LICENSE_AGENT_PORT'] -ne $ExpectedPort) {
        throw 'The Agent port does not match the Windows service environment.'
    }
}

function Write-UpgradeManifest([string]$Path, [object]$Manifest) {
    $temporaryPath = "$Path.tmp"
    [IO.File]::WriteAllText(
        $temporaryPath,
        ($Manifest | ConvertTo-Json -Depth 5),
        [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

function Get-IdentityValue([object]$Payload, [string]$CamelName, [string]$SnakeName) {
    $property = $Payload.PSObject.Properties[$CamelName]
    if ($null -eq $property) { $property = $Payload.PSObject.Properties[$SnakeName] }
    if ($null -eq $property -or [string]::IsNullOrWhiteSpace([string]$property.Value)) {
        throw "Identity response is missing $CamelName."
    }
    return [string]$property.Value
}

function Invoke-AgentJson([string]$Executable, [string[]]$Arguments) {
    $output = & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Agent command failed: $($Arguments[0])" }
    return ($output | Out-String | ConvertFrom-Json)
}

function Wait-AgentListener([string]$ServiceName, [int]$ListenPort) {
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds(30)
    do {
        $service = Get-Service -Name $ServiceName -ErrorAction Stop
        $serviceProcess = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'" -ErrorAction Stop
        $listener = Get-NetTCPConnection -State Listen -LocalPort $ListenPort -ErrorAction SilentlyContinue |
            Where-Object { $_.OwningProcess -eq $serviceProcess.ProcessId } |
            Select-Object -First 1
        if ($service.Status -eq 'Running' -and $serviceProcess.ProcessId -gt 0 -and $null -ne $listener) { return }
        Start-Sleep -Seconds 1
    } while ([DateTimeOffset]::UtcNow -lt $deadline)
    throw "Windows Agent service does not own TCP $ListenPort."
}

function Wait-GatewayHealth([uri]$BaseUri) {
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds(45)
    do {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri ([uri]::new($BaseUri, '/health/live')) -TimeoutSec 5
            $payload = $response.Content | ConvertFrom-Json
            if ($response.StatusCode -eq 200 -and [string]$payload.status -eq 'ok') { return }
        }
        catch {
            if ([DateTimeOffset]::UtcNow -ge $deadline) { throw }
        }
        Start-Sleep -Seconds 1
    } while ([DateTimeOffset]::UtcNow -lt $deadline)
    throw 'Commercial license Gateway did not become healthy.'
}

function Get-LiveIdentity([uri]$BaseUri) {
    $response = Invoke-WebRequest -UseBasicParsing -Uri ([uri]::new($BaseUri, '/license/machine')) -TimeoutSec 15
    if ($response.StatusCode -ne 200) { throw "Machine identity probe returned HTTP $($response.StatusCode)." }
    return ($response.Content | ConvertFrom-Json)
}

function Get-LicenseStatus([uri]$BaseUri) {
    $response = Invoke-WebRequest -UseBasicParsing -SkipHttpErrorCheck -Uri ([uri]::new($BaseUri, '/license/status')) -TimeoutSec 15
    if ($response.StatusCode -notin @(200, 423)) {
        throw "License status probe returned HTTP $($response.StatusCode)."
    }
    $payload = $response.Content | ConvertFrom-Json
    $payload | Add-Member -NotePropertyName http_status -NotePropertyValue $response.StatusCode
    return $payload
}

function Assert-IdentityMatches([object]$Identity, [object]$Manifest) {
    if ((Get-IdentityValue $Identity 'machineCode' 'machine_code') -cne [string]$Manifest.baseline_machine_code -or
        (Get-IdentityValue $Identity 'devicePublicKey' 'device_public_key') -cne [string]$Manifest.baseline_device_public_key) {
        throw 'Recovered machine identity does not match the transaction baseline.'
    }
}

function Test-ExpectedLicense([object]$Status, [object]$Manifest) {
    return $Status.http_status -eq 200 -and
        [string]$Status.state -ceq 'valid' -and
        [string]$Status.license_id -ceq [string]$Manifest.expected_license_id -and
        [string]$Status.machine_code -ceq [string]$Manifest.baseline_machine_code
}

function Test-ReplacementLicenseObserved([object]$Status, [object]$Manifest) {
    return [string]$Status.license_id -ceq [string]$Manifest.expected_license_id -and
        [string]$Status.state -in @('valid', 'grace', 'expired')
}

function Invoke-InternalAuthorizationProbe([string]$EnvFile, [string]$Project, [string]$ComposeFile) {
    $probe = "import urllib.request,sys; r=urllib.request.urlopen(urllib.request.Request('http://commercial_license_gateway:8080/internal/authorize',data=b'{}',headers={'X-Commercial-License-Internal':'1','Content-Type':'application/json'},method='POST'),timeout=5); sys.exit(0 if r.status == 204 and r.read() == b'' else 1)"
    & docker compose --env-file $EnvFile -p $Project -f $ComposeFile exec -T api python -c $probe
    if ($LASTEXITCODE -ne 0) { throw 'The restored API-network internal authorization probe was denied.' }
}

function Get-VerifiedGatewayContainer(
    [string]$EnvFile,
    [string]$Project,
    [string]$ComposeFile
) {
    $containerId = (& docker compose --env-file $EnvFile -p $Project -f $ComposeFile ps -q commercial_license_gateway | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($containerId)) {
        throw 'The commercial license Gateway container was not found.'
    }
    $projectLabel = (& docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' $containerId | Out-String).Trim()
    $serviceLabel = (& docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}}' $containerId | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $projectLabel -cne $Project -or $serviceLabel -cne 'commercial_license_gateway') {
        throw 'The Gateway container does not belong to the requested Compose project and service.'
    }
    return $containerId
}

function Assert-RecoveredLicenseState([object]$Status, [object]$Manifest) {
    $expected = [string]$Manifest.baseline_license_state
    $allowed = if ($expected -ceq 'valid') { @('valid', 'grace') } else { @($expected) }
    if ($Status.http_status -ne 200 -or [string]$Status.state -notin $allowed) {
        throw 'Recovered license status is not a healthy continuation of the transaction baseline.'
    }
}

Assert-Administrator
if ($Port -ne 19443) { throw 'Version 1 fixes the Agent endpoint to TCP 19443.' }
if (-not $PublicBaseUri.IsAbsoluteUri -or
    $PublicBaseUri.Scheme -notin @([Uri]::UriSchemeHttp, [Uri]::UriSchemeHttps) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.UserInfo) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.Query) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.Fragment) -or
    $PublicBaseUri.AbsolutePath -ne '/') {
    throw 'PublicBaseUri must be an absolute HTTP(S) origin without credentials, path, query or fragment.'
}

$backupParentPath = [IO.Path]::GetFullPath((Join-Path $env:ProgramData 'DifyCommercialLicenseUpgradeBackups'))
$backupParentPrefix = $backupParentPath.TrimEnd('\') + '\'
$transactionRoot = (Resolve-Path -LiteralPath $TransactionDirectory).Path
if (-not $transactionRoot.StartsWith($backupParentPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'TransactionDirectory is outside the managed upgrade backup root.'
}
if (-not (Test-CanonicalPathEquals (Split-Path -Parent $transactionRoot) $backupParentPath)) {
    throw 'TransactionDirectory must be a direct child of the managed upgrade backup root.'
}
Assert-NoReparsePoint -Path $backupParentPath
Assert-NoReparsePoint -Path $transactionRoot

$manifestPath = Join-Path $transactionRoot 'upgrade-transaction.json'
$composeFile = Join-Path $RepositoryRoot 'docker\docker-compose.yaml'
$envFile = Join-Path $RepositoryRoot 'docker\.env'
foreach ($requiredFile in @($manifestPath, $composeFile, $envFile)) {
    if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
        throw "Required recovery file does not exist: $requiredFile"
    }
}
Assert-NoReparsePoint -Path $manifestPath

$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$recoverablePhases = @('Prepared', 'AgentReplacing', 'AgentReplaced', 'GatewayReplacing', 'GatewayReplaced', 'RecoveryInProgress')
if ([int]$manifest.schema_version -ne 1 -or [string]$manifest.phase -notin $recoverablePhases) {
    throw "Transaction phase does not permit component rollback recovery: $($manifest.phase)"
}
foreach ($requiredProperty in @(
    'installed_executable', 'state_root', 'baseline_machine_code', 'baseline_device_public_key',
    'baseline_license_state', 'baseline_license_sha256', 'expected_license_id', 'expected_license_sha256',
    'previous_agent_sha256', 'candidate_agent_sha256', 'previous_gateway_image_id', 'gateway_archive_sha256'
)) {
    if ([string]::IsNullOrWhiteSpace([string]$manifest.$requiredProperty)) {
        throw "Transaction manifest is missing $requiredProperty."
    }
}

$serviceName = 'DifyCommercialLicenseAgent'
$installedExecutable = [IO.Path]::GetFullPath([string]$manifest.installed_executable)
$stateRoot = [IO.Path]::GetFullPath([string]$manifest.state_root)
$agentBackup = Join-Path $transactionRoot 'CommercialLicense.WindowsAgent.Host.previous.exe'
$gatewayImageArchive = Join-Path $transactionRoot 'gateway-image.tar'
foreach ($requiredArtifact in @($stateRoot, $agentBackup, $gatewayImageArchive)) {
    if (-not (Test-Path -LiteralPath $requiredArtifact)) {
        throw "Required rollback artifact does not exist: $requiredArtifact"
    }
}
Assert-NoReparsePoint -Path $stateRoot
Assert-NoReparsePoint -Path $agentBackup
Assert-NoReparsePoint -Path $gatewayImageArchive
Assert-ServiceBinding -ServiceName $serviceName -ExpectedExecutable $installedExecutable -ExpectedStateRoot $stateRoot -ExpectedPort $Port
if ((Get-FileHash -LiteralPath $agentBackup -Algorithm SHA256).Hash -cne [string]$manifest.previous_agent_sha256) {
    throw 'Persistent Agent backup hash does not match the transaction manifest.'
}
if ((Get-FileHash -LiteralPath $gatewayImageArchive -Algorithm SHA256).Hash -cne [string]$manifest.gateway_archive_sha256) {
    throw 'Gateway image archive hash does not match the transaction manifest.'
}
if (-not (Test-Path -LiteralPath $installedExecutable -PathType Leaf)) {
    throw 'The installed Agent executable is missing; automatic recovery cannot prove which binary crossed the atomic replacement boundary.'
}
Assert-NoReparsePoint -Path $installedExecutable
$observedAgentHash = (Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash
if ($observedAgentHash -cne [string]$manifest.previous_agent_sha256 -and
    $observedAgentHash -cne [string]$manifest.candidate_agent_sha256) {
    throw 'The installed Agent hash is neither the previous nor the preflighted candidate binary.'
}
& docker version --format '{{.Server.Version}}' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Docker Desktop is not available.' }

$maintenanceMutex = [Threading.Mutex]::new($false, 'Global\DifyCommercialLicenseMaintenance')
$maintenanceLockHeld = $false
try {
    try { $maintenanceLockHeld = $maintenanceMutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $maintenanceLockHeld = $true }
    if (-not $maintenanceLockHeld) { throw 'Another commercial-license maintenance operation is already running.' }

    # The protected license bytes are never written by recovery. Their hash is the durable commit
    # boundary recorded before component mutation. Missing, unreadable or unexpected state fails closed.
    $installedLicensePath = Join-Path $stateRoot 'license.json'
    $observedLicenseHash = $null
    try {
        if (-not (Test-Path -LiteralPath $installedLicensePath -PathType Leaf)) {
            throw 'The protected installed license file is missing.'
        }
        Assert-NoReparsePoint -Path $installedLicensePath
        $observedLicenseHash = (Get-FileHash -LiteralPath $installedLicensePath -Algorithm SHA256).Hash
    }
    catch {
        $manifest.phase = 'ForwardRepairRequired'
        $manifest | Add-Member -NotePropertyName recovery_observed_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
        $manifest | Add-Member -NotePropertyName last_recovery_error -NotePropertyValue $_.Exception.Message -Force
        Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
        throw 'The protected installed license cannot be proven to be the baseline; recovery made no component changes.'
    }
    if ($observedLicenseHash -cne [string]$manifest.baseline_license_sha256) {
        $manifest.phase = 'ForwardRepairRequired'
        $manifest | Add-Member -NotePropertyName recovery_observed_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
        $manifest | Add-Member -NotePropertyName observed_license_sha256 -NotePropertyValue $observedLicenseHash -Force
        Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
        if ($observedLicenseHash -ceq [string]$manifest.expected_license_sha256) {
            throw 'The preflighted replacement license is already installed; component rollback is unsafe. Repair forward.'
        }
        throw 'The installed license differs from both the protected baseline expectation and the rollback precondition; recovery made no component changes.'
    }

    $isResumingRecovery = [string]$manifest.phase -ceq 'RecoveryInProgress'
    $sourcePhase = if ($isResumingRecovery) {
        [string]$manifest.recovery_source_phase
    }
    else {
        [string]$manifest.phase
    }
    if ($sourcePhase -notin @('Prepared', 'AgentReplacing', 'AgentReplaced', 'GatewayReplacing', 'GatewayReplaced')) {
        throw 'The interrupted source phase is not recoverable.'
    }
    $recoveryAttemptId = [guid]::NewGuid().ToString('N')
    $manifest.phase = 'RecoveryInProgress'
    $manifest | Add-Member -NotePropertyName recovery_source_phase -NotePropertyValue $sourcePhase -Force
    $manifest | Add-Member -NotePropertyName recovery_attempt_id -NotePropertyValue $recoveryAttemptId -Force
    $manifest | Add-Member -NotePropertyName recovery_started_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
    $manifest | Add-Member -NotePropertyName last_recovery_error -NotePropertyValue $null -Force
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest

    $originalStateEnvironment = $env:COMMERCIAL_LICENSE_STATE_DIR
    $env:COMMERCIAL_LICENSE_STATE_DIR = $stateRoot
    try {
        $localIdentity = Invoke-AgentJson -Executable $installedExecutable -Arguments @('request')
        Assert-IdentityMatches -Identity $localIdentity -Manifest $manifest
    }
    finally { $env:COMMERCIAL_LICENSE_STATE_DIR = $originalStateEnvironment }

    # The live probe strengthens commit-boundary evidence when the interrupted containers still run.
    # A missing or unhealthy Gateway is not a blocker because the authenticated offline archive is
    # the recovery source; license-file hash and local Agent identity remain mandatory.
    if (-not $isResumingRecovery) {
        try {
            Start-Service -Name $serviceName -ErrorAction SilentlyContinue
            Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
            & docker compose --env-file $envFile -p $ComposeProject -f $composeFile start commercial_license_gateway | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Unable to start the existing Gateway container for the optional pre-recovery probe.' }
            Wait-GatewayHealth -BaseUri $PublicBaseUri
            [void](Get-VerifiedGatewayContainer -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile)
            $currentIdentity = Get-LiveIdentity -BaseUri $PublicBaseUri
            Assert-IdentityMatches -Identity $currentIdentity -Manifest $manifest
            $currentStatus = Get-LicenseStatus -BaseUri $PublicBaseUri
            if (Test-ReplacementLicenseObserved -Status $currentStatus -Manifest $manifest) {
                $manifest.phase = 'ForwardRepairRequired'
                $manifest | Add-Member -NotePropertyName recovery_observed_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
                $manifest | Add-Member -NotePropertyName observed_license_id -NotePropertyValue ([string]$currentStatus.license_id) -Force
                Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
                throw 'The expected replacement license is already observable; component rollback is unsafe. Repair forward and rerun the finalizer.'
            }
        }
        catch {
            if ([string]$manifest.phase -eq 'ForwardRepairRequired') { throw }
            $manifest | Add-Member -NotePropertyName pre_recovery_probe_error -NotePropertyValue $_.Exception.Message -Force
            Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
        }
    }

    & docker compose --env-file $envFile -p $ComposeProject -f $composeFile stop commercial_license_gateway | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Unable to stop the Gateway before component rollback.' }
    try {
        if (-not (Test-Path -LiteralPath $installedLicensePath -PathType Leaf)) {
            throw 'The protected installed license file disappeared after the status probe.'
        }
        Assert-NoReparsePoint -Path $installedLicensePath
        $preStopAgentLicenseHash = (Get-FileHash -LiteralPath $installedLicensePath -Algorithm SHA256).Hash
        if ($preStopAgentLicenseHash -cne [string]$manifest.baseline_license_sha256) {
            throw 'The protected installed license changed after the status probe.'
        }
    }
    catch {
        $licenseBoundaryFailure = $_
        & docker compose --env-file $envFile -p $ComposeProject -f $composeFile start commercial_license_gateway | Out-Null
        $manifest.phase = 'ForwardRepairRequired'
        $manifest | Add-Member -NotePropertyName recovery_observed_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
        $manifest | Add-Member -NotePropertyName last_recovery_error -NotePropertyValue $licenseBoundaryFailure.Exception.Message -Force
        Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
        throw 'The license rollback boundary changed after Gateway stop; the original Gateway was restarted and Agent rollback was refused.'
    }
    Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue

    $operationId = [guid]::NewGuid().ToString('N')
    $rollbackCandidate = Join-Path (Split-Path -Parent $installedExecutable) ".CommercialLicense.WindowsAgent.Host.recovery-$operationId.exe"
    $failedExecutable = Join-Path (Split-Path -Parent $installedExecutable) ".CommercialLicense.WindowsAgent.Host.interrupted-$operationId.exe"
    try {
        Copy-Item -LiteralPath $agentBackup -Destination $rollbackCandidate
        if ((Get-FileHash -LiteralPath $rollbackCandidate -Algorithm SHA256).Hash -cne [string]$manifest.previous_agent_sha256) {
            throw 'Adjacent Agent rollback candidate hash verification failed.'
        }
        if (Test-Path -LiteralPath $installedExecutable -PathType Leaf) {
            [IO.File]::Replace($rollbackCandidate, $installedExecutable, $failedExecutable, $true)
        }
        else {
            [IO.File]::Move($rollbackCandidate, $installedExecutable)
        }
        if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash -cne [string]$manifest.previous_agent_sha256) {
            throw 'Restored Agent hash does not match the transaction manifest.'
        }

        & docker image load --input $gatewayImageArchive | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'docker image load failed.' }
        & docker image inspect ([string]$manifest.previous_gateway_image_id) | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'The previous Gateway image ID was not restored from the archive.' }
        & docker image tag ([string]$manifest.previous_gateway_image_id) 'dify-commercial-license-gateway:local'
        if ($LASTEXITCODE -ne 0) { throw 'docker image tag failed.' }

        Start-Service -Name $serviceName
        Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
        & docker compose --env-file $envFile -p $ComposeProject -f $composeFile up -d --no-deps --force-recreate commercial_license_gateway
        if ($LASTEXITCODE -ne 0) { throw 'docker compose Gateway recovery failed.' }
        Wait-GatewayHealth -BaseUri $PublicBaseUri
        $recoveredGatewayContainer = Get-VerifiedGatewayContainer -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile
        $recoveredGatewayImageId = (& docker inspect --format '{{.Image}}' $recoveredGatewayContainer | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $recoveredGatewayImageId -cne [string]$manifest.previous_gateway_image_id) {
            throw 'The recovered Gateway container does not run the exact previous image ID.'
        }

        $recoveredIdentity = Get-LiveIdentity -BaseUri $PublicBaseUri
        Assert-IdentityMatches -Identity $recoveredIdentity -Manifest $manifest
        $recoveredStatus = Get-LicenseStatus -BaseUri $PublicBaseUri
        Assert-RecoveredLicenseState -Status $recoveredStatus -Manifest $manifest
        Invoke-InternalAuthorizationProbe -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile

        $manifest.phase = 'RolledBack'
        $manifest | Add-Member -NotePropertyName recovered_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
        $manifest | Add-Member -NotePropertyName last_recovery_error -NotePropertyValue $null -Force
        Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
        Write-Host 'Interrupted component upgrade rolled back. Agent, Gateway, identity and business authorization probes passed.'
    }
    catch {
        $manifest | Add-Member -NotePropertyName last_recovery_attempt_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
        $manifest | Add-Member -NotePropertyName last_recovery_error -NotePropertyValue $_.Exception.Message -Force
        Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
        throw
    }
    finally {
        foreach ($transientFile in @($rollbackCandidate, $failedExecutable)) {
            if (Test-Path -LiteralPath $transientFile -PathType Leaf) {
                Remove-Item -LiteralPath $transientFile -Force
            }
        }
    }
}
catch {
    if ($maintenanceLockHeld -and [string]$manifest.phase -ceq 'RecoveryInProgress') {
        $manifest | Add-Member -NotePropertyName last_recovery_attempt_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
        $manifest | Add-Member -NotePropertyName last_recovery_error -NotePropertyValue $_.Exception.Message -Force
        Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
    }
    throw
}
finally {
    if ($maintenanceLockHeld) { $maintenanceMutex.ReleaseMutex() }
    $maintenanceMutex.Dispose()
}
