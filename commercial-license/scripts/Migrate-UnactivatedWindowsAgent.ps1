[CmdletBinding()]
param(
    [string]$RepositoryRoot,
    [string]$StateRoot = (Join-Path $env:ProgramData 'DifyCommercialLicense'),
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'DifyCommercialLicense'),
    [string]$ComposeProject = 'dify-commercial',
    [int]$Port = 19443
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this migration tool with pwsh.'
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

$supportedLegacyAgentSha256 = @(
    '9373388DABA658B324E6661B6B6871814076E3367F5BD0E3E2036C419436F190'
)

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this migration tool from an elevated PowerShell window.'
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

function Set-PrivateDirectoryAcl([string]$Path, [switch]$AllowCurrentUserRead) {
    & icacls.exe $Path /inheritance:r | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Unable to disable inherited ACLs on $Path." }
    & icacls.exe $Path /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Unable to set the private ACL on $Path." }
    if ($AllowCurrentUserRead) {
        $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & icacls.exe $Path /grant "*$currentSid`:(OI)(CI)R" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Unable to grant the current user read access on $Path." }
    }
}

function Set-PrivateFileAcl([string]$Path, [string]$ReaderSid) {
    & icacls.exe $Path /inheritance:r | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Unable to disable inherited ACLs on $Path." }
    & icacls.exe $Path /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' "*$ReaderSid`:R" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Unable to set the private file ACL on $Path." }
}

function Get-MigrationGatewayContainerIds([string]$ProjectName) {
    $ids = @(& docker ps -aq `
        --filter "label=com.docker.compose.project=$ProjectName" `
        --filter 'label=com.docker.compose.service=commercial_license_gateway')
    if ($LASTEXITCODE -ne 0) { throw 'Unable to inspect existing Gateways by Compose labels.' }
    return @($ids | ForEach-Object { ([string]$_).Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
}

function Get-ServiceEnvironmentRaw([string]$ServiceName) {
    $registryPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
    return [string[]]@((Get-ItemProperty -LiteralPath $registryPath -Name Environment -ErrorAction Stop).Environment)
}

function Convert-ServiceEnvironment([string[]]$Entries) {
    $result = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Entries) {
        $separator = $entry.IndexOf('=')
        if ($separator -le 0) { throw "Service environment entry is invalid: $entry" }
        $name = $entry.Substring(0, $separator)
        if ($result.ContainsKey($name)) { throw "Duplicate service environment entry: $name" }
        $result.Add($name, $entry.Substring($separator + 1))
    }
    return $result
}

function Set-ServiceEnvironmentRaw([string]$ServiceName, [string[]]$Entries) {
    New-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName" `
        -Name Environment -PropertyType MultiString -Value $Entries -Force | Out-Null
}

function Get-ReplacedGatewayCaEnvironment([string[]]$Entries, [string]$NewCaPath) {
    $replacementCount = 0
    $updated = foreach ($entry in $Entries) {
        if ($entry.StartsWith('COMMERCIAL_LICENSE_GATEWAY_CA_CERT=', [StringComparison]::OrdinalIgnoreCase)) {
            $replacementCount++
            "COMMERCIAL_LICENSE_GATEWAY_CA_CERT=$NewCaPath"
        }
        else { $entry }
    }
    if ($replacementCount -ne 1) {
        throw 'The service environment must contain exactly one COMMERCIAL_LICENSE_GATEWAY_CA_CERT entry.'
    }
    return [string[]]$updated
}

function Invoke-AgentJson([string]$Executable, [string[]]$Arguments, [string]$StateDirectory) {
    $originalStateEnvironment = $env:COMMERCIAL_LICENSE_STATE_DIR
    try {
        $env:COMMERCIAL_LICENSE_STATE_DIR = $StateDirectory
        $output = & $Executable @Arguments
        if ($LASTEXITCODE -ne 0) { throw "Agent command failed: $($Arguments[0])" }
        return ($output | Out-String | ConvertFrom-Json)
    }
    finally {
        $env:COMMERCIAL_LICENSE_STATE_DIR = $originalStateEnvironment
    }
}

function Get-IdentityValue([object]$Payload, [string]$CamelName, [string]$SnakeName) {
    $property = $Payload.PSObject.Properties[$CamelName]
    if ($null -eq $property) { $property = $Payload.PSObject.Properties[$SnakeName] }
    if ($null -eq $property -or [string]::IsNullOrWhiteSpace([string]$property.Value)) {
        throw "Identity response is missing $CamelName."
    }
    return [string]$property.Value
}

function Assert-IdentityMatches([object]$Identity, [string]$MachineCode, [string]$DeviceKey, [string]$Description) {
    if ((Get-IdentityValue $Identity 'machineCode' 'machine_code') -cne $MachineCode -or
        (Get-IdentityValue $Identity 'devicePublicKey' 'device_public_key') -cne $DeviceKey) {
        throw "$Description machine identity does not match the original installation."
    }
}

function Get-StateInventory([string]$Root) {
    Assert-NoReparsePoint -Path $Root
    foreach ($directory in @(Get-ChildItem -LiteralPath $Root -Directory -Recurse -Force)) {
        Assert-NoReparsePoint -Path $directory.FullName
    }
    return @(
        Get-ChildItem -LiteralPath $Root -File -Recurse -Force |
            Sort-Object FullName |
            ForEach-Object {
                if (($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    throw "State inventory refuses a reparse-point file: $($_.FullName)"
                }
                [ordered]@{
                    path = [IO.Path]::GetRelativePath($Root, $_.FullName)
                    length = $_.Length
                    sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                }
            }
    )
}

function Test-InventoryEquals([object[]]$Left, [object[]]$Right) {
    return (($Left | ConvertTo-Json -Depth 4 -Compress) -ceq ($Right | ConvertTo-Json -Depth 4 -Compress))
}

function Wait-AgentListener([string]$ServiceName, [int]$ListenPort) {
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds(30)
    do {
        $service = Get-Service -Name $ServiceName -ErrorAction Stop
        $definition = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'" -ErrorAction Stop
        $listener = Get-NetTCPConnection -State Listen -LocalPort $ListenPort -ErrorAction SilentlyContinue |
            Where-Object { $_.OwningProcess -eq $definition.ProcessId } |
            Select-Object -First 1
        if ($service.Status -eq 'Running' -and $definition.ProcessId -gt 0 -and $null -ne $listener) { return }
        Start-Sleep -Seconds 1
    } while ([DateTimeOffset]::UtcNow -lt $deadline)
    throw "Windows Agent service does not own TCP $ListenPort."
}

function Write-MigrationManifest([string]$Path, [object]$Manifest) {
    $temporaryPath = "$Path.tmp"
    [IO.File]::WriteAllText(
        $temporaryPath,
        ($Manifest | ConvertTo-Json -Depth 12),
        [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

function Test-ClientAuthEku([Security.Cryptography.X509Certificates.X509Certificate2]$Certificate) {
    foreach ($extension in $Certificate.Extensions) {
        if ($extension -is [Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]) {
            return @($extension.EnhancedKeyUsages | Where-Object { $_.Value -ceq '1.3.6.1.5.5.7.3.2' }).Count -eq 1
        }
    }
    return $false
}

function Assert-CertificateSet(
    [string]$CaPath,
    [string]$GatewayPfxPath,
    [string]$GatewayPasswordPath,
    [string]$ServerPfxPath,
    [string]$ServerPasswordPath
) {
    $gatewayPassword = [IO.File]::ReadAllText($GatewayPasswordPath).TrimEnd("`r", "`n")
    $serverPassword = [IO.File]::ReadAllText($ServerPasswordPath).TrimEnd("`r", "`n")
    $flags = [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
    $ca = [Security.Cryptography.X509Certificates.X509Certificate2]::new($CaPath)
    $gateway = [Security.Cryptography.X509Certificates.X509Certificate2]::new($GatewayPfxPath, $gatewayPassword, $flags)
    $server = [Security.Cryptography.X509Certificates.X509Certificate2]::new($ServerPfxPath, $serverPassword, $flags)
    try {
        if (-not $gateway.HasPrivateKey -or -not $server.HasPrivateKey) {
            throw 'The Agent/Gateway certificate set must include both private keys.'
        }
        if (-not (Test-ClientAuthEku -Certificate $gateway)) {
            throw 'The Gateway certificate does not contain the required client-auth EKU.'
        }
        foreach ($leaf in @($gateway, $server)) {
            $chain = [Security.Cryptography.X509Certificates.X509Chain]::new()
            try {
                $chain.ChainPolicy.TrustMode = [Security.Cryptography.X509Certificates.X509ChainTrustMode]::CustomRootTrust
                $chain.ChainPolicy.CustomTrustStore.Add($ca)
                $chain.ChainPolicy.RevocationMode = [Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
                if (-not $chain.Build($leaf)) { throw 'An Agent/Gateway certificate chain did not validate against the configured CA.' }
                $root = $chain.ChainElements[$chain.ChainElements.Count - 1].Certificate
                if ($root.Thumbprint -cne $ca.Thumbprint) { throw 'An Agent/Gateway certificate chain terminates at an unexpected CA.' }
            }
            finally { $chain.Dispose() }
        }
    }
    finally {
        $server.Dispose()
        $gateway.Dispose()
        $ca.Dispose()
    }
}

Assert-Administrator
if ($Port -ne 19443) { throw 'Version 1 fixes the Agent endpoint to TCP 19443.' }

$serviceName = 'DifyCommercialLicenseAgent'
$service = Get-Service -Name $serviceName -ErrorAction Stop
if ($service.Status -ne 'Running') { throw "Service $serviceName must be running before migration." }
$serviceRegistryPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName"
$originalServiceStartValue = [int](Get-ItemProperty -LiteralPath $serviceRegistryPath -Name Start -ErrorAction Stop).Start
if ($originalServiceStartValue -notin @(2, 3)) {
    throw 'The legacy Agent service must use Automatic or Manual startup before migration.'
}
$secretReaderSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

$installedExecutable = Join-Path $InstallRoot 'CommercialLicense.WindowsAgent.Host.exe'
$payloadRoot = Join-Path $RepositoryRoot 'payload\windows-agent'
$targetSecretsRoot = Join-Path $RepositoryRoot 'docker\volumes\commercial-license'
foreach ($requiredPath in @($RepositoryRoot, $StateRoot, $InstallRoot, $installedExecutable, (Split-Path -Parent $targetSecretsRoot))) {
    if (-not (Test-Path -LiteralPath $requiredPath)) { throw "Required migration path does not exist: $requiredPath" }
    Assert-NoReparsePoint -Path $requiredPath
}
$targetSecretsRootPreexisting = Test-Path -LiteralPath $targetSecretsRoot -PathType Container
if ((Test-Path -LiteralPath $targetSecretsRoot) -and -not $targetSecretsRootPreexisting) {
    throw "Migration secret target exists but is not a directory: $targetSecretsRoot"
}
if ($targetSecretsRootPreexisting) { Assert-NoReparsePoint -Path $targetSecretsRoot }

$definition = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop
$expectedPathName = '"' + [IO.Path]::GetFullPath($installedExecutable) + '"'
if (-not [string]::Equals($definition.PathName.Trim(), $expectedPathName, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The Windows service executable path does not match the supported installation path.'
}
$originalEnvironment = Get-ServiceEnvironmentRaw -ServiceName $serviceName
$environment = Convert-ServiceEnvironment -Entries $originalEnvironment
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
if (-not (Test-CanonicalPathEquals $environment['COMMERCIAL_LICENSE_STATE_DIR'] $StateRoot)) {
    throw 'The requested state directory does not match the Windows service environment.'
}
if ([int]$environment['COMMERCIAL_LICENSE_AGENT_PORT'] -ne $Port) {
    throw 'The requested Agent port does not match the Windows service environment.'
}

$sourceCaPath = [IO.Path]::GetFullPath($environment['COMMERCIAL_LICENSE_GATEWAY_CA_CERT'])
$sourceSecretsRoot = Split-Path -Parent $sourceCaPath
$sourceGatewayPfxPath = Join-Path $sourceSecretsRoot 'gateway-client.pfx'
$sourceGatewayPasswordPath = Join-Path $sourceSecretsRoot 'gateway-client-password'
$serverPfxPath = [IO.Path]::GetFullPath($environment['COMMERCIAL_LICENSE_AGENT_SERVER_PFX'])
$serverPasswordPath = [IO.Path]::GetFullPath($environment['COMMERCIAL_LICENSE_AGENT_SERVER_PASSWORD_FILE'])
foreach ($sourcePath in @($sourceSecretsRoot, $sourceCaPath, $sourceGatewayPfxPath, $sourceGatewayPasswordPath, $serverPfxPath, $serverPasswordPath)) {
    if (-not (Test-Path -LiteralPath $sourcePath)) { throw "Required legacy certificate path does not exist: $sourcePath" }
    Assert-NoReparsePoint -Path $sourcePath
}
if (Test-CanonicalPathEquals $sourceSecretsRoot $targetSecretsRoot) {
    throw 'The service already references this repository. Use the normal deployment path instead of migration.'
}

$targetCaPath = Join-Path $targetSecretsRoot 'agent-ca.cer'
$targetGatewayPfxPath = Join-Path $targetSecretsRoot 'gateway-client.pfx'
$targetGatewayPasswordPath = Join-Path $targetSecretsRoot 'gateway-client-password'
foreach ($targetPath in @($targetCaPath, $targetGatewayPfxPath, $targetGatewayPasswordPath)) {
    if (Test-Path -LiteralPath $targetPath) { throw "Migration target already exists and will not be overwritten: $targetPath" }
}

$legacyAgentSha256 = (Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash.ToUpperInvariant()
if ($supportedLegacyAgentSha256 -cnotcontains $legacyAgentSha256) {
    throw "Installed Agent SHA-256 is not an approved legacy build: $legacyAgentSha256"
}
Assert-CertificateSet -CaPath $sourceCaPath -GatewayPfxPath $sourceGatewayPfxPath `
    -GatewayPasswordPath $sourceGatewayPasswordPath -ServerPfxPath $serverPfxPath `
    -ServerPasswordPath $serverPasswordPath

$temporaryParent = [IO.Path]::GetTempPath()
$staging = Join-Path $temporaryParent ('dify-commercial-unactivated-migration-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $staging | Out-Null
$candidateExecutable = $null
$transactionRoot = $null
$manifestPath = $null
$manifest = $null
$componentMutationStarted = $false
$serviceQuiesced = $false
$maintenanceMutex = $null
$maintenanceLockHeld = $false
try {
    $candidateExecutable = Copy-ValidatedWindowsAgentPayload -PayloadRoot $payloadRoot -StagingRoot $staging
    $candidateAgentSha256 = (Get-FileHash -LiteralPath $candidateExecutable -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($candidateAgentSha256 -ceq $legacyAgentSha256) { throw 'The release payload is not newer than the approved legacy Agent.' }

    $baselineIdentity = Invoke-AgentJson -Executable $installedExecutable -Arguments @('request') -StateDirectory $StateRoot
    $baselineMachineCode = Get-IdentityValue $baselineIdentity 'machineCode' 'machine_code'
    $baselineDeviceKey = Get-IdentityValue $baselineIdentity 'devicePublicKey' 'device_public_key'
    $migrationStatus = Invoke-AgentJson -Executable $candidateExecutable -Arguments @('migration-status') -StateDirectory $StateRoot
    Assert-IdentityMatches -Identity $migrationStatus -MachineCode $baselineMachineCode -DeviceKey $baselineDeviceKey -Description 'Candidate'
    if ([int]$migrationStatus.migration_status_version -ne 1 -or
        [string]$migrationStatus.activation_history_phase -cne 'provisioned' -or
        $migrationStatus.license_present -ne $false -or
        $migrationStatus.activation_present -ne $false -or
        $migrationStatus.trusted_time_present -ne $false) {
        throw 'The protected Agent state is not a clean never-activated installation. Use the supported activated-upgrade or recovery path.'
    }
    $baselineStateInventory = @(Get-StateInventory -Root $StateRoot)

    $maintenanceMutex = [Threading.Mutex]::new($false, 'Global\DifyCommercialLicenseMaintenance')
    try { $maintenanceLockHeld = $maintenanceMutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $maintenanceLockHeld = $true }
    if (-not $maintenanceLockHeld) { throw 'Another commercial-license maintenance operation is already running.' }

    if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash.ToUpperInvariant() -cne $legacyAgentSha256) {
        throw 'The installed Agent changed while the maintenance lock was being acquired.'
    }
    if (((Get-ServiceEnvironmentRaw -ServiceName $serviceName) | ConvertTo-Json -Compress) -cne
        ($originalEnvironment | ConvertTo-Json -Compress)) {
        throw 'The service environment changed while the maintenance lock was being acquired.'
    }
    if (@(Get-MigrationGatewayContainerIds -ProjectName $ComposeProject).Count -ne 0) {
        throw 'The migration project must not already contain a commercial license Gateway.'
    }

    $backupParent = Join-Path $env:ProgramData 'DifyCommercialLicenseMigrationBackups'
    New-Item -ItemType Directory -Path $backupParent -Force | Out-Null
    Assert-NoReparsePoint -Path $backupParent
    Set-PrivateDirectoryAcl -Path $backupParent
    $transactionRoot = Join-Path $backupParent ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $transactionRoot | Out-Null
    Set-PrivateDirectoryAcl -Path $transactionRoot
    $manifestPath = Join-Path $transactionRoot 'unactivated-migration-transaction.json'
    $previousAgentBackup = Join-Path $transactionRoot 'CommercialLicense.WindowsAgent.Host.previous.exe'
    Copy-Item -LiteralPath $installedExecutable -Destination $previousAgentBackup
    if ((Get-FileHash -LiteralPath $previousAgentBackup -Algorithm SHA256).Hash.ToUpperInvariant() -cne $legacyAgentSha256) {
        throw 'The persistent previous-Agent backup failed SHA-256 verification.'
    }

    $operationId = [guid]::NewGuid().ToString('N')
    $migrationFirewallRuleName = "DifyCommercialLicenseMigration-$operationId"
    $secretRecords = @(
        [ordered]@{ name = 'agent-ca.cer'; source = $sourceCaPath; target = $targetCaPath; temporary = "$targetCaPath.migration-$operationId.tmp"; sha256 = (Get-FileHash -LiteralPath $sourceCaPath -Algorithm SHA256).Hash.ToUpperInvariant() },
        [ordered]@{ name = 'gateway-client.pfx'; source = $sourceGatewayPfxPath; target = $targetGatewayPfxPath; temporary = "$targetGatewayPfxPath.migration-$operationId.tmp"; sha256 = (Get-FileHash -LiteralPath $sourceGatewayPfxPath -Algorithm SHA256).Hash.ToUpperInvariant() },
        [ordered]@{ name = 'gateway-client-password'; source = $sourceGatewayPasswordPath; target = $targetGatewayPasswordPath; temporary = "$targetGatewayPasswordPath.migration-$operationId.tmp"; sha256 = (Get-FileHash -LiteralPath $sourceGatewayPasswordPath -Algorithm SHA256).Hash.ToUpperInvariant() }
    )
    $manifest = [ordered]@{
        schema_version = 1
        phase = 'Prepared'
        created_at = [DateTimeOffset]::UtcNow.ToString('O')
        compose_project = $ComposeProject
        repository_root = [IO.Path]::GetFullPath($RepositoryRoot)
        installed_executable = [IO.Path]::GetFullPath($installedExecutable)
        state_root = [IO.Path]::GetFullPath($StateRoot)
        service_name = $serviceName
        service_was_running = $true
        original_service_start_value = $originalServiceStartValue
        secret_reader_sid = $secretReaderSid
        migration_firewall_rule_name = $migrationFirewallRuleName
        original_service_environment = [string[]]$originalEnvironment
        baseline_machine_code = $baselineMachineCode
        baseline_device_public_key = $baselineDeviceKey
        baseline_state_inventory = $baselineStateInventory
        target_secrets_root_preexisting = $targetSecretsRootPreexisting
        original_target_secrets_acl_sddl = if ($targetSecretsRootPreexisting) { (Get-Acl -LiteralPath $targetSecretsRoot).Sddl } else { $null }
        previous_agent_backup = $previousAgentBackup
        previous_agent_sha256 = $legacyAgentSha256
        candidate_agent_sha256 = $candidateAgentSha256
        secrets = $secretRecords
        committed_at = $null
        gateway_container_id = $null
        gateway_image_id = $null
        rolled_back_at = $null
        aborted_at = $null
        commit_recorded_at = $null
    }
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest

    Stop-Service -Name $serviceName -Force
    $serviceQuiesced = $true
    $manifest.phase = 'AgentQuiesced'
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest

    if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash.ToUpperInvariant() -cne $legacyAgentSha256) {
        throw 'The installed Agent changed before the service was quiesced.'
    }
    if (((Get-ServiceEnvironmentRaw -ServiceName $serviceName) | ConvertTo-Json -Compress) -cne
        ($originalEnvironment | ConvertTo-Json -Compress)) {
        throw 'The service environment changed before the service was quiesced.'
    }
    $offlineMigrationStatus = Invoke-AgentJson -Executable $candidateExecutable -Arguments @('migration-status') -StateDirectory $StateRoot
    Assert-IdentityMatches -Identity $offlineMigrationStatus -MachineCode $baselineMachineCode -DeviceKey $baselineDeviceKey -Description 'Offline candidate'
    if ([int]$offlineMigrationStatus.migration_status_version -ne 1 -or
        [string]$offlineMigrationStatus.activation_history_phase -cne 'provisioned' -or
        $offlineMigrationStatus.license_present -ne $false -or
        $offlineMigrationStatus.activation_present -ne $false -or
        $offlineMigrationStatus.trusted_time_present -ne $false -or
        -not (Test-InventoryEquals -Left $baselineStateInventory -Right @(Get-StateInventory -Root $StateRoot))) {
        throw 'The protected Agent state changed before the service was quiesced.'
    }
    foreach ($record in $secretRecords) {
        if (-not (Test-Path -LiteralPath $record.source -PathType Leaf) -or
            (Get-FileHash -LiteralPath $record.source -Algorithm SHA256).Hash.ToUpperInvariant() -cne $record.sha256) {
            throw "Legacy certificate source changed before component mutation: $($record.name)"
        }
    }

    if (-not $targetSecretsRootPreexisting) {
        New-Item -ItemType Directory -Path $targetSecretsRoot | Out-Null
        Assert-NoReparsePoint -Path $targetSecretsRoot
    }
    $componentMutationStarted = $true
    Set-PrivateDirectoryAcl -Path $targetSecretsRoot -AllowCurrentUserRead

    foreach ($record in $secretRecords) {
        Copy-Item -LiteralPath $record.source -Destination $record.temporary
        if ((Get-FileHash -LiteralPath $record.temporary -Algorithm SHA256).Hash.ToUpperInvariant() -cne $record.sha256) {
            throw "Staged certificate file failed SHA-256 verification: $($record.name)"
        }
        Move-Item -LiteralPath $record.temporary -Destination $record.target
        Set-PrivateFileAcl -Path $record.target -ReaderSid $secretReaderSid
    }
    Assert-CertificateSet -CaPath $targetCaPath -GatewayPfxPath $targetGatewayPfxPath `
        -GatewayPasswordPath $targetGatewayPasswordPath -ServerPfxPath $serverPfxPath `
        -ServerPasswordPath $serverPasswordPath
    $manifest.phase = 'CertificatesPublished'
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest

    $installCandidate = Join-Path $InstallRoot ".CommercialLicense.WindowsAgent.Host.migration-$operationId.exe"
    $replaceBackup = Join-Path $InstallRoot ".CommercialLicense.WindowsAgent.Host.replace-backup-$operationId.exe"
    Copy-Item -LiteralPath $candidateExecutable -Destination $installCandidate
    if ((Get-FileHash -LiteralPath $installCandidate -Algorithm SHA256).Hash.ToUpperInvariant() -cne $candidateAgentSha256) {
        throw 'The install-volume Agent candidate failed SHA-256 verification.'
    }
    $manifest.phase = 'AgentReplacing'
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest
    [IO.File]::Replace($installCandidate, $installedExecutable, $replaceBackup, $true)
    if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash.ToUpperInvariant() -cne $candidateAgentSha256) {
        throw 'The installed replacement Agent failed SHA-256 verification.'
    }
    Remove-Item -LiteralPath $replaceBackup -Force
    $manifest.phase = 'AgentReplaced'
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest

    $updatedEnvironment = Get-ReplacedGatewayCaEnvironment -Entries $originalEnvironment -NewCaPath $targetCaPath
    $manifest.phase = 'ServiceEnvironmentUpdating'
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest
    Set-ServiceEnvironmentRaw -ServiceName $serviceName -Entries $updatedEnvironment
    $manifest.phase = 'ServiceEnvironmentUpdated'
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest

    Start-Service -Name $serviceName
    Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
    $liveEnvironment = Convert-ServiceEnvironment -Entries (Get-ServiceEnvironmentRaw -ServiceName $serviceName)
    if (-not (Test-CanonicalPathEquals $liveEnvironment['COMMERCIAL_LICENSE_GATEWAY_CA_CERT'] $targetCaPath)) {
        throw 'The restarted service does not reference the migrated CA path.'
    }
    $postIdentity = Invoke-AgentJson -Executable $installedExecutable -Arguments @('request') -StateDirectory $StateRoot
    Assert-IdentityMatches -Identity $postIdentity -MachineCode $baselineMachineCode -DeviceKey $baselineDeviceKey -Description 'Migrated Agent'
    $postStatus = Invoke-AgentJson -Executable $installedExecutable -Arguments @('migration-status') -StateDirectory $StateRoot
    if ([string]$postStatus.activation_history_phase -cne 'provisioned' -or
        $postStatus.license_present -ne $false -or $postStatus.activation_present -ne $false -or
        $postStatus.trusted_time_present -ne $false) {
        throw 'The Agent state changed during migration.'
    }
    if (-not (Test-InventoryEquals -Left $baselineStateInventory -Right @(Get-StateInventory -Root $StateRoot))) {
        throw 'The protected Agent state inventory changed during migration.'
    }

    $manifest.phase = 'AwaitingGatewayProof'
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest
    $transactionPointerPath = Join-Path $RepositoryRoot 'unactivated-migration-transaction.txt'
    [IO.File]::WriteAllText($transactionPointerPath, $transactionRoot + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    Write-Host 'Windows Agent and mTLS files migrated without changing the machine identity.'
    Write-Host "Transaction directory: $transactionRoot"
    Write-Host "Transaction pointer: $transactionPointerPath"
    Write-Host 'Next: prepare/start the new Compose deployment, then run Finalize-UnactivatedWindowsAgentMigration.ps1.'
}
catch {
    $migrationError = $_
    if (-not $componentMutationStarted -and $serviceQuiesced -and $null -ne $manifest -and $null -ne $manifestPath) {
        try {
            Start-Service -Name $serviceName
            Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
            $manifest.phase = 'AbortedStateChanged'
            $manifest.aborted_at = [DateTimeOffset]::UtcNow.ToString('O')
            Write-MigrationManifest -Path $manifestPath -Manifest $manifest
        }
        catch {
            $manifest.phase = 'RecoveryRequired'
            Write-MigrationManifest -Path $manifestPath -Manifest $manifest
            throw "Migration was aborted before component mutation, but the legacy service could not be restarted. Transaction: $transactionRoot"
        }
    }
    if ($componentMutationStarted -and $null -ne $manifest -and $null -ne $manifestPath) {
        try {
            Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
            if ((Get-FileHash -LiteralPath $manifest.previous_agent_backup -Algorithm SHA256).Hash.ToUpperInvariant() -cne $manifest.previous_agent_sha256) {
                throw 'The previous-Agent rollback backup failed authentication.'
            }
            $rollbackCandidate = Join-Path $InstallRoot ('.CommercialLicense.WindowsAgent.Host.rollback-' + [guid]::NewGuid().ToString('N') + '.exe')
            $rollbackReplaceBackup = "$rollbackCandidate.failed"
            Copy-Item -LiteralPath $manifest.previous_agent_backup -Destination $rollbackCandidate
            if ((Get-FileHash -LiteralPath $rollbackCandidate -Algorithm SHA256).Hash.ToUpperInvariant() -cne $manifest.previous_agent_sha256) {
                throw 'The copied rollback candidate failed SHA-256 verification.'
            }
            [IO.File]::Replace($rollbackCandidate, $installedExecutable, $rollbackReplaceBackup, $true)
            Remove-Item -LiteralPath $rollbackReplaceBackup -Force
            if ((Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash.ToUpperInvariant() -cne $manifest.previous_agent_sha256) {
                throw 'The restored Agent failed SHA-256 verification.'
            }
            Set-ServiceEnvironmentRaw -ServiceName $serviceName -Entries ([string[]]$manifest.original_service_environment)
            foreach ($record in $manifest.secrets) {
                if (Test-Path -LiteralPath $record.temporary -PathType Leaf) {
                    if ((Get-FileHash -LiteralPath $record.temporary -Algorithm SHA256).Hash.ToUpperInvariant() -cne $record.sha256) {
                        throw "Refusing to remove an unauthenticated migration temporary file: $($record.temporary)"
                    }
                    Remove-Item -LiteralPath $record.temporary -Force
                }
                if (Test-Path -LiteralPath $record.target -PathType Leaf) {
                    if ((Get-FileHash -LiteralPath $record.target -Algorithm SHA256).Hash.ToUpperInvariant() -cne $record.sha256) {
                        throw "Refusing to remove an unauthenticated migration target: $($record.target)"
                    }
                    Remove-Item -LiteralPath $record.target -Force
                }
            }
            if ($manifest.target_secrets_root_preexisting) {
                $targetAcl = [Security.AccessControl.DirectorySecurity]::new()
                $targetAcl.SetSecurityDescriptorSddlForm([string]$manifest.original_target_secrets_acl_sddl)
                Set-Acl -LiteralPath $targetSecretsRoot -AclObject $targetAcl
            }
            elseif (Test-Path -LiteralPath $targetSecretsRoot -PathType Container) {
                if (@(Get-ChildItem -LiteralPath $targetSecretsRoot -Force).Count -ne 0) {
                    throw 'The transaction-created secret directory is not empty after rollback.'
                }
                Remove-Item -LiteralPath $targetSecretsRoot
            }
            Start-Service -Name $serviceName
            Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
            $restoredIdentity = Invoke-AgentJson -Executable $installedExecutable -Arguments @('request') -StateDirectory $StateRoot
            Assert-IdentityMatches -Identity $restoredIdentity -MachineCode $manifest.baseline_machine_code `
                -DeviceKey $manifest.baseline_device_public_key -Description 'Rolled-back Agent'
            if (-not (Test-InventoryEquals -Left @($manifest.baseline_state_inventory) -Right @(Get-StateInventory -Root $StateRoot))) {
                throw 'The protected Agent state inventory does not match after rollback.'
            }
            $manifest.phase = 'RolledBack'
            Write-MigrationManifest -Path $manifestPath -Manifest $manifest
        }
        catch {
            $rollbackError = $_
            $manifest.phase = 'RecoveryRequired'
            Write-MigrationManifest -Path $manifestPath -Manifest $manifest
            throw "Migration failed: $($migrationError.Exception.Message) Rollback also failed: $($rollbackError.Exception.Message) Transaction: $transactionRoot"
        }
    }
    throw $migrationError
}
finally {
    if ($maintenanceLockHeld) { $maintenanceMutex.ReleaseMutex() }
    if ($null -ne $maintenanceMutex) { $maintenanceMutex.Dispose() }
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
}
