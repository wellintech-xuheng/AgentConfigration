[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$TransactionDirectory,
    [Parameter(Mandatory)] [string]$LicensePath,
    [Parameter(Mandatory)] [uri]$PublicBaseUri,
    [string]$RepositoryRoot,
    [string]$ComposeProject = 'dify-commercial',
    [int]$Port = 19443
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') { throw 'PowerShell 7.4 or later is required. Run this finalizer with pwsh.' }
if (-not $RepositoryRoot) { $RepositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path }

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this finalizer from an elevated PowerShell window.'
    }
}

function Assert-NoReparsePoint([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Refusing to use a reparse-point path: $Path" }
}

function Test-CanonicalPathEquals([string]$Left, [string]$Right) {
    return [IO.Path]::GetFullPath($Left).TrimEnd('\').Equals(
        [IO.Path]::GetFullPath($Right).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)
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

function Assert-ServiceBinding([string]$ServiceName, [string]$ExpectedExecutable, [string]$ExpectedStateRoot, [int]$ExpectedPort) {
    $definition = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'" -ErrorAction Stop
    $expectedPathName = '"' + [IO.Path]::GetFullPath($ExpectedExecutable) + '"'
    if (-not [string]::Equals($definition.PathName.Trim(), $expectedPathName, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Service $ServiceName does not run the transaction Agent executable."
    }
    $environment = Get-ServiceEnvironment -ServiceName $ServiceName
    foreach ($requiredName in @('COMMERCIAL_LICENSE_STATE_DIR', 'COMMERCIAL_LICENSE_AGENT_SERVER_PFX',
        'COMMERCIAL_LICENSE_AGENT_SERVER_PASSWORD_FILE', 'COMMERCIAL_LICENSE_GATEWAY_CA_CERT', 'COMMERCIAL_LICENSE_AGENT_PORT')) {
        if (-not $environment.ContainsKey($requiredName) -or [string]::IsNullOrWhiteSpace($environment[$requiredName])) {
            throw "Service environment is missing $requiredName."
        }
    }
    if (-not (Test-CanonicalPathEquals $environment['COMMERCIAL_LICENSE_STATE_DIR'] $ExpectedStateRoot)) {
        throw 'The transaction state directory does not match the Windows service environment.'
    }
    if ([int]$environment['COMMERCIAL_LICENSE_AGENT_PORT'] -ne $ExpectedPort) { throw 'The Agent port does not match the Windows service environment.' }
    foreach ($pathName in @('COMMERCIAL_LICENSE_AGENT_SERVER_PFX', 'COMMERCIAL_LICENSE_AGENT_SERVER_PASSWORD_FILE',
        'COMMERCIAL_LICENSE_GATEWAY_CA_CERT')) {
        if (-not (Test-Path -LiteralPath $environment[$pathName] -PathType Leaf)) { throw "Service environment file does not exist: $pathName" }
        Assert-NoReparsePoint -Path $environment[$pathName]
    }
}

function Wait-AgentListener([string]$ServiceName, [int]$ListenPort) {
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds(30)
    do {
        $service = Get-Service -Name $ServiceName -ErrorAction Stop
        $serviceProcess = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'" -ErrorAction Stop
        $listener = Get-NetTCPConnection -State Listen -LocalPort $ListenPort -ErrorAction SilentlyContinue |
            Where-Object { $_.OwningProcess -eq $serviceProcess.ProcessId } | Select-Object -First 1
        if ($service.Status -eq 'Running' -and $serviceProcess.ProcessId -gt 0 -and $null -ne $listener) { return }
        Start-Sleep -Seconds 1
    } while ([DateTimeOffset]::UtcNow -lt $deadline)
    throw "Windows Agent service does not own TCP $ListenPort."
}

function Write-UpgradeManifest([string]$Path, [object]$Manifest) {
    $temporaryPath = "$Path.tmp"
    [IO.File]::WriteAllText($temporaryPath, ($Manifest | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

function Get-VerifiedComposeContainer([string]$EnvFile, [string]$Project, [string]$ComposeFile, [string]$Service) {
    $containerId = (& docker compose --env-file $EnvFile -p $Project -f $ComposeFile ps -q $Service | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($containerId)) { throw "Compose container was not found: $Service" }
    $projectLabel = (& docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' $containerId | Out-String).Trim()
    $serviceLabel = (& docker inspect --format '{{index .Config.Labels "com.docker.compose.service"}}' $containerId | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $projectLabel -cne $Project -or $serviceLabel -cne $Service) {
        throw "Container does not belong to Compose project '$Project' service '$Service'."
    }
    return $containerId
}

function Assert-GatewayCandidate([string]$EnvFile, [string]$Project, [string]$ComposeFile, [object]$Manifest) {
    $containerId = Get-VerifiedComposeContainer -EnvFile $EnvFile -Project $Project -ComposeFile $ComposeFile -Service 'commercial_license_gateway'
    $imageId = (& docker inspect --format '{{.Image}}' $containerId | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $imageId -cne [string]$Manifest.candidate_gateway_image_id) {
        throw 'The local Compose Gateway does not run the preflighted candidate image ID.'
    }
    return $containerId
}

function Invoke-ComposePython([string]$EnvFile, [string]$Project, [string]$ComposeFile, [string]$Python, [byte[]]$InputBytes = [byte[]]::new(0)) {
    $dockerCommand = Get-Command docker -ErrorAction Stop
    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $dockerCommand.Source
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    foreach ($argument in @('compose', '--env-file', $EnvFile, '-p', $Project, '-f', $ComposeFile,
        'exec', '-T', 'api', 'python', '-c', $Python)) { $startInfo.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    if (-not $process.Start()) { throw 'Unable to start the local Compose API probe.' }
    try {
        if ($InputBytes.Length -gt 0) { $process.StandardInput.BaseStream.Write($InputBytes, 0, $InputBytes.Length) }
        $process.StandardInput.Close()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $output = $outputTask.GetAwaiter().GetResult()
        $errorOutput = $errorTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw "Local Compose API probe failed: $errorOutput" }
        return $output
    }
    finally { $process.Dispose() }
}

function Invoke-ComposeGatewayRequest([string]$EnvFile, [string]$Project, [string]$ComposeFile,
    [ValidateSet('/license/status', '/license/upload', '/internal/authorize')] [string]$Path,
    [ValidateSet('GET', 'POST')] [string]$Method = 'GET', [byte[]]$InputBytes = [byte[]]::new(0), [bool]$Internal = $false) {
    $internalLiteral = if ($Internal) { 'True' } else { 'False' }
    $source = @"
import sys, urllib.error, urllib.request
data = sys.stdin.buffer.read() if '$Method' == 'POST' else None
headers = {'Content-Type': 'application/json'}
if ${internalLiteral}:
    headers['X-Commercial-License-Internal'] = '1'
request = urllib.request.Request('http://commercial_license_gateway:8080$Path', data=data, headers=headers, method='$Method')
try:
    response = urllib.request.urlopen(request, timeout=15)
    status, body = response.status, response.read()
except urllib.error.HTTPError as error:
    status, body = error.code, error.read()
sys.stdout.write(str(status) + '\n')
sys.stdout.flush()
sys.stdout.buffer.write(body)
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($source))
    $loader = "import base64;exec(base64.b64decode('$encoded'))"
    $raw = Invoke-ComposePython -EnvFile $EnvFile -Project $Project -ComposeFile $ComposeFile -Python $loader -InputBytes $InputBytes
    $separator = $raw.IndexOf("`n")
    if ($separator -lt 1) { throw 'Local Compose Gateway probe returned an invalid envelope.' }
    return [pscustomobject]@{ StatusCode = [int]$raw.Substring(0, $separator).Trim(); Content = $raw.Substring($separator + 1) }
}

function Get-ComposeLicenseStatus([string]$EnvFile, [string]$Project, [string]$ComposeFile) {
    $response = Invoke-ComposeGatewayRequest -EnvFile $EnvFile -Project $Project -ComposeFile $ComposeFile -Path '/license/status'
    if ($response.StatusCode -notin @(200, 423)) { throw "Local Compose license status returned HTTP $($response.StatusCode)." }
    $payload = $response.Content | ConvertFrom-Json
    $payload | Add-Member -NotePropertyName http_status -NotePropertyValue $response.StatusCode
    return $payload
}

function Test-ExpectedLicense([object]$Status, [object]$Manifest) {
    return $Status.http_status -eq 200 -and [string]$Status.state -ceq 'valid' -and
        [string]$Status.license_id -ceq [string]$Manifest.expected_license_id -and
        [string]$Status.machine_code -ceq [string]$Manifest.baseline_machine_code
}

Assert-Administrator
if ($Port -ne 19443) { throw 'Version 1 fixes the Agent endpoint to TCP 19443.' }
if (-not $PublicBaseUri.IsAbsoluteUri -or -not $PublicBaseUri.IsLoopback -or
    $PublicBaseUri.Scheme -notin @([Uri]::UriSchemeHttp, [Uri]::UriSchemeHttps) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.UserInfo) -or -not [string]::IsNullOrEmpty($PublicBaseUri.Query) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.Fragment) -or $PublicBaseUri.AbsolutePath -ne '/') {
    throw 'PublicBaseUri must be a loopback HTTP(S) origin; it is not used as commit evidence.'
}

$backupParentPath = [IO.Path]::GetFullPath((Join-Path $env:ProgramData 'DifyCommercialLicenseUpgradeBackups'))
$transactionRoot = (Resolve-Path -LiteralPath $TransactionDirectory).Path
if (-not $transactionRoot.StartsWith($backupParentPath.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) -or
    -not (Test-CanonicalPathEquals (Split-Path -Parent $transactionRoot) $backupParentPath)) {
    throw 'TransactionDirectory must be a direct child of the managed upgrade backup root.'
}
Assert-NoReparsePoint -Path $backupParentPath
Assert-NoReparsePoint -Path $transactionRoot
$manifestPath = Join-Path $transactionRoot 'upgrade-transaction.json'
$resolvedLicensePath = (Resolve-Path -LiteralPath $LicensePath).Path
$composeFile = Join-Path $RepositoryRoot 'docker\docker-compose.yaml'
$envFile = Join-Path $RepositoryRoot 'docker\.env'
foreach ($requiredFile in @($manifestPath, $resolvedLicensePath, $composeFile, $envFile)) {
    if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) { throw "Required finalization file does not exist: $requiredFile" }
    Assert-NoReparsePoint -Path $requiredFile
}

$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([int]$manifest.schema_version -ne 1 -or [string]$manifest.phase -notin @('AwaitingLicense', 'ForwardRepairRequired')) {
    throw "Transaction schema or phase does not permit finalization: $($manifest.phase)"
}
foreach ($requiredProperty in @('installed_executable', 'state_root', 'baseline_machine_code', 'candidate_agent_sha256',
    'candidate_gateway_image_id', 'expected_license_id', 'expected_license_sha256')) {
    if ([string]::IsNullOrWhiteSpace([string]$manifest.$requiredProperty)) { throw "Transaction manifest is missing $requiredProperty." }
}
if ((Get-FileHash -LiteralPath $resolvedLicensePath -Algorithm SHA256).Hash -cne [string]$manifest.expected_license_sha256) {
    throw 'Replacement license hash does not match the preflighted transaction license.'
}
$serviceName = 'DifyCommercialLicenseAgent'
$installedExecutable = [IO.Path]::GetFullPath([string]$manifest.installed_executable)
$stateRoot = [IO.Path]::GetFullPath([string]$manifest.state_root)
foreach ($requiredPath in @($installedExecutable, $stateRoot)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) { throw "Required installed path does not exist: $requiredPath" }
    Assert-NoReparsePoint -Path $requiredPath
}
Assert-ServiceBinding -ServiceName $serviceName -ExpectedExecutable $installedExecutable -ExpectedStateRoot $stateRoot -ExpectedPort $Port
if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash -cne [string]$manifest.candidate_agent_sha256) {
    throw 'The installed Agent is not the preflighted candidate binary.'
}

$maintenanceMutex = [Threading.Mutex]::new($false, 'Global\DifyCommercialLicenseMaintenance')
$maintenanceLockHeld = $false
try {
    try { $maintenanceLockHeld = $maintenanceMutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $maintenanceLockHeld = $true }
    if (-not $maintenanceLockHeld) { throw 'Another commercial-license maintenance operation is already running.' }
    Assert-ServiceBinding -ServiceName $serviceName -ExpectedExecutable $installedExecutable -ExpectedStateRoot $stateRoot -ExpectedPort $Port
    if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash -cne [string]$manifest.candidate_agent_sha256) {
        throw 'The installed Agent changed while the maintenance lock was being acquired.'
    }
    Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
    [void](Get-VerifiedComposeContainer -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile -Service 'api')
    [void](Assert-GatewayCandidate -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile -Manifest $manifest)

    $currentStatus = Get-ComposeLicenseStatus -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile
    if (-not (Test-ExpectedLicense -Status $currentStatus -Manifest $manifest)) {
        $licenseBytes = [IO.File]::ReadAllBytes($resolvedLicensePath)
        $uploadResponse = Invoke-ComposeGatewayRequest -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile `
            -Path '/license/upload' -Method 'POST' -InputBytes $licenseBytes
        if ($uploadResponse.StatusCode -ne 204) { throw "Local Compose license upload returned HTTP $($uploadResponse.StatusCode): $($uploadResponse.Content)" }
    }
    $verifiedStatus = Get-ComposeLicenseStatus -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile
    if (-not (Test-ExpectedLicense -Status $verifiedStatus -Manifest $manifest)) { throw 'The local Compose Gateway does not report the preflighted valid license.' }
    $authorization = Invoke-ComposeGatewayRequest -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile `
        -Path '/internal/authorize' -Method 'POST' -Internal $true
    if ($authorization.StatusCode -ne 204 -or $authorization.Content.Length -ne 0) {
        throw 'The local API-to-Gateway business authorization proof was denied or returned a body.'
    }
    [void](Get-VerifiedComposeContainer -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile -Service 'api')
    [void](Assert-GatewayCandidate -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile -Manifest $manifest)
    if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash -cne [string]$manifest.candidate_agent_sha256) {
        throw 'The installed Agent changed before the commit record was written.'
    }
    $manifest.phase = 'Committed'
    $manifest | Add-Member -NotePropertyName completed_at -NotePropertyValue ([DateTimeOffset]::UtcNow.ToString('O')) -Force
    Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
    Write-Host 'Upgrade committed using only the verified local Compose API, Gateway image and candidate Agent.'
}
catch {
    $finalizationFailure = $_
    try {
        $observedStatus = Get-ComposeLicenseStatus -EnvFile $envFile -Project $ComposeProject -ComposeFile $composeFile
        if (Test-ExpectedLicense -Status $observedStatus -Manifest $manifest) {
            $manifest.phase = 'ForwardRepairRequired'
            Write-UpgradeManifest -Path $manifestPath -Manifest $manifest
            throw "The new license is already committed locally; component rollback is unsafe. Complete forward repair. Cause: $($finalizationFailure.Exception.Message)"
        }
    }
    catch { if ([string]$manifest.phase -eq 'ForwardRepairRequired') { throw } }
    throw $finalizationFailure
}
finally {
    if ($maintenanceLockHeld) { $maintenanceMutex.ReleaseMutex() }
    $maintenanceMutex.Dispose()
}
