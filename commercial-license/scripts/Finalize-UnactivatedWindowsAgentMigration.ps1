[CmdletBinding()]
param(
    [string]$TransactionRoot,
    [Parameter(Mandatory)]
    [uri]$PublicBaseUri,
    [string]$RepositoryRoot,
    [string]$ComposeProject = 'dify-commercial',
    [int]$Port = 19443
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this migration finalizer with pwsh.'
}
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

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this migration finalizer from an elevated PowerShell window.'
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
    $windowsPath = $match.Groups['drive'].Value.ToUpperInvariant() + ':\' +
        $match.Groups['rest'].Value.Replace('/', '\')
    return [IO.Path]::GetFullPath($windowsPath)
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
        $matching = @($rules | Where-Object {
            $_.IdentityReference.Value -ceq $required.Sid -and
            $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            ($_.FileSystemRights -band $required.Rights) -eq $required.Rights
        })
        if ($matching.Count -eq 0) { throw "Migrated secret ACL is missing required access for $($required.Sid): $Path" }
    }
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            $rule.IdentityReference.Value -notin @('S-1-5-18', 'S-1-5-32-544', $ReaderSid)) {
            throw "Migrated secret ACL grants access to an unexpected principal: $Path"
        }
    }
}

function Set-ServiceStartValue([string]$ServiceName, [int]$Value) {
    if ($Value -notin @(2, 3, 4)) { throw "Unsupported Windows service Start value: $Value" }
    $path = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
    Set-ItemProperty -LiteralPath $path -Name Start -Value $Value -Type DWord
    if ([int](Get-ItemProperty -LiteralPath $path -Name Start).Start -ne $Value) {
        throw "Windows service startup value did not persist: $ServiceName"
    }
}

function Enable-MigrationFirewallGate([string]$RuleName, [string]$Program, [int]$ListenPort) {
    $rules = @(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue)
    if ($rules.Count -eq 0) {
        New-NetFirewallRule -DisplayName $RuleName -Direction Inbound -Action Block -Enabled True `
            -Profile Any -Protocol TCP -LocalPort $ListenPort -Program $Program | Out-Null
        $rules = @(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction Stop)
    }
    if ($rules.Count -ne 1 -or $rules[0].Direction -ne 'Inbound' -or $rules[0].Action -ne 'Block' -or
        $rules[0].Enabled -ne 'True') {
        throw 'The persistent migration firewall gate is missing or invalid.'
    }
    $application = @($rules[0] | Get-NetFirewallApplicationFilter)
    $port = @($rules[0] | Get-NetFirewallPortFilter)
    if ($application.Count -ne 1 -or -not (Test-CanonicalPathEquals ([string]$application[0].Program) $Program) -or
        $port.Count -ne 1 -or [string]$port[0].Protocol -notin @('TCP', '6') -or
        [string]$port[0].LocalPort -cne [string]$ListenPort) {
        throw 'The persistent migration firewall gate filters do not match the Agent endpoint.'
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

function Get-IdentityValue([object]$Payload, [string]$CamelName, [string]$SnakeName) {
    $property = $Payload.PSObject.Properties[$CamelName]
    if ($null -eq $property) { $property = $Payload.PSObject.Properties[$SnakeName] }
    if ($null -eq $property -or [string]::IsNullOrWhiteSpace([string]$property.Value)) {
        throw "Identity response is missing $CamelName."
    }
    return [string]$property.Value
}

function Write-MigrationManifest([string]$Path, [object]$Manifest) {
    $temporaryPath = "$Path.tmp"
    [IO.File]::WriteAllText($temporaryPath, ($Manifest | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

function Get-HttpJson([uri]$BaseUri, [string]$Path, [int[]]$ExpectedStatus) {
    $response = Invoke-WebRequest -UseBasicParsing -SkipHttpErrorCheck -Uri ([uri]::new($BaseUri, $Path)) -TimeoutSec 15
    if ($response.StatusCode -notin $ExpectedStatus) {
        throw "$Path returned unexpected HTTP $($response.StatusCode)."
    }
    return [pscustomobject]@{ status = $response.StatusCode; body = ($response.Content | ConvertFrom-Json) }
}

Assert-Administrator
if ($Port -ne 19443) { throw 'Version 1 fixes the Agent endpoint to TCP 19443.' }
if (-not $PublicBaseUri.IsAbsoluteUri -or $PublicBaseUri.Scheme -notin @('http', 'https') -or
    $PublicBaseUri.Host -notin @('127.0.0.1', 'localhost', '::1') -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.UserInfo) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.Query) -or
    -not [string]::IsNullOrEmpty($PublicBaseUri.Fragment) -or $PublicBaseUri.AbsolutePath -ne '/') {
    throw 'PublicBaseUri must be a loopback HTTP(S) origin without credentials, path, query or fragment.'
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
if ([int]$manifest.schema_version -ne 1 -or
    [string]$manifest.phase -notin @('AwaitingGatewayProof', 'CommitRecorded', 'CommitRepairRequired')) {
    throw 'The migration transaction is not awaiting Gateway proof or restart repair.'
}
if (-not (Test-CanonicalPathEquals $manifest.repository_root $RepositoryRoot)) {
    throw 'The migration transaction belongs to a different repository root.'
}
if ([string]$manifest.compose_project -cne $ComposeProject) {
    throw 'ComposeProject does not match the migration transaction.'
}

$maintenanceMutex = [Threading.Mutex]::new($false, 'Global\DifyCommercialLicenseMaintenance')
$maintenanceLockHeld = $false
$serviceStoppedForCommit = $false
$commitRecordedDurable = [string]$manifest.phase -in @('CommitRecorded', 'CommitRepairRequired')
$firewallGateEnabled = $false
try {
    try { $maintenanceLockHeld = $maintenanceMutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $maintenanceLockHeld = $true }
    if (-not $maintenanceLockHeld) { throw 'Another commercial-license maintenance operation is already running.' }

    if ([string]$manifest.phase -in @('CommitRecorded', 'CommitRepairRequired')) {
        $serviceName = [string]$manifest.service_name
        $definition = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop
        $expectedPathName = '"' + [IO.Path]::GetFullPath([string]$manifest.installed_executable) + '"'
        if (-not [string]::Equals($definition.PathName.Trim(), $expectedPathName, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'The recorded-commit service executable binding changed.'
        }
        if ((Get-FileHash -LiteralPath $manifest.installed_executable -Algorithm SHA256).Hash.ToUpperInvariant() -cne
            [string]$manifest.candidate_agent_sha256) {
            throw 'The recorded-commit Agent no longer matches the migration candidate.'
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
        $composeFile = Join-Path $RepositoryRoot 'docker\docker-compose.yaml'
        $envFile = Join-Path $RepositoryRoot 'docker\.env'
        $containerId = (& docker compose --env-file $envFile -p $ComposeProject -f $composeFile `
            ps -q commercial_license_gateway | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($containerId)) {
            throw 'The recorded-commit Gateway container is not running.'
        }
        $inspect = @((& docker inspect $containerId | Out-String | ConvertFrom-Json))[0]
        if ([string]$inspect.Config.Labels.'com.docker.compose.project' -cne $ComposeProject -or
            [string]$inspect.Config.Labels.'com.docker.compose.service' -cne 'commercial_license_gateway' -or
            [string]$inspect.Image -cne [string]$manifest.gateway_image_id) {
            throw 'The recorded-commit Gateway identity changed.'
        }
        $expectedMounts = [ordered]@{
            '/run/secrets/commercial_license_agent_ca' = 'agent-ca.cer'
            '/run/secrets/commercial_license_gateway_client_pfx' = 'gateway-client.pfx'
            '/run/secrets/commercial_license_gateway_client_password' = 'gateway-client-password'
        }
        foreach ($mountEntry in $expectedMounts.GetEnumerator()) {
            $mount = @($inspect.Mounts | Where-Object { $_.Destination -ceq $mountEntry.Key })
            $record = @($manifest.secrets | Where-Object { $_.name -ceq $mountEntry.Value })
            if ($mount.Count -ne 1 -or [string]$mount[0].Type -cne 'bind' -or $mount[0].RW -ne $false -or
                $record.Count -ne 1 -or -not (Test-CanonicalPathEquals `
                    (Convert-DockerMountSourceToWindowsPath ([string]$mount[0].Source)) ([string]$record[0].target))) {
                throw "The recorded-commit Gateway mount changed: $($mountEntry.Key)"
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
        $gatewayMachine = Get-HttpJson -BaseUri $PublicBaseUri -Path '/license/machine' -ExpectedStatus @(200)
        if ((Get-IdentityValue $gatewayMachine.body 'machineCode' 'machine_code') -cne [string]$manifest.baseline_machine_code -or
            (Get-IdentityValue $gatewayMachine.body 'devicePublicKey' 'device_public_key') -cne [string]$manifest.baseline_device_public_key) {
            throw 'The recorded-commit live Gateway mTLS identity proof failed.'
        }
        $manifest.phase = 'Committed'
        $manifest.committed_at = [DateTimeOffset]::UtcNow.ToString('O')
        Write-MigrationManifest -Path $manifestPath -Manifest $manifest
        Write-Host 'Unactivated Windows Agent migration commit repaired and verified.'
        return
    }

    $serviceName = [string]$manifest.service_name
    Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
    $definition = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop
    $expectedPathName = '"' + [IO.Path]::GetFullPath([string]$manifest.installed_executable) + '"'
    if (-not [string]::Equals($definition.PathName.Trim(), $expectedPathName, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The service executable binding changed after migration.'
    }
    if ((Get-FileHash -LiteralPath $manifest.installed_executable -Algorithm SHA256).Hash.ToUpperInvariant() -cne
        [string]$manifest.candidate_agent_sha256) {
        throw 'The installed Agent does not match the migration candidate hash.'
    }
    $targetCaPath = [string](@($manifest.secrets | Where-Object { $_.name -ceq 'agent-ca.cer' })[0].target)
    $expectedEnvironment = Get-ReplacedGatewayCaEnvironment `
        -Entries ([string[]]$manifest.original_service_environment) -NewCaPath $targetCaPath
    $actualEnvironment = Get-ServiceEnvironmentRaw -ServiceName $serviceName
    if (($expectedEnvironment | ConvertTo-Json -Compress) -cne ($actualEnvironment | ConvertTo-Json -Compress)) {
        throw 'The service environment differs from the exact migrated environment.'
    }
    foreach ($record in $manifest.secrets) {
        if (-not (Test-Path -LiteralPath $record.target -PathType Leaf) -or
            (Get-FileHash -LiteralPath $record.target -Algorithm SHA256).Hash.ToUpperInvariant() -cne [string]$record.sha256) {
            throw "Migrated certificate file failed verification: $($record.name)"
        }
        Assert-PrivateSecretFileAcl -Path ([string]$record.target) -ReaderSid ([string]$manifest.secret_reader_sid)
    }
    if (-not (Test-InventoryEquals -Left @($manifest.baseline_state_inventory) `
        -Right @(Get-StateInventory -Root ([string]$manifest.state_root)))) {
        throw 'The protected Agent state changed before migration finalization.'
    }

    $composeFile = Join-Path $RepositoryRoot 'docker\docker-compose.yaml'
    $envFile = Join-Path $RepositoryRoot 'docker\.env'
    foreach ($path in @($composeFile, $envFile)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required deployment file does not exist: $path" }
    }
    $containerId = (& docker compose --env-file $envFile -p $ComposeProject -f $composeFile ps -q commercial_license_gateway | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($containerId)) {
        throw 'The new commercial license Gateway container is not running.'
    }
    $inspect = @((& docker inspect $containerId | Out-String | ConvertFrom-Json))[0]
    if ([string]$inspect.Config.Labels.'com.docker.compose.project' -cne $ComposeProject -or
        [string]$inspect.Config.Labels.'com.docker.compose.service' -cne 'commercial_license_gateway') {
        throw 'The Gateway container does not belong to the expected Compose project and service.'
    }
    $expectedMounts = [ordered]@{
        '/run/secrets/commercial_license_agent_ca' = 'agent-ca.cer'
        '/run/secrets/commercial_license_gateway_client_pfx' = 'gateway-client.pfx'
        '/run/secrets/commercial_license_gateway_client_password' = 'gateway-client-password'
    }
    foreach ($mountEntry in $expectedMounts.GetEnumerator()) {
        $mount = @($inspect.Mounts | Where-Object { $_.Destination -ceq $mountEntry.Key })
        if ($mount.Count -ne 1) { throw "Gateway mount is missing or duplicated: $($mountEntry.Key)" }
        if ([string]$mount[0].Type -cne 'bind' -or $mount[0].RW -ne $false) {
            throw "Gateway secret mount must be a read-only bind mount: $($mountEntry.Key)"
        }
        $record = @($manifest.secrets | Where-Object { $_.name -ceq $mountEntry.Value })
        $mountSource = Convert-DockerMountSourceToWindowsPath ([string]$mount[0].Source)
        if ($record.Count -ne 1 -or -not (Test-CanonicalPathEquals $mountSource ([string]$record[0].target))) {
            throw "Gateway mount source is not the migrated repository file: $($mountEntry.Key)"
        }
    }

    $health = Get-HttpJson -BaseUri $PublicBaseUri -Path '/health/live' -ExpectedStatus @(200)
    if ([string]$health.body.status -cne 'ok') { throw 'The Gateway health response is invalid.' }
    $machine = Get-HttpJson -BaseUri $PublicBaseUri -Path '/license/machine' -ExpectedStatus @(200)
    if ((Get-IdentityValue $machine.body 'machineCode' 'machine_code') -cne [string]$manifest.baseline_machine_code -or
        (Get-IdentityValue $machine.body 'devicePublicKey' 'device_public_key') -cne [string]$manifest.baseline_device_public_key) {
        throw 'The live Gateway machine identity changed during migration.'
    }
    $status = Get-HttpJson -BaseUri $PublicBaseUri -Path '/license/status' -ExpectedStatus @(423)
    if ([string]$status.body.state -notin @('locked', 'invalid')) {
        throw 'The unactivated deployment did not remain fail-closed.'
    }
    $denyProbe = "import urllib.request,sys; p=type('P',(urllib.request.HTTPErrorProcessor,),{'http_response':lambda s,q,r:r,'https_response':lambda s,q,r:r}); o=urllib.request.build_opener(p); q=urllib.request.Request('http://commercial_license_gateway:8080/internal/authorize',data=b'{}',headers={'X-Commercial-License-Internal':'1','Content-Type':'application/json'},method='POST'); r=o.open(q,timeout=5); sys.exit(0 if r.status==403 and r.read()==b'' else 1)"
    & docker compose --env-file $envFile -p $ComposeProject -f $composeFile exec -T api python -c $denyProbe
    if ($LASTEXITCODE -ne 0) { throw 'The unactivated API-network authorization probe was not denied with HTTP 403.' }
    if (-not (Test-InventoryEquals -Left @($manifest.baseline_state_inventory) `
        -Right @(Get-StateInventory -Root ([string]$manifest.state_root)))) {
        throw 'Live Gateway verification mutated the protected Agent state.'
    }

    $firewallReachabilityProbe = "import socket; connection=socket.create_connection(('host.docker.internal',$Port),timeout=5); connection.close()"
    & docker compose --env-file $envFile -p $ComposeProject -f $composeFile `
        exec -T api python -c $firewallReachabilityProbe
    if ($LASTEXITCODE -ne 0) {
        throw 'The API-to-Agent TCP path was not reachable before enabling the persistent migration gate.'
    }
    Enable-MigrationFirewallGate -RuleName ([string]$manifest.migration_firewall_rule_name) `
        -Program ([string]$manifest.installed_executable) -ListenPort $Port
    $firewallGateEnabled = $true
    $firewallBlockProbe = @'
import socket, sys
try:
    connection = socket.create_connection(("host.docker.internal", __PORT__), timeout=5)
except OSError:
    sys.exit(0)
else:
    connection.close()
    sys.exit(1)
'@.Replace('__PORT__', [string]$Port)
    & docker compose --env-file $envFile -p $ComposeProject -f $composeFile `
        exec -T api python -c $firewallBlockProbe
    if ($LASTEXITCODE -ne 0) {
        Disable-MigrationFirewallGate -RuleName ([string]$manifest.migration_firewall_rule_name)
        $firewallGateEnabled = $false
        throw 'The persistent migration firewall gate did not block the real API-to-Agent TCP path.'
    }
    Set-ServiceStartValue -ServiceName $serviceName -Value 4
    Stop-Service -Name $serviceName -Force
    $serviceStoppedForCommit = $true
    $finalMigrationStatus = Invoke-AgentJson -Executable ([string]$manifest.installed_executable) `
        -Arguments @('migration-status') -StateDirectory ([string]$manifest.state_root)
    if ([string]$finalMigrationStatus.activation_history_phase -cne 'provisioned' -or
        $finalMigrationStatus.license_present -ne $false -or
        $finalMigrationStatus.activation_present -ne $false -or
        $finalMigrationStatus.trusted_time_present -ne $false -or
        (Get-IdentityValue $finalMigrationStatus 'machineCode' 'machine_code') -cne [string]$manifest.baseline_machine_code -or
        (Get-IdentityValue $finalMigrationStatus 'devicePublicKey' 'device_public_key') -cne [string]$manifest.baseline_device_public_key -or
        -not (Test-InventoryEquals -Left @($manifest.baseline_state_inventory) `
            -Right @(Get-StateInventory -Root ([string]$manifest.state_root)))) {
        throw 'The protected Agent state changed before the migration commit boundary.'
    }
    $manifest.phase = 'CommitRecorded'
    $manifest.commit_recorded_at = [DateTimeOffset]::UtcNow.ToString('O')
    $manifest.gateway_container_id = $containerId
    $manifest.gateway_image_id = [string]$inspect.Image
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest
    $persistedCommit = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$persistedCommit.phase -cne 'CommitRecorded' -or
        [string]$persistedCommit.commit_recorded_at -cne [string]$manifest.commit_recorded_at -or
        [string]$persistedCommit.gateway_container_id -cne $containerId) {
        throw 'The recorded migration commit did not survive an immediate durable readback.'
    }
    $commitRecordedDurable = $true
    Set-ServiceStartValue -ServiceName $serviceName -Value ([int]$manifest.original_service_start_value)
    Start-Service -Name $serviceName
    Wait-AgentListener -ServiceName $serviceName -ListenPort $Port
    Disable-MigrationFirewallGate -RuleName ([string]$manifest.migration_firewall_rule_name)
    $firewallGateEnabled = $false
    $postGateMachine = Get-HttpJson -BaseUri $PublicBaseUri -Path '/license/machine' -ExpectedStatus @(200)
    if ((Get-IdentityValue $postGateMachine.body 'machineCode' 'machine_code') -cne [string]$manifest.baseline_machine_code -or
        (Get-IdentityValue $postGateMachine.body 'devicePublicKey' 'device_public_key') -cne [string]$manifest.baseline_device_public_key) {
        throw 'The Gateway mTLS identity changed after reopening the Agent endpoint.'
    }
    $serviceStoppedForCommit = $false
    $manifest.phase = 'Committed'
    $manifest.committed_at = [DateTimeOffset]::UtcNow.ToString('O')
    Write-MigrationManifest -Path $manifestPath -Manifest $manifest
    Write-Host 'Unactivated Windows Agent migration committed after live Gateway and fail-closed authorization proof.'
    Write-Host 'The old repository may be removed only after confirming no other customer data is stored there.'
}
finally {
    if ($serviceStoppedForCommit -eq $true -and $commitRecordedDurable) {
        Set-ServiceStartValue -ServiceName ([string]$manifest.service_name) -Value ([int]$manifest.original_service_start_value)
        Start-Service -Name ([string]$manifest.service_name) -ErrorAction SilentlyContinue
    }
    if ($firewallGateEnabled -and $commitRecordedDurable) {
        Disable-MigrationFirewallGate -RuleName ([string]$manifest.migration_firewall_rule_name)
    }
    if ($maintenanceLockHeld) { $maintenanceMutex.ReleaseMutex() }
    $maintenanceMutex.Dispose()
}
