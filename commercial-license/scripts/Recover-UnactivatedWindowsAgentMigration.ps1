[CmdletBinding()]
param(
    [string]$TransactionRoot,
    [string]$RepositoryRoot,
    [string]$ComposeProject,
    [int]$Port = 19443
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this migration recovery tool with pwsh.'
}

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this migration recovery tool from an elevated PowerShell window.'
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

function Convert-DockerMountSourceToWindowsPath([string]$Source) {
    if ([IO.Path]::IsPathRooted($Source) -and $Source -match '^[A-Za-z]:[\\/]') {
        return [IO.Path]::GetFullPath($Source)
    }
    $match = [regex]::Match($Source, '^/(?:run/desktop/mnt/host|host_mnt|mnt)/(?<drive>[A-Za-z])/(?<rest>.*)$')
    if (-not $match.Success) { throw "Unsupported Docker Desktop bind-mount source format: $Source" }
    return [IO.Path]::GetFullPath($match.Groups['drive'].Value.ToUpperInvariant() + ':\' +
        $match.Groups['rest'].Value.Replace('/', '\'))
}

function Assert-PrivateSecretFileAcl([string]$Path, [string]$ReaderSid) {
    [void][Security.Principal.SecurityIdentifier]::new($ReaderSid)
    $acl = Get-Acl -LiteralPath $Path
    if (-not $acl.AreAccessRulesProtected) { throw "Migrated secret file still inherits ACLs: $Path" }
    $rules = @($acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]))
    foreach ($required in @(
        [pscustomobject]@{ Sid = 'S-1-5-18'; Rights = [Security.AccessControl.FileSystemRights]::FullControl },
        [pscustomobject]@{ Sid = 'S-1-5-32-544'; Rights = [Security.AccessControl.FileSystemRights]::FullControl },
        [pscustomobject]@{ Sid = $ReaderSid; Rights = [Security.AccessControl.FileSystemRights]::Read }
    )) {
        if (@($rules | Where-Object {
            $_.IdentityReference.Value -ceq $required.Sid -and
            $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            ($_.FileSystemRights -band $required.Rights) -eq $required.Rights
        }).Count -eq 0) { throw "Migrated secret ACL is missing required access for $($required.Sid): $Path" }
    }
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            $rule.IdentityReference.Value -notin @('S-1-5-18', 'S-1-5-32-544', $ReaderSid)) {
            throw "Migrated secret ACL grants access to an unexpected principal: $Path"
        }
    }
}

function Set-ServiceEnvironmentRaw([string]$ServiceName, [string[]]$Entries) {
    New-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName" `
        -Name Environment -PropertyType MultiString -Value $Entries -Force | Out-Null
}

function Set-ServiceStartValue([string]$ServiceName, [int]$Value) {
    if ($Value -notin @(2, 3, 4)) { throw "Unsupported Windows service Start value: $Value" }
    $path = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
    Set-ItemProperty -LiteralPath $path -Name Start -Value $Value -Type DWord
    if ([int](Get-ItemProperty -LiteralPath $path -Name Start).Start -ne $Value) {
        throw "Windows service startup value did not persist: $ServiceName"
    }
}

function Disable-MigrationFirewallGate([string]$RuleName) {
    $rules = @(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue)
    if ($rules.Count -gt 1) { throw 'The migration firewall gate is duplicated.' }
    if ($rules.Count -eq 1) { $rules[0] | Remove-NetFirewallRule }
    if (@(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue).Count -ne 0) {
        throw 'The migration firewall gate could not be removed.'
    }
}

function Get-ServiceEnvironmentRaw([string]$ServiceName) {
    return [string[]]@((Get-ItemProperty `
        -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName" `
        -Name Environment -ErrorAction Stop).Environment)
}

function Get-ReplacedGatewayCaEnvironment([string[]]$Entries, [string]$NewCaPath) {
    $count = 0
    $updated = foreach ($entry in $Entries) {
        if ($entry.StartsWith('COMMERCIAL_LICENSE_GATEWAY_CA_CERT=', [StringComparison]::OrdinalIgnoreCase)) {
            $count++
            "COMMERCIAL_LICENSE_GATEWAY_CA_CERT=$NewCaPath"
        }
        else { $entry }
    }
    if ($count -ne 1) { throw 'The original service environment has an invalid Gateway CA entry count.' }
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
    finally { $env:COMMERCIAL_LICENSE_STATE_DIR = $originalStateEnvironment }
}

function Get-IdentityValue([object]$Payload, [string]$CamelName, [string]$SnakeName) {
    $property = $Payload.PSObject.Properties[$CamelName]
    if ($null -eq $property) { $property = $Payload.PSObject.Properties[$SnakeName] }
    if ($null -eq $property -or [string]::IsNullOrWhiteSpace([string]$property.Value)) {
        throw "Identity response is missing $CamelName."
    }
    return [string]$property.Value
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
    [IO.File]::WriteAllText($temporaryPath, ($Manifest | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

function Get-MigrationGatewayContainerIds([string]$ProjectName) {
    $ids = @(& docker ps -aq `
        --filter "label=com.docker.compose.project=$ProjectName" `
        --filter 'label=com.docker.compose.service=commercial_license_gateway')
    if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate the migration Gateway by Compose labels.' }
    return @($ids | ForEach-Object { ([string]$_).Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
}

Assert-Administrator
if ($Port -ne 19443) { throw 'Version 1 fixes the Agent endpoint to TCP 19443.' }
if (-not $RepositoryRoot) {
    $RepositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
}
if (-not $TransactionRoot) {
    $transactionPointerPath = Join-Path $RepositoryRoot 'unactivated-migration-transaction.txt'
    if (-not (Test-Path -LiteralPath $transactionPointerPath -PathType Leaf)) {
        throw "Migration transaction pointer not found: $transactionPointerPath"
    }
    $TransactionRoot = [IO.File]::ReadAllText($transactionPointerPath).Trim()
}
$managedRoot = Join-Path $env:ProgramData 'DifyCommercialLicenseMigrationBackups'
$resolvedManagedRoot = (Resolve-Path -LiteralPath $managedRoot).Path
$resolvedTransactionRoot = (Resolve-Path -LiteralPath $TransactionRoot).Path
Assert-NoReparsePoint -Path $resolvedManagedRoot
Assert-NoReparsePoint -Path $resolvedTransactionRoot
if (-not (Test-CanonicalPathEquals (Split-Path -Parent $resolvedTransactionRoot) $resolvedManagedRoot)) {
    throw 'TransactionRoot must be a direct child of the managed migration backup directory.'
}
$manifestPath = Join-Path $resolvedTransactionRoot 'unactivated-migration-transaction.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([int]$manifest.schema_version -ne 1) { throw 'Unsupported unactivated-migration transaction schema.' }
$recoverablePhases = @(
    'Prepared',
    'AgentQuiesced',
    'CertificatesPublished',
    'AgentReplacing',
    'AgentReplaced',
    'ServiceEnvironmentUpdating',
    'ServiceEnvironmentUpdated',
    'AwaitingGatewayProof',
    'RecoveryInProgress',
    'RecoveryRequired',
    'CommitRecorded',
    'CommitRepairRequired'
)
if ([string]$manifest.phase -notin $recoverablePhases) {
    throw "Transaction phase cannot be rolled back: $($manifest.phase)"
}
$forwardRepairMode = [string]$manifest.phase -in @('CommitRecorded', 'CommitRepairRequired')
if (-not (Test-CanonicalPathEquals $RepositoryRoot ([string]$manifest.repository_root))) {
    throw 'The recovery repository root does not match the migration transaction.'
}
$transactionComposeProject = [string]$manifest.compose_project
if ([string]::IsNullOrWhiteSpace($transactionComposeProject)) { throw 'The migration transaction does not contain a Compose project.' }
if (-not [string]::IsNullOrWhiteSpace($ComposeProject) -and $ComposeProject -cne $transactionComposeProject) {
    throw 'ComposeProject does not match the migration transaction.'
}
if (-not (Test-Path -LiteralPath $manifest.previous_agent_backup -PathType Leaf) -or
    (Get-FileHash -LiteralPath $manifest.previous_agent_backup -Algorithm SHA256).Hash.ToUpperInvariant() -cne
        [string]$manifest.previous_agent_sha256) {
    throw 'The previous-Agent rollback backup failed authentication.'
}
$installedHash = (Get-FileHash -LiteralPath $manifest.installed_executable -Algorithm SHA256).Hash.ToUpperInvariant()
if ($installedHash -notin @([string]$manifest.previous_agent_sha256, [string]$manifest.candidate_agent_sha256)) {
    throw 'The installed Agent is neither the authenticated previous build nor the migration candidate.'
}
foreach ($record in $manifest.secrets) {
    if (Test-Path -LiteralPath $record.target -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $record.target -Algorithm SHA256).Hash.ToUpperInvariant() -cne [string]$record.sha256) {
            throw "Migration target failed authentication before recovery: $($record.target)"
        }
    }
}

$maintenanceMutex = [Threading.Mutex]::new($false, 'Global\DifyCommercialLicenseMaintenance')
$maintenanceLockHeld = $false
try {
    try { $maintenanceLockHeld = $maintenanceMutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $maintenanceLockHeld = $true }
    if (-not $maintenanceLockHeld) { throw 'Another commercial-license maintenance operation is already running.' }

    if ($forwardRepairMode) {
        if ((Get-FileHash -LiteralPath $manifest.installed_executable -Algorithm SHA256).Hash.ToUpperInvariant() -cne
            [string]$manifest.candidate_agent_sha256) {
            throw 'The recorded-commit Agent no longer matches the migration candidate.'
        }
        $serviceName = [string]$manifest.service_name
        $definition = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop
        $expectedPathName = '"' + [IO.Path]::GetFullPath([string]$manifest.installed_executable) + '"'
        if (-not [string]::Equals($definition.PathName.Trim(), $expectedPathName, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'The recorded-commit service executable binding changed.'
        }
        $targetCaPath = [string](@($manifest.secrets | Where-Object { $_.name -ceq 'agent-ca.cer' })[0].target)
        $expectedEnvironment = Get-ReplacedGatewayCaEnvironment `
            -Entries ([string[]]$manifest.original_service_environment) -NewCaPath $targetCaPath
        if (($expectedEnvironment | ConvertTo-Json -Compress) -cne
            ((Get-ServiceEnvironmentRaw -ServiceName $serviceName) | ConvertTo-Json -Compress)) {
            throw 'The recorded-commit service environment is not repairable.'
        }
        foreach ($record in $manifest.secrets) {
            if (-not (Test-Path -LiteralPath $record.target -PathType Leaf) -or
                (Get-FileHash -LiteralPath $record.target -Algorithm SHA256).Hash.ToUpperInvariant() -cne [string]$record.sha256) {
                throw "Recorded-commit secret failed authentication: $($record.name)"
            }
            Assert-PrivateSecretFileAcl -Path ([string]$record.target) -ReaderSid ([string]$manifest.secret_reader_sid)
        }
        $gatewayIds = @(Get-MigrationGatewayContainerIds -ProjectName $transactionComposeProject)
        if ($gatewayIds.Count -ne 1) { throw 'Recorded-commit repair requires exactly one labeled Gateway container.' }
        $gatewayInspect = @((& docker inspect $gatewayIds[0] | Out-String | ConvertFrom-Json))[0]
        if ($LASTEXITCODE -ne 0 -or
            [string]$gatewayInspect.Config.Labels.'com.docker.compose.project' -cne $transactionComposeProject -or
            [string]$gatewayInspect.Config.Labels.'com.docker.compose.service' -cne 'commercial_license_gateway' -or
            [string]$gatewayInspect.Image -cne [string]$manifest.gateway_image_id) {
            throw 'Recorded-commit Gateway identity changed.'
        }
        $expectedMounts = [ordered]@{
            '/run/secrets/commercial_license_agent_ca' = 'agent-ca.cer'
            '/run/secrets/commercial_license_gateway_client_pfx' = 'gateway-client.pfx'
            '/run/secrets/commercial_license_gateway_client_password' = 'gateway-client-password'
        }
        foreach ($mountEntry in $expectedMounts.GetEnumerator()) {
            $mount = @($gatewayInspect.Mounts | Where-Object { $_.Destination -ceq $mountEntry.Key })
            $record = @($manifest.secrets | Where-Object { $_.name -ceq $mountEntry.Value })
            if ($mount.Count -ne 1 -or [string]$mount[0].Type -cne 'bind' -or $mount[0].RW -ne $false -or
                $record.Count -ne 1 -or -not (Test-CanonicalPathEquals `
                    (Convert-DockerMountSourceToWindowsPath ([string]$mount[0].Source)) ([string]$record[0].target))) {
                throw "Recorded-commit Gateway mount changed: $($mountEntry.Key)"
            }
        }
        Set-ServiceStartValue -ServiceName $serviceName -Value ([int]$manifest.original_service_start_value)
        if ((Get-Service -Name $serviceName -ErrorAction Stop).Status -ne 'Running') {
            Start-Service -Name $serviceName
        }
        Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
        $repairedIdentity = Invoke-AgentJson -Executable ([string]$manifest.installed_executable) `
            -Arguments @('request') -StateDirectory ([string]$manifest.state_root)
        if ((Get-IdentityValue $repairedIdentity 'machineCode' 'machine_code') -cne [string]$manifest.baseline_machine_code -or
            (Get-IdentityValue $repairedIdentity 'devicePublicKey' 'device_public_key') -cne [string]$manifest.baseline_device_public_key) {
            throw 'The recorded-commit service identity changed during restart repair.'
        }
        Disable-MigrationFirewallGate -RuleName ([string]$manifest.migration_firewall_rule_name)
        $composeFile = Join-Path $RepositoryRoot 'docker\docker-compose.yaml'
        $envFile = Join-Path $RepositoryRoot 'docker\.env'
        if (-not (Test-Path -LiteralPath $composeFile -PathType Leaf) -or -not (Test-Path -LiteralPath $envFile -PathType Leaf)) {
            throw 'Recorded-commit Gateway proof requires the deployment Compose and env files.'
        }
        $machineProbe = "import urllib.request; print(urllib.request.urlopen('http://commercial_license_gateway:8080/license/machine',timeout=5).read().decode())"
        $gatewayMachine = (& docker compose --env-file $envFile -p $transactionComposeProject -f $composeFile `
            exec -T api python -c $machineProbe | Out-String | ConvertFrom-Json)
        if ($LASTEXITCODE -ne 0 -or
            (Get-IdentityValue $gatewayMachine 'machineCode' 'machine_code') -cne [string]$manifest.baseline_machine_code -or
            (Get-IdentityValue $gatewayMachine 'devicePublicKey' 'device_public_key') -cne [string]$manifest.baseline_device_public_key) {
            throw 'Recorded-commit live Gateway mTLS identity proof failed.'
        }
        $manifest.phase = 'Committed'
        $manifest.committed_at = [DateTimeOffset]::UtcNow.ToString('O')
        Write-MigrationManifest -Path $manifestPath -Manifest $manifest
        Write-Host 'The recorded migration commit was repaired and the Agent listener was verified.'
        return
    }

    $manifest.phase = 'RecoveryInProgress'
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest
    $gatewayIds = @(Get-MigrationGatewayContainerIds -ProjectName $transactionComposeProject)
    foreach ($gatewayId in $gatewayIds) {
        $inspect = @((& docker inspect $gatewayId | Out-String | ConvertFrom-Json))[0]
        if ($LASTEXITCODE -ne 0 -or
            [string]$inspect.Config.Labels.'com.docker.compose.project' -cne $transactionComposeProject -or
            [string]$inspect.Config.Labels.'com.docker.compose.service' -cne 'commercial_license_gateway') {
            throw 'A discovered Gateway container failed exact Compose-label verification.'
        }
        & docker rm -f $gatewayId | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Unable to remove migration Gateway container $gatewayId." }
    }
    if (@(Get-MigrationGatewayContainerIds -ProjectName $transactionComposeProject).Count -ne 0) {
        throw 'The migration Gateway is still present after recovery isolation.'
    }

    foreach ($record in $manifest.secrets) {
        if (Test-Path -LiteralPath $record.temporary -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $record.temporary -Algorithm SHA256).Hash.ToUpperInvariant() -cne [string]$record.sha256) {
                throw "Migration temporary target changed after the maintenance lock: $($record.temporary)"
            }
        }
        if (Test-Path -LiteralPath $record.target -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $record.target -Algorithm SHA256).Hash.ToUpperInvariant() -cne [string]$record.sha256) {
                throw "Migration target changed after the maintenance lock: $($record.target)"
            }
        }
    }

    $serviceName = [string]$manifest.service_name
    Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
    $installedHash = (Get-FileHash -LiteralPath $manifest.installed_executable -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($installedHash -ceq [string]$manifest.candidate_agent_sha256) {
        $installRoot = Split-Path -Parent ([string]$manifest.installed_executable)
        $rollbackCandidate = Join-Path $installRoot ('.CommercialLicense.WindowsAgent.Host.rollback-' + [guid]::NewGuid().ToString('N') + '.exe')
        $failedCandidate = "$rollbackCandidate.failed"
        Copy-Item -LiteralPath $manifest.previous_agent_backup -Destination $rollbackCandidate
        if ((Get-FileHash -LiteralPath $rollbackCandidate -Algorithm SHA256).Hash.ToUpperInvariant() -cne
            [string]$manifest.previous_agent_sha256) {
            throw 'The copied rollback candidate failed SHA-256 verification.'
        }
        [IO.File]::Replace($rollbackCandidate, [string]$manifest.installed_executable, $failedCandidate, $true)
        Remove-Item -LiteralPath $failedCandidate -Force
    }
    if ((Get-FileHash -LiteralPath $manifest.installed_executable -Algorithm SHA256).Hash.ToUpperInvariant() -cne
        [string]$manifest.previous_agent_sha256) {
        throw 'The previous Agent was not restored exactly.'
    }
    Set-ServiceEnvironmentRaw -ServiceName $serviceName -Entries ([string[]]$manifest.original_service_environment)
    foreach ($record in $manifest.secrets) {
        if (Test-Path -LiteralPath $record.temporary -PathType Leaf) {
            Remove-Item -LiteralPath $record.temporary -Force
        }
        if (Test-Path -LiteralPath $record.target -PathType Leaf) {
            Remove-Item -LiteralPath $record.target -Force
        }
    }
    $targetSecretsRoot = Split-Path -Parent ([string]@($manifest.secrets)[0].target)
    if ($manifest.target_secrets_root_preexisting) {
        $targetAcl = [Security.AccessControl.DirectorySecurity]::new()
        $targetAcl.SetSecurityDescriptorSddlForm([string]$manifest.original_target_secrets_acl_sddl)
        Set-Acl -LiteralPath $targetSecretsRoot -AclObject $targetAcl
    }
    elseif (Test-Path -LiteralPath $targetSecretsRoot -PathType Container) {
        if (@(Get-ChildItem -LiteralPath $targetSecretsRoot -Force).Count -ne 0) {
            throw 'The transaction-created secret directory is not empty after recovery cleanup.'
        }
        Remove-Item -LiteralPath $targetSecretsRoot
    }
    if ($manifest.service_was_running -eq $true) {
        Set-ServiceStartValue -ServiceName $serviceName -Value ([int]$manifest.original_service_start_value)
        Start-Service -Name $serviceName
        Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
    }
    $identity = Invoke-AgentJson -Executable ([string]$manifest.installed_executable) `
        -Arguments @('request') -StateDirectory ([string]$manifest.state_root)
    if ((Get-IdentityValue $identity 'machineCode' 'machine_code') -cne [string]$manifest.baseline_machine_code -or
        (Get-IdentityValue $identity 'devicePublicKey' 'device_public_key') -cne [string]$manifest.baseline_device_public_key) {
        throw 'The original machine identity was not preserved by recovery.'
    }
    if (-not (Test-InventoryEquals -Left @($manifest.baseline_state_inventory) `
        -Right @(Get-StateInventory -Root ([string]$manifest.state_root)))) {
        throw 'The protected Agent state inventory does not match after recovery.'
    }
    Disable-MigrationFirewallGate -RuleName ([string]$manifest.migration_firewall_rule_name)
    $manifest.phase = 'RolledBack'
    $manifest.rolled_back_at = [DateTimeOffset]::UtcNow.ToString('O')
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest
    Write-Host 'The unactivated Windows Agent migration was rolled back to the authenticated legacy installation.'
}
catch {
    if ($forwardRepairMode) {
        $manifest.phase = 'CommitRepairRequired'
    }
    else {
        $manifest.phase = 'RecoveryRequired'
    }
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest
    throw
}
finally {
    if ($maintenanceLockHeld) { $maintenanceMutex.ReleaseMutex() }
    $maintenanceMutex.Dispose()
}
