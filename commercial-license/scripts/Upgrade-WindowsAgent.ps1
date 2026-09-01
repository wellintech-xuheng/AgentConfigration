[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$LicensePath,
    [Parameter(Mandatory)]
    [uri]$PublicBaseUri,
    [string]$RepositoryRoot,
    [string]$StateRoot = (Join-Path $env:ProgramData 'DifyCommercialLicense'),
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'DifyCommercialLicense'),
    [string]$ComposeProject = 'dify-commercial',
    [int]$Port = 19443
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this upgrade tool with pwsh.'
}
if (-not $RepositoryRoot) {
    $RepositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
}
$payloadHelper = Join-Path $PSScriptRoot 'WindowsAgentPayload.ps1'
if (-not (Test-Path -LiteralPath $payloadHelper -PathType Leaf)) {
    throw "Windows Agent payload helper not found: $payloadHelper"
}
if (((Get-Item -LiteralPath $payloadHelper -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw 'Windows Agent payload helper must not be a symbolic link or reparse point.'
}
. $payloadHelper

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this upgrade tool from an elevated PowerShell window.'
    }
}

function Set-PrivateDirectoryAcl([string]$Path) {
    & icacls.exe $Path /inheritance:r | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Unable to disable inherited ACLs on $Path." }
    & icacls.exe $Path /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Unable to set the private ACL on $Path." }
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
        throw "Service $ServiceName does not run the expected Agent executable."
    }
    $environment = Get-ServiceEnvironment -ServiceName $ServiceName
    foreach ($requiredName in @(
        'COMMERCIAL_LICENSE_STATE_DIR',
        'COMMERCIAL_LICENSE_AGENT_SERVER_PFX',
        'COMMERCIAL_LICENSE_AGENT_SERVER_PASSWORD_FILE',
        'COMMERCIAL_LICENSE_GATEWAY_CA_CERT',
        'COMMERCIAL_LICENSE_AGENT_PORT'
    )) {
        if (-not $environment.ContainsKey($requiredName) -or [string]::IsNullOrWhiteSpace($environment[$requiredName])) {
            throw "Service environment is missing $requiredName."
        }
    }
    if (-not (Test-CanonicalPathEquals $environment['COMMERCIAL_LICENSE_STATE_DIR'] $ExpectedStateRoot)) {
        throw 'The requested state directory does not match the Windows service environment.'
    }
    if ([int]$environment['COMMERCIAL_LICENSE_AGENT_PORT'] -ne $ExpectedPort) {
        throw 'The requested Agent port does not match the Windows service environment.'
    }
    foreach ($pathName in @(
        'COMMERCIAL_LICENSE_AGENT_SERVER_PFX',
        'COMMERCIAL_LICENSE_AGENT_SERVER_PASSWORD_FILE',
        'COMMERCIAL_LICENSE_GATEWAY_CA_CERT'
    )) {
        if (-not (Test-Path -LiteralPath $environment[$pathName] -PathType Leaf)) {
            throw "Service environment file does not exist: $pathName"
        }
    }
}

function Remove-ExactChildDirectory([string]$Parent, [string]$Child) {
    if (-not (Test-Path -LiteralPath $Child)) { return }
    $parentPath = [IO.Path]::GetFullPath($Parent).TrimEnd('\') + '\'
    $childPath = [IO.Path]::GetFullPath($Child)
    if (-not $childPath.StartsWith($parentPath, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to remove directory outside its expected parent: $childPath"
    }
    Remove-Item -LiteralPath $childPath -Recurse -Force
}

function Invoke-AgentJson([string]$Executable, [string[]]$Arguments, [string]$StateDirectory) {
    $originalStateEnvironment = $env:COMMERCIAL_LICENSE_STATE_DIR
    try {
        $env:COMMERCIAL_LICENSE_STATE_DIR = $StateDirectory
        $output = & $Executable @Arguments
        if ($LASTEXITCODE -ne 0) {
            throw "Agent command failed: $($Arguments[0])"
        }
        return ($output | Out-String | ConvertFrom-Json)
    }
    finally {
        $env:COMMERCIAL_LICENSE_STATE_DIR = $originalStateEnvironment
    }
}

function Get-IdentityValue([object]$Payload, [string]$CamelName, [string]$SnakeName) {
    $property = $Payload.PSObject.Properties[$CamelName]
    if ($null -eq $property) {
        $property = $Payload.PSObject.Properties[$SnakeName]
    }
    if ($null -eq $property -or [string]::IsNullOrWhiteSpace([string]$property.Value)) {
        throw "Identity response is missing $CamelName."
    }
    return [string]$property.Value
}

function Wait-AgentListener([string]$ServiceName, [int]$ListenPort) {
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds(30)
    do {
        $service = Get-Service -Name $ServiceName -ErrorAction Stop
        $serviceProcess = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'" -ErrorAction Stop
        $listener = Get-NetTCPConnection -State Listen -LocalPort $ListenPort -ErrorAction SilentlyContinue |
            Where-Object { $_.OwningProcess -eq $serviceProcess.ProcessId } |
            Select-Object -First 1
        if ($service.Status -eq 'Running' -and $serviceProcess.ProcessId -gt 0 -and $null -ne $listener) {
            return
        }
        Start-Sleep -Seconds 1
    } while ([DateTimeOffset]::UtcNow -lt $deadline)
    throw "Windows Agent service does not own TCP $ListenPort."
}

function Wait-GatewayHealth([uri]$BaseUri) {
    $healthUri = [uri]::new($BaseUri, '/health/live')
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds(45)
    do {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri $healthUri -TimeoutSec 5
            $payload = $response.Content | ConvertFrom-Json
            if ($response.StatusCode -eq 200 -and [string]$payload.status -eq 'ok') {
                return
            }
        }
        catch {
            if ([DateTimeOffset]::UtcNow -ge $deadline) { throw }
        }
        Start-Sleep -Seconds 1
    } while ([DateTimeOffset]::UtcNow -lt $deadline)
    throw 'Commercial license Gateway did not become healthy.'
}

function Get-LiveIdentity([uri]$BaseUri) {
    $machineUri = [uri]::new($BaseUri, '/license/machine')
    $response = Invoke-WebRequest -UseBasicParsing -Uri $machineUri -TimeoutSec 15
    if ($response.StatusCode -ne 200) {
        throw "Machine identity probe returned HTTP $($response.StatusCode)."
    }
    return ($response.Content | ConvertFrom-Json)
}

function Get-LicenseStatus([uri]$BaseUri) {
    $statusUri = [uri]::new($BaseUri, '/license/status')
    $response = Invoke-WebRequest -UseBasicParsing -SkipHttpErrorCheck -Uri $statusUri -TimeoutSec 15
    if ($response.StatusCode -notin @(200, 423)) {
        throw "License status probe returned HTTP $($response.StatusCode)."
    }
    $payload = $response.Content | ConvertFrom-Json
    $payload | Add-Member -NotePropertyName http_status -NotePropertyValue $response.StatusCode
    return $payload
}

function Assert-IdentityMatches(
    [object]$Identity,
    [string]$ExpectedMachineCode,
    [string]$ExpectedDeviceKey,
    [string]$Description
) {
    if ((Get-IdentityValue $Identity 'machineCode' 'machine_code') -cne $ExpectedMachineCode -or
        (Get-IdentityValue $Identity 'devicePublicKey' 'device_public_key') -cne $ExpectedDeviceKey) {
        throw "$Description machine identity does not match the original installation."
    }
}

function Invoke-InternalAuthorizationProbe(
    [string]$EnvFile,
    [string]$Project,
    [string]$ComposeFile
) {
    $probe = "import urllib.request,sys; r=urllib.request.urlopen(urllib.request.Request('http://commercial_license_gateway:8080/internal/authorize',data=b'{}',headers={'X-Commercial-License-Internal':'1','Content-Type':'application/json'},method='POST'),timeout=5); sys.exit(0 if r.status == 204 and r.read() == b'' else 1)"
    & docker compose --env-file $EnvFile -p $Project -f $ComposeFile exec -T api python -c $probe
    if ($LASTEXITCODE -ne 0) {
        throw 'The API-network internal authorization probe was denied.'
    }
}

function Write-UpgradeManifest([string]$Path, [Collections.IDictionary]$Manifest) {
    $temporaryPath = "$Path.tmp"
    [IO.File]::WriteAllText(
        $temporaryPath,
        ($Manifest | ConvertTo-Json -Depth 5),
        [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

Assert-Administrator
if ($Port -ne 19443) {
    throw 'Version 1 fixes the Agent endpoint to TCP 19443.'
}
if (-not $PublicBaseUri.IsAbsoluteUri -or
    $PublicBaseUri.Scheme -notin @([Uri]::UriSchemeHttp, [Uri]::UriSchemeHttps) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.UserInfo) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.Query) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.Fragment) -or
    $PublicBaseUri.AbsolutePath -ne '/') {
    throw 'PublicBaseUri must be an absolute HTTP(S) origin without credentials, path, query or fragment.'
}

$serviceName = 'DifyCommercialLicenseAgent'
$service = Get-Service -Name $serviceName -ErrorAction Stop
if ($service.Status -ne 'Running') {
    throw "Service $serviceName must be running before upgrade."
}

$payloadRoot = Join-Path $RepositoryRoot 'payload\windows-agent'
$composeFile = Join-Path $RepositoryRoot 'docker\docker-compose.yaml'
$envFile = Join-Path $RepositoryRoot 'docker\.env'
$installedExecutable = Join-Path $InstallRoot 'CommercialLicense.WindowsAgent.Host.exe'
$resolvedLicensePath = (Resolve-Path -LiteralPath $LicensePath).Path
foreach ($requiredPath in @($composeFile, $envFile, $StateRoot, $installedExecutable, $resolvedLicensePath)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "Required upgrade path does not exist: $requiredPath"
    }
}
Assert-NoReparsePoint -Path $StateRoot
Assert-NoReparsePoint -Path $InstallRoot

# Validate the complete release payload before any Agent/Gateway call can advance
# trusted time or otherwise mutate protected runtime state.
$payloadPreflightParent = [IO.Path]::GetTempPath()
$payloadPreflightStaging = Join-Path $payloadPreflightParent ("dify-commercial-payload-preflight-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $payloadPreflightStaging | Out-Null
try {
    Copy-ValidatedWindowsAgentPayload -PayloadRoot $payloadRoot -StagingRoot $payloadPreflightStaging | Out-Null
}
finally {
    Remove-ExactChildDirectory -Parent $payloadPreflightParent -Child $payloadPreflightStaging
}

Assert-ServiceBinding -ServiceName $serviceName -ExpectedExecutable $installedExecutable -ExpectedStateRoot $StateRoot -ExpectedPort $Port

& docker version --format '{{.Server.Version}}' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Docker Desktop is not available.' }

$baselineIdentity = Invoke-AgentJson -Executable $installedExecutable -Arguments @('request') -StateDirectory $StateRoot
$baselineMachineCode = Get-IdentityValue $baselineIdentity 'machineCode' 'machine_code'
$baselineDeviceKey = Get-IdentityValue $baselineIdentity 'devicePublicKey' 'device_public_key'
Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
Wait-GatewayHealth -BaseUri $PublicBaseUri
$baselineLiveIdentity = Get-LiveIdentity -BaseUri $PublicBaseUri
Assert-IdentityMatches -Identity $baselineLiveIdentity -ExpectedMachineCode $baselineMachineCode -ExpectedDeviceKey $baselineDeviceKey -Description 'Baseline'
$baselineLicenseStatus = Get-LicenseStatus -BaseUri $PublicBaseUri
if ([string]$baselineLicenseStatus.state -notin @('valid', 'grace')) {
    throw 'The existing installation must have a valid or grace-period license before upgrade.'
}
$baselineLicensePath = Join-Path $StateRoot 'license.json'
if (-not (Test-Path -LiteralPath $baselineLicensePath -PathType Leaf)) {
    throw 'The protected baseline license file is missing.'
}
Assert-NoReparsePoint -Path $baselineLicensePath
$baselineLicenseSha256 = (Get-FileHash -LiteralPath $baselineLicensePath -Algorithm SHA256).Hash

$temporaryParent = [IO.Path]::GetTempPath()
$staging = Join-Path $temporaryParent ("dify-commercial-upgrade-" + [guid]::NewGuid().ToString('N'))
$stagedExecutable = $null
$backupParent = Join-Path $env:ProgramData 'DifyCommercialLicenseUpgradeBackups'
if (Test-Path -LiteralPath $backupParent -PathType Container) {
    Assert-NoReparsePoint -Path $backupParent
    foreach ($priorDirectory in @(Get-ChildItem -LiteralPath $backupParent -Directory -Force)) {
        Assert-NoReparsePoint -Path $priorDirectory.FullName
        $priorManifestPath = Join-Path $priorDirectory.FullName 'upgrade-transaction.json'
        if (Test-Path -LiteralPath $priorManifestPath -PathType Leaf) {
            $priorManifest = Get-Content -LiteralPath $priorManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([string]$priorManifest.phase -notin @('Committed', 'RolledBack')) {
                throw "Incomplete upgrade transaction detected at $priorDirectory. Complete or recover it before starting another upgrade."
            }
        }
    }
}
$backupRoot = Join-Path $backupParent ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $backupParent -Force | Out-Null
Assert-NoReparsePoint -Path $backupParent
Set-PrivateDirectoryAcl -Path $backupParent
New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
Assert-NoReparsePoint -Path $backupRoot
Set-PrivateDirectoryAcl -Path $backupRoot

$agentBackup = Join-Path $backupRoot 'CommercialLicense.WindowsAgent.Host.previous.exe'
$operationId = [guid]::NewGuid().ToString('N')
$candidateExecutable = Join-Path $InstallRoot ".CommercialLicense.WindowsAgent.Host.upgrade-$operationId.exe"
$replaceBackup = Join-Path $InstallRoot ".CommercialLicense.WindowsAgent.Host.replace-backup-$operationId.exe"
$rollbackCandidate = Join-Path $InstallRoot ".CommercialLicense.WindowsAgent.Host.rollback-$operationId.exe"
$failedExecutable = Join-Path $InstallRoot ".CommercialLicense.WindowsAgent.Host.failed-$operationId.exe"
$gatewayImageArchive = Join-Path $backupRoot 'gateway-image.tar'
$manifestPath = Join-Path $backupRoot 'upgrade-transaction.json'
$rollbackTag = 'dify-commercial-license-gateway:rollback-' + [guid]::NewGuid().ToString('N')
$gatewayImage = 'dify-commercial-license-gateway:local'
$agentReplaced = $false
$gatewayStopped = $false
$gatewayRollbackImageCreated = $false
$mutationStarted = $false
$rollbackAttempted = $false
$upgradeSucceeded = $false
$manifest = [ordered]@{
    schema_version = 1
    phase = 'ReadOnly'
    created_at = [DateTimeOffset]::UtcNow.ToString('O')
    installed_executable = [IO.Path]::GetFullPath($installedExecutable)
    state_root = [IO.Path]::GetFullPath($StateRoot)
    baseline_machine_code = $baselineMachineCode
    baseline_device_public_key = $baselineDeviceKey
    baseline_license_state = [string]$baselineLicenseStatus.state
    baseline_license_sha256 = $baselineLicenseSha256
    expected_license_id = $null
    expected_license_sha256 = $null
    previous_agent_sha256 = $null
    candidate_agent_sha256 = $null
    previous_gateway_image_id = $null
    candidate_gateway_image_id = $null
    gateway_archive_sha256 = $null
}

$maintenanceMutex = [Threading.Mutex]::new($false, 'Global\DifyCommercialLicenseMaintenance')
$maintenanceLockHeld = $false
try {
    try {
        $maintenanceLockHeld = $maintenanceMutex.WaitOne(0)
    }
    catch [Threading.AbandonedMutexException] {
        $maintenanceLockHeld = $true
    }
    if (-not $maintenanceLockHeld) {
        throw 'Another commercial-license maintenance operation is already running.'
    }
}
catch {
    $maintenanceMutex.Dispose()
    throw
}

try {
    New-Item -ItemType Directory -Path $staging | Out-Null
    $stagedExecutable = Copy-ValidatedWindowsAgentPayload -PayloadRoot $payloadRoot -StagingRoot $staging

    Assert-ServiceBinding -ServiceName $serviceName -ExpectedExecutable $installedExecutable -ExpectedStateRoot $StateRoot -ExpectedPort $Port
    Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
    Wait-GatewayHealth -BaseUri $PublicBaseUri
    $lockedBaselineIdentity = Get-LiveIdentity -BaseUri $PublicBaseUri
    Assert-IdentityMatches -Identity $lockedBaselineIdentity -ExpectedMachineCode $baselineMachineCode -ExpectedDeviceKey $baselineDeviceKey -Description 'Locked baseline'
    $lockedBaselineStatus = Get-LicenseStatus -BaseUri $PublicBaseUri
    if ($lockedBaselineStatus.http_status -ne 200 -or [string]$lockedBaselineStatus.state -cne [string]$baselineLicenseStatus.state) {
        throw 'The deployment changed while the maintenance lock was being acquired.'
    }
    if (-not (Test-Path -LiteralPath $baselineLicensePath -PathType Leaf)) {
        throw 'The protected baseline license file disappeared while the maintenance lock was being acquired.'
    }
    Assert-NoReparsePoint -Path $baselineLicensePath
    if ((Get-FileHash -LiteralPath $baselineLicensePath -Algorithm SHA256).Hash -cne $baselineLicenseSha256) {
        throw 'The protected baseline license changed while the maintenance lock was being acquired.'
    }

    $stagedIdentity = Invoke-AgentJson -Executable $stagedExecutable -Arguments @('request') -StateDirectory $StateRoot
    if ((Get-IdentityValue $stagedIdentity 'machineCode' 'machine_code') -cne $baselineMachineCode -or
        (Get-IdentityValue $stagedIdentity 'devicePublicKey' 'device_public_key') -cne $baselineDeviceKey) {
        throw 'Staged Agent does not preserve the installed machine identity.'
    }
    $licensePreflight = Invoke-AgentJson -Executable $stagedExecutable `
        -Arguments @('verify-license', $resolvedLicensePath) -StateDirectory $StateRoot
    if ($licensePreflight.valid -ne $true -or [string]$licensePreflight.state -cne 'valid') {
        throw 'Replacement license preflight did not return a valid result.'
    }
    $manifest.expected_license_id = [string]$licensePreflight.license_id
    $manifest.expected_license_sha256 = (Get-FileHash -LiteralPath $resolvedLicensePath -Algorithm SHA256).Hash

    $gatewayContainer = (& docker compose --env-file $envFile -p $ComposeProject -f $composeFile ps -q commercial_license_gateway | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($gatewayContainer)) {
        throw 'The current commercial license Gateway container was not found.'
    }
    $currentGatewayImageId = (& docker inspect --format '{{.Image}}' $gatewayContainer | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($currentGatewayImageId)) {
        throw 'The current commercial license Gateway image could not be identified.'
    }
    $manifest.previous_gateway_image_id = $currentGatewayImageId
    & docker image tag $currentGatewayImageId $rollbackTag
    if ($LASTEXITCODE -ne 0) { throw 'Unable to create the Gateway rollback image tag.' }
    $gatewayRollbackImageCreated = $true
    & docker image save --output $gatewayImageArchive $currentGatewayImageId
    if ($LASTEXITCODE -ne 0) { throw 'Unable to export the Gateway rollback image.' }
    $manifest.gateway_archive_sha256 = (Get-FileHash -LiteralPath $gatewayImageArchive -Algorithm SHA256).Hash

    Copy-Item -LiteralPath $installedExecutable -Destination $agentBackup
    $manifest.previous_agent_sha256 = (Get-FileHash -LiteralPath $agentBackup -Algorithm SHA256).Hash
    Copy-Item -LiteralPath $stagedExecutable -Destination $candidateExecutable
    $stagedHash = (Get-FileHash -LiteralPath $stagedExecutable -Algorithm SHA256).Hash
    $candidateHash = (Get-FileHash -LiteralPath $candidateExecutable -Algorithm SHA256).Hash
    if ($candidateHash -cne $stagedHash) { throw 'Adjacent Agent candidate hash verification failed.' }
    $manifest.candidate_agent_sha256 = $candidateHash
    $manifest.phase = 'Prepared'
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest

    $mutationStarted = $true
    $manifest.phase = 'AgentReplacing'
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
    & docker compose --env-file $envFile -p $ComposeProject -f $composeFile stop commercial_license_gateway
    if ($LASTEXITCODE -ne 0) { throw 'Unable to stop the commercial license Gateway.' }
    $gatewayStopped = $true
    Stop-Service -Name $serviceName -Force

    [IO.File]::Replace($candidateExecutable, $installedExecutable, $replaceBackup, $true)
    $agentReplaced = $true
    if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash -cne $manifest.candidate_agent_sha256) {
        throw 'Installed Agent hash does not match the staged candidate.'
    }
    $manifest.phase = 'AgentReplaced'
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
    Start-Service -Name $serviceName
    Wait-AgentListener -ServiceName $serviceName -ListenPort $Port

    $manifest.phase = 'GatewayReplacing'
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
    & docker compose --env-file $envFile -p $ComposeProject -f $composeFile up -d --build --no-deps --force-recreate commercial_license_gateway
    if ($LASTEXITCODE -ne 0) { throw 'Unable to rebuild the commercial license Gateway.' }
    $gatewayStopped = $false
    Wait-GatewayHealth -BaseUri $PublicBaseUri
    $candidateGatewayContainer = (& docker compose --env-file $envFile -p $ComposeProject -f $composeFile ps -q commercial_license_gateway | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($candidateGatewayContainer)) {
        throw 'The rebuilt commercial license Gateway container was not found.'
    }
    $candidateGatewayProject = (& docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' $candidateGatewayContainer | Out-String).Trim()
    $candidateGatewayService = (& docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}}' $candidateGatewayContainer | Out-String).Trim()
    $candidateGatewayImageId = (& docker inspect --format '{{.Image}}' $candidateGatewayContainer | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $candidateGatewayProject -cne $ComposeProject -or
        $candidateGatewayService -cne 'commercial_license_gateway' -or
        [string]::IsNullOrWhiteSpace($candidateGatewayImageId)) {
        throw 'The rebuilt Gateway does not belong to the requested Compose project and service.'
    }
    $manifest.candidate_gateway_image_id = $candidateGatewayImageId
    $manifest.phase = 'GatewayReplaced'
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest

    $liveIdentity = Get-LiveIdentity -BaseUri $PublicBaseUri
    Assert-IdentityMatches -Identity $liveIdentity -ExpectedMachineCode $baselineMachineCode -ExpectedDeviceKey $baselineDeviceKey -Description 'Post-upgrade'
    $pendingLicenseStatus = Get-LicenseStatus -BaseUri $PublicBaseUri
    if ($pendingLicenseStatus.http_status -ne 423 -or [string]$pendingLicenseStatus.state -notin @('invalid', 'locked')) {
        throw 'The component upgrade did not enter the expected license-pending locked state.'
    }

    $manifest.phase = 'AwaitingLicense'
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
    $upgradeSucceeded = $true
    Write-Host 'Component update completed; business authorization is intentionally still locked.'
    Write-Host "Transaction directory: $backupRoot"
    Write-Host "Next: run Finalize-WindowsAgentUpgrade.ps1 with this transaction directory and $resolvedLicensePath."
}
catch {
    $upgradeFailure = $_
    if (-not $mutationStarted) {
        throw
    }
    $rollbackAttempted = $true
    $rollbackErrors = [Collections.Generic.List[string]]::new()
    try {
        & docker compose --env-file $envFile -p $ComposeProject -f $composeFile stop commercial_license_gateway | Out-Null
    }
    catch { $rollbackErrors.Add("Gateway stop: $($_.Exception.Message)") }
    try { Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue }
    catch { $rollbackErrors.Add("Agent stop: $($_.Exception.Message)") }

    if ($agentReplaced -and (Test-Path -LiteralPath $agentBackup -PathType Leaf)) {
        try {
            if ((Get-FileHash -LiteralPath $agentBackup -Algorithm SHA256).Hash -cne $manifest.previous_agent_sha256) {
                throw 'Persistent Agent backup hash does not match the transaction manifest.'
            }
            Copy-Item -LiteralPath $agentBackup -Destination $rollbackCandidate
            if ((Get-FileHash -LiteralPath $rollbackCandidate -Algorithm SHA256).Hash -cne $manifest.previous_agent_sha256) {
                throw 'Adjacent Agent rollback candidate hash verification failed.'
            }
            [IO.File]::Replace($rollbackCandidate, $installedExecutable, $failedExecutable, $true)
            if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash -cne $manifest.previous_agent_sha256) {
                throw 'Restored Agent hash does not match the transaction manifest.'
            }
        }
        catch { $rollbackErrors.Add("Agent rollback: $($_.Exception.Message)") }
    }
    try {
        Start-Service -Name $serviceName -ErrorAction Stop
        Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
    }
    catch { $rollbackErrors.Add("Agent restart: $($_.Exception.Message)") }

    if ($gatewayRollbackImageCreated) {
        try {
            if ((Get-FileHash -LiteralPath $gatewayImageArchive -Algorithm SHA256).Hash -cne $manifest.gateway_archive_sha256) {
                throw 'Gateway image archive hash does not match the transaction manifest.'
            }
            & docker image load --input $gatewayImageArchive | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'docker image load failed' }
            & docker image tag $manifest.previous_gateway_image_id $gatewayImage
            if ($LASTEXITCODE -ne 0) { throw 'docker image tag failed' }
            & docker compose --env-file $envFile -p $ComposeProject -f $composeFile up -d --no-deps --force-recreate commercial_license_gateway
            if ($LASTEXITCODE -ne 0) { throw 'docker compose rollback failed' }
            $gatewayStopped = $false
            Wait-GatewayHealth -BaseUri $PublicBaseUri
            $rollbackIdentity = Get-LiveIdentity -BaseUri $PublicBaseUri
            Assert-IdentityMatches -Identity $rollbackIdentity -ExpectedMachineCode $baselineMachineCode -ExpectedDeviceKey $baselineDeviceKey -Description 'Rollback'
            $rollbackStatus = Get-LicenseStatus -BaseUri $PublicBaseUri
            if ($rollbackStatus.http_status -ne 200 -or [string]$rollbackStatus.state -cne [string]$baselineLicenseStatus.state) {
                throw 'Rollback license status does not match the healthy baseline.'
            }
            Invoke-InternalAuthorizationProbe -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile
        }
        catch { $rollbackErrors.Add("Gateway rollback: $($_.Exception.Message)") }
    }

    if ($rollbackErrors.Count -gt 0) {
        throw "Upgrade failed: $($upgradeFailure.Exception.Message). Rollback was incomplete: $($rollbackErrors -join '; '). Backup: $backupRoot"
    }
    $manifest.phase = 'RolledBack'
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
    throw "Upgrade failed and rollback completed: $($upgradeFailure.Exception.Message). Backup: $backupRoot"
}
finally {
    if (-not $upgradeSucceeded -and -not $rollbackAttempted -and $gatewayStopped) {
        & docker compose --env-file $envFile -p $ComposeProject -f $composeFile up -d --no-deps commercial_license_gateway | Out-Null
    }
    if ($maintenanceLockHeld) {
        $maintenanceMutex.ReleaseMutex()
    }
    $maintenanceMutex.Dispose()
    foreach ($transientFile in @($candidateExecutable, $replaceBackup, $rollbackCandidate, $failedExecutable)) {
        if (Test-Path -LiteralPath $transientFile -PathType Leaf) {
            Remove-Item -LiteralPath $transientFile -Force
        }
    }
    Remove-ExactChildDirectory -Parent $temporaryParent -Child $staging
}
