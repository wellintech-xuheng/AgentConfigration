[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$script:Failures = [System.Collections.Generic.List[string]]::new()
$script:Passes = [System.Collections.Generic.List[string]]::new()

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$composeFiles = @(
    (Join-Path $repoRoot 'docker\docker-compose-template.yaml'),
    (Join-Path $repoRoot 'docker\docker-compose.yaml')
)
$nginxConfigPath = Join-Path $repoRoot 'docker\nginx\conf.d\default.conf.template'
$proxyConfigPath = Join-Path $repoRoot 'docker\nginx\proxy.conf.template'
$gatewayPolicyPath = Join-Path $repoRoot 'commercial-license\src\CommercialLicense.Gateway\RecoveryRoutePolicy.cs'
$gatewayApplicationPath = Join-Path $repoRoot 'commercial-license\src\CommercialLicense.Gateway\GatewayApplication.cs'
$commercialEnvExamplePath = Join-Path $repoRoot 'docker\envs\commercial-license.env.example'
$dockerEnvExamplePath = Join-Path $repoRoot 'docker\.env.example'
$prepareDeploymentPath = Join-Path $repoRoot 'commercial-license\scripts\Prepare-CommercialDeployment.ps1'
$installWindowsAgentPath = Join-Path $repoRoot 'commercial-license\scripts\Install-WindowsAgent.ps1'
$windowsAgentPayloadHelperPath = Join-Path $repoRoot 'commercial-license\scripts\WindowsAgentPayload.ps1'
$buildWindowsAgentPayloadPath = Join-Path $repoRoot 'commercial-license\scripts\Build-WindowsAgentPayload.ps1'
$renewWindowsAgentMtlsPath = Join-Path $repoRoot 'commercial-license\scripts\Renew-WindowsAgentMtls.ps1'
$upgradeWindowsAgentPath = Join-Path $repoRoot 'commercial-license\scripts\Upgrade-WindowsAgent.ps1'
$finalizeWindowsAgentUpgradePath = Join-Path $repoRoot 'commercial-license\scripts\Finalize-WindowsAgentUpgrade.ps1'
$recoverWindowsAgentUpgradePath = Join-Path $repoRoot 'commercial-license\scripts\Recover-WindowsAgentUpgrade.ps1'
$migrateUnactivatedWindowsAgentPath = Join-Path $repoRoot 'commercial-license\scripts\Migrate-UnactivatedWindowsAgent.ps1'
$finalizeUnactivatedWindowsAgentMigrationPath = Join-Path $repoRoot 'commercial-license\scripts\Finalize-UnactivatedWindowsAgentMigration.ps1'
$recoverUnactivatedWindowsAgentMigrationPath = Join-Path $repoRoot 'commercial-license\scripts\Recover-UnactivatedWindowsAgentMigration.ps1'

function Add-Pass([string]$message) {
    $script:Passes.Add($message)
}

function Add-Failure([string]$message) {
    $script:Failures.Add($message)
}

function Assert-True([bool]$condition, [string]$message) {
    if ($condition) {
        Add-Pass $message
    }
    else {
        Add-Failure $message
    }
}

function Get-ServiceBlock([string]$yaml, [string]$serviceName) {
    $servicesIndex = $yaml.IndexOf("`nservices:", [System.StringComparison]::Ordinal)
    if ($servicesIndex -lt 0 -and $yaml.StartsWith('services:', [System.StringComparison]::Ordinal)) {
        $servicesIndex = 0
    }
    if ($servicesIndex -lt 0) {
        return $null
    }

    $servicesYaml = $yaml.Substring($servicesIndex)
    $escapedName = [regex]::Escape($serviceName)
    $match = [regex]::Match(
        $servicesYaml,
        "(?ms)^  ${escapedName}:\s*\r?\n(?<body>.*?)(?=^  [A-Za-z0-9_-]+:\s*(?:\r?\n|$)|^networks:\s*$|^volumes:\s*$|\z)"
    )
    if (-not $match.Success) {
        return $null
    }
    return $match.Groups['body'].Value
}

function Get-PortPublishingServices([string]$yaml) {
    $result = [System.Collections.Generic.List[string]]::new()
    $servicesMatch = [regex]::Match($yaml, '(?ms)^services:\s*\r?\n(?<body>.*?)(?=^networks:\s*$|^volumes:\s*$|\z)')
    if (-not $servicesMatch.Success) {
        return $result
    }

    $serviceMatches = [regex]::Matches(
        $servicesMatch.Groups['body'].Value,
        '(?ms)^  (?<name>[A-Za-z0-9_-]+):\s*\r?\n(?<body>.*?)(?=^  [A-Za-z0-9_-]+:\s*(?:\r?\n|$)|\z)'
    )
    foreach ($serviceMatch in $serviceMatches) {
        if ($serviceMatch.Groups['body'].Value -match '(?m)^    ports:\s*$') {
            $result.Add($serviceMatch.Groups['name'].Value)
        }
    }
    return $result
}

function Get-LocationBlock([string]$config, [string]$locationExpression) {
    $escaped = [regex]::Escape($locationExpression)
    $match = [regex]::Match(
        $config,
        "(?ms)^\s*location\s+${escaped}\s*\{(?<body>.*?)^\s*\}"
    )
    if (-not $match.Success) {
        return $null
    }
    return $match.Groups['body'].Value
}

foreach ($composePath in $composeFiles) {
    Assert-True (Test-Path -LiteralPath $composePath) "Compose file exists: $composePath"
    if (-not (Test-Path -LiteralPath $composePath)) {
        continue
    }

    $yaml = Get-Content -LiteralPath $composePath -Raw
    $label = Split-Path -Leaf $composePath

    foreach ($service in @('api', 'web', 'commercial_license_gateway')) {
        $block = Get-ServiceBlock $yaml $service
        Assert-True ($null -ne $block) "$label defines service '$service'"
        if ($null -ne $block) {
            Assert-True ($block -match '(?m)^    build:\s*(?:\r?\n|$)') "$label service '$service' has a local build"
        }
    }

    foreach ($service in @('api', 'api_websocket', 'worker', 'worker_beat')) {
        $block = Get-ServiceBlock $yaml $service
        if ($null -ne $block) {
            Assert-True ($block -notmatch 'image:\s*langgenius/dify-api:') "$label service '$service' does not run the upstream API image"
            Assert-True ($block -notmatch '(?m)^    ports:\s*$') "$label service '$service' exposes no host ports"
        }
    }

    $webBlock = Get-ServiceBlock $yaml 'web'
    if ($null -ne $webBlock) {
        Assert-True ($webBlock -notmatch 'image:\s*langgenius/dify-web:') "$label service 'web' does not run the upstream Web image"
        Assert-True ($webBlock -notmatch '(?m)^    ports:\s*$') "$label service 'web' exposes no host ports"
    }

    $gatewayBlock = Get-ServiceBlock $yaml 'commercial_license_gateway'
    if ($null -ne $gatewayBlock) {
        Assert-True ($gatewayBlock -notmatch '(?m)^    ports:\s*$') "$label Gateway exposes no host ports"
    }

    $portServices = @(Get-PortPublishingServices $yaml)
    $unexpectedPortServices = @($portServices | Where-Object { $_ -ne 'nginx' })
    Assert-True ($portServices -contains 'nginx') "$label publishes nginx as the host HTTP entry"
    Assert-True ($unexpectedPortServices.Count -eq 0) "$label publishes no host ports except nginx (found: $($unexpectedPortServices -join ', '))"

    Assert-True ($yaml -match 'COMMERCIAL_LICENSE_ENABLED') "$label wires COMMERCIAL_LICENSE_ENABLED"
    Assert-True ($yaml -match '\./envs/commercial-license\.env') "$label loads the commercial-license env file"
    Assert-True ($yaml -match '(?m)^\s*HOSTED_FETCH_APP_TEMPLATES_MODE:\s*builtin\s*$') "$label forces app templates to the bundled source"
    Assert-True ($yaml -match '(?m)^\s*HOSTED_FETCH_PIPELINE_TEMPLATES_MODE:\s*builtin\s*$') "$label forces pipeline templates to the bundled source"
    Assert-True ($yaml -match '(?m)^\s*CHECK_UPDATE_URL:\s*""\s*$') "$label disables server-side online update checks"
    Assert-True ($yaml -notmatch 'dify-agent-run-token-for-dev-only|MDEyMzQ1Njc4OWFiY2Rl') "$label contains no Dify Agent development secret fallback"
    Assert-True ($yaml -notmatch 'WVF5YThaHlkYwhGUSmCRgsX3tD5ngdN8pkih|lYkiYYT6owG\+71oLerGzA7GXCgOT|QaHbTe77CtuXmsfyhR7') "$label contains no published core-service secret fallback"
    Assert-True ($yaml -match '\$\{DIFY_AGENT_API_TOKEN:\?') "$label requires an explicit Dify Agent API token"
    Assert-True ($yaml -match '\$\{DIFY_AGENT_SERVER_SECRET_KEY:\?') "$label requires an explicit Dify Agent server secret"
    Assert-True ($yaml -match '\$\{WEAVIATE_AUTHENTICATION_APIKEY_ALLOWED_KEYS:\?') "$label requires an explicit Weaviate API key"

    $gatewayBlock = Get-ServiceBlock $yaml 'commercial_license_gateway'
    if ($null -ne $gatewayBlock) {
        Assert-True ($gatewayBlock -match '(?ms)^    networks:\s*\r?\n\s*- license_control_network\s*\r?\n\s*- license_host_network\s*$') "$label Gateway is attached only to license-control and dedicated host-egress networks"
        Assert-True ($gatewayBlock -notmatch '(?m)^\s*- default\s*$') "$label Gateway is isolated from the general application network"
    }
    Assert-True ($yaml -match '(?ms)^  license_host_network:\s*\r?\n\s*driver:\s*bridge\s*(?:\r?\n|$)') "$label defines a dedicated non-internal Gateway host-egress network"
    foreach ($licenseClient in @('api', 'api_websocket', 'worker', 'worker_beat', 'nginx')) {
        $clientBlock = Get-ServiceBlock $yaml $licenseClient
        Assert-True ($null -ne $clientBlock -and $clientBlock -match '(?m)^\s*- license_control_network\s*$') "$label service '$licenseClient' joins the license-control network"
        Assert-True ($null -ne $clientBlock -and $clientBlock -notmatch '(?m)^\s*- license_host_network\s*$') "$label service '$licenseClient' cannot use the Gateway host-egress network"
    }
    $floatingImages = [Collections.Generic.List[string]]::new()
    foreach ($imageMatch in [regex]::Matches($yaml, '(?m)^\s*image:\s*(?<value>[^#\r\n]+?)\s*$')) {
        $image = $imageMatch.Groups['value'].Value.Trim().Trim('"').Trim("'")
        $lastSegment = ($image -split '/')[-1]
        if (-not $image.Contains('@sha256:', [StringComparison]::OrdinalIgnoreCase) -and
            -not $lastSegment.Contains(':', [StringComparison]::Ordinal)) {
            $floatingImages.Add($image)
        }
        elseif ($image.EndsWith(':latest', [StringComparison]::OrdinalIgnoreCase)) {
            $floatingImages.Add($image)
        }
    }
    Assert-True ($floatingImages.Count -eq 0) "$label contains no tagless or floating latest images (found: $($floatingImages -join ', '))"
}

Assert-True (Test-Path -LiteralPath $nginxConfigPath) "nginx default config exists"
if (Test-Path -LiteralPath $nginxConfigPath) {
    $nginxConfig = Get-Content -LiteralPath $nginxConfigPath -Raw
    $businessLocations = @(
        '/console/api',
        '/api',
        '/socket.io/',
        '/v1',
        '/openapi',
        '/files',
        '/explore',
        '/e/',
        '/',
        '/mcp',
        '/triggers'
    )
    foreach ($location in $businessLocations) {
        $block = Get-LocationBlock $nginxConfig $location
        Assert-True ($null -ne $block) "nginx defines business location '$location'"
        if ($null -ne $block) {
            Assert-True ($block -match '(?m)^\s*auth_request\s+/[_A-Za-z0-9/-]+;\s*$') "nginx business location '$location' uses auth_request"
        }
    }

    $authorizeBlock = Get-LocationBlock $nginxConfig '= /_commercial_license_authorize'
    Assert-True ($null -ne $authorizeBlock) "nginx defines the exact internal authorization subrequest location"
    if ($null -ne $authorizeBlock) {
        Assert-True ($authorizeBlock -match '(?m)^\s*internal;\s*$') "nginx authorization subrequest location is internal-only"
        Assert-True ($authorizeBlock -match '(?m)^\s*proxy_pass_request_body\s+off;\s*$') "nginx authorization subrequest never consumes the business request body"
    }

    foreach ($recoveryPath in @('/health/live', '/license', '/license/status', '/license/machine', '/license/upload')) {
        $block = Get-LocationBlock $nginxConfig "= $recoveryPath"
        Assert-True ($null -ne $block) "nginx defines exact recovery location '$recoveryPath'"
        if ($null -ne $block) {
            Assert-True ($block -match '(?m)^\s*auth_request\s+off;\s*$') "nginx recovery location '$recoveryPath' explicitly bypasses authorization"
        }
    }

    $rootBlock = Get-LocationBlock $nginxConfig '/'
    Assert-True ($rootBlock -match '(?m)^\s*error_page\s+401\s+403\s+=302\s+/license;\s*$') 'nginx redirects a locked browser UI request to the license page'
    foreach ($apiLocation in @('/console/api', '/api', '/v1', '/openapi')) {
        $block = Get-LocationBlock $nginxConfig $apiLocation
        Assert-True ($block -notmatch 'error_page\s+401\s+403\s+=302\s+/license') "nginx API location '$apiLocation' preserves fail-closed HTTP denial"
    }
}

Assert-True (Test-Path -LiteralPath $installWindowsAgentPath) 'Windows Agent installer exists'
if (Test-Path -LiteralPath $installWindowsAgentPath) {
    $installer = Get-Content -LiteralPath $installWindowsAgentPath -Raw
    Assert-True ($installer -notmatch '(?im)^\s*&?\s*dotnet(?:\.exe)?\s+(?:restore|publish)\b') 'Windows Agent installer never builds .NET projects on the customer machine'
    Assert-True ($installer -match '(?im)^\s*\.\s+\$payloadHelper\s*$' -and $installer -match 'Copy-ValidatedWindowsAgentPayload') 'Windows Agent installer uses the shared strict precompiled-payload validator'
    Assert-True ($installer -match '(?m)^catch\s*\{') 'Windows Agent installer has a failed-installation rollback path'
    Assert-True ($installer -match 'sc\.exe delete \$serviceName') 'Windows Agent rollback removes only its exact service'
    Assert-True ($installer -match "Get-NetFirewallRule -Name 'DifyCommercialLicenseAgent-In'") 'Windows Agent rollback removes only its exact firewall rule'
    Assert-True ($installer -match 'Next: run commercial-license/scripts/Prepare-CommercialDeployment\.ps1') 'Windows Agent installer directs operators through secret-generating deployment preparation'
    Assert-True ($installer -match 'Global\\DifyCommercialLicenseMaintenance' -and $installer -match 'WaitOne\(0\)') 'Windows Agent installer shares the maintenance mutex'
}

Assert-True (Test-Path -LiteralPath $windowsAgentPayloadHelperPath) 'Shared Windows Agent payload validator exists'
if (Test-Path -LiteralPath $windowsAgentPayloadHelperPath) {
    $payloadHelperSource = Get-Content -LiteralPath $windowsAgentPayloadHelperPath -Raw
    Assert-True ($payloadHelperSource -match 'Copy-ValidatedWindowsAgentPayload' -and
        $payloadHelperSource -match 'Get-FileHash' -and
        $payloadHelperSource -match 'schemaVersion' -and
        $payloadHelperSource -match 'GetArrayLength\(\) -ne 1') 'Shared payload helper strictly validates manifest shape, size and SHA-256'
}

Assert-True (Test-Path -LiteralPath $buildWindowsAgentPayloadPath) 'Windows Agent payload release builder exists'
if (Test-Path -LiteralPath $buildWindowsAgentPayloadPath) {
    $payloadBuilderSource = Get-Content -LiteralPath $buildWindowsAgentPayloadPath -Raw
    Assert-True ($payloadBuilderSource -match 'isolatedHostProject' -and
        $payloadBuilderSource -match '(?m)^\s*&\s+[^\r\n]+\s+restore\s+\$isolatedHostProject\b' -and
        $payloadBuilderSource -match '(?m)^\s*&\s+[^\r\n]+\s+publish\s+\$isolatedHostProject\b') 'Windows Agent payload builder restores and publishes only an isolated source copy'
}

Assert-True (Test-Path -LiteralPath $renewWindowsAgentMtlsPath) 'Windows Agent mTLS renewal tool exists'
if (Test-Path -LiteralPath $renewWindowsAgentMtlsPath) {
    $renewalTool = Get-Content -LiteralPath $renewWindowsAgentMtlsPath -Raw
    Assert-True ($renewalTool -notmatch '(?i)\bprovision\b') 'mTLS renewal never reprovisions the device identity'
    Assert-True ($renewalTool -notmatch 'device-seed|activation\.dpapi|trusted-time|license\.json') 'mTLS renewal never addresses protected license state files'
    Assert-True ($renewalTool -match '/license/machine') 'mTLS renewal verifies the real Agent-Gateway path'
    Assert-True ($renewalTool -match 'ConvertFrom-Json') 'mTLS renewal parses the Gateway machine response as JSON'
    Assert-True ($renewalTool -match "Properties\['machineCode'\]") 'mTLS renewal accepts the Gateway camelCase machine-code contract'
    Assert-True ($renewalTool -match '\$gatewayStopped') 'mTLS renewal restarts a Gateway stopped before a later failure'
    Assert-True ($renewalTool -match 'Global\\DifyCommercialLicenseMaintenance' -and $renewalTool -match 'WaitOne\(0\)') 'mTLS renewal shares the maintenance mutex'
    try {
        [void][scriptblock]::Create($renewalTool)
        Add-Pass 'mTLS renewal tool parses as PowerShell'
    }
    catch {
        Add-Failure "mTLS renewal tool parses as PowerShell ($($_.Exception.Message))"
    }
}

Assert-True (Test-Path -LiteralPath $upgradeWindowsAgentPath) 'Windows Agent upgrade tool exists'
if (Test-Path -LiteralPath $upgradeWindowsAgentPath) {
    $upgradeTool = Get-Content -LiteralPath $upgradeWindowsAgentPath -Raw
    Assert-True ($upgradeTool -notmatch '(?i)\bprovision\b') 'Windows Agent upgrade never reprovisions the device identity'
    Assert-True ($upgradeTool -notmatch 'device-seed\.dpapi|activation-history\.dpapi|activation\.dpapi|trusted-time') 'Windows Agent upgrade never addresses protected identity, activation or trusted-time files'
    Assert-True ($upgradeTool -match 'baseline_license_sha256' -and $upgradeTool -match 'Join-Path \$StateRoot ''license\.json''' -and $upgradeTool -match 'Get-FileHash') 'Windows Agent upgrade records the read-only protected baseline license hash before mutation'
    Assert-True ($upgradeTool -notmatch '(?im)^\s*(Copy-Item|Move-Item|Remove-Item).*\$baselineLicensePath') 'Windows Agent upgrade never writes the protected installed license file'
    Assert-True ($upgradeTool -notmatch '(?im)^\s*&?\s*dotnet(?:\.exe)?\s+(?:restore|publish)\b') 'Windows Agent upgrade never builds .NET projects on the customer machine'
    Assert-True ($upgradeTool -match '(?im)^\s*\.\s+\$payloadHelper\s*$' -and $upgradeTool -match 'Copy-ValidatedWindowsAgentPayload') 'Windows Agent upgrade uses the shared strict precompiled-payload validator'
    Assert-True ($upgradeTool -match 'verify-license') 'Windows Agent upgrade preflights the replacement license without installing it'
    Assert-True ($upgradeTool -match '\[IO\.File\]::Replace') 'Windows Agent upgrade atomically replaces the installed executable'
    Assert-True ($upgradeTool -match '--build' -and $upgradeTool -match '--no-deps' -and $upgradeTool -match '--force-recreate') 'Windows Agent upgrade rebuilds only the commercial Gateway'
    Assert-True ($upgradeTool -match '/health/live' -and $upgradeTool -match '/license/machine') 'Windows Agent upgrade verifies live health and unchanged machine identity'
    Assert-True ($upgradeTool -match 'OwningProcess' -and $upgradeTool -match 'ProcessId') 'Windows Agent upgrade verifies that the service owns the Agent listener'
    Assert-True ($upgradeTool -match '\$mutationStarted' -and $upgradeTool -match 'if \(-not \$mutationStarted\)') 'Windows Agent upgrade does not run rollback mutations after a read-only preflight failure'
    Assert-True ($upgradeTool -match 'Global\\DifyCommercialLicenseMaintenance' -and $upgradeTool -match 'WaitOne\(0\)') 'Windows Agent upgrade uses a nonblocking global maintenance mutex'
    Assert-True ($upgradeTool -match 'Get-CimInstance Win32_Service' -and $upgradeTool -match '\.PathName') 'Windows Agent upgrade verifies the exact Windows service executable'
    Assert-True ($upgradeTool -match 'CurrentControlSet\\Services' -and $upgradeTool -match 'COMMERCIAL_LICENSE_STATE_DIR') 'Windows Agent upgrade verifies the service state directory from registry environment'
    Assert-True ($upgradeTool -match 'IsAbsoluteUri' -and $upgradeTool -match 'UriSchemeHttp' -and $upgradeTool -match 'UriSchemeHttps') 'Windows Agent upgrade restricts the public probe URI'
    Assert-True ($upgradeTool -match 'Set-PrivateDirectoryAcl' -and $upgradeTool -match 'ReparsePoint') 'Windows Agent upgrade protects backup paths and rejects reparse points'
    Assert-True ($upgradeTool -match 'docker image save' -and $upgradeTool -match 'Get-FileHash') 'Windows Agent upgrade keeps a hashed offline Gateway image rollback artifact'
    Assert-True (([regex]::Matches($upgradeTool, 'Wait-AgentListener').Count -ge 3) -and ([regex]::Matches($upgradeTool, 'Wait-GatewayHealth').Count -ge 3)) 'Windows Agent upgrade probes the baseline, upgraded state and rollback state'
    Assert-True ($upgradeTool -notmatch '/license/upload' -and $upgradeTool -match '/license/status') 'Windows Agent component upgrade does not cross the replacement-license commit point'
    Assert-True ($upgradeTool -match 'AwaitingLicense' -and $upgradeTool -notmatch 'Upgrade succeeded') 'Windows Agent component upgrade records a license-pending phase without claiming final success'
    Assert-True ($upgradeTool -match "phase = 'GatewayReplaced'" -and $upgradeTool -match 'baseline_license_sha256') 'Windows Agent upgrade durably records the rebuilt Gateway and baseline license boundary'
    Assert-True ($upgradeTool -match '(?m)^catch\s*\{' -and $upgradeTool -match 'rollback') 'Windows Agent upgrade has an explicit rollback path'
    try {
        [void][scriptblock]::Create($upgradeTool)
        Add-Pass 'Windows Agent upgrade tool parses as PowerShell'
    }
    catch {
        Add-Failure "Windows Agent upgrade tool parses as PowerShell ($($_.Exception.Message))"
    }
}

foreach ($migrationToolPath in @(
    $migrateUnactivatedWindowsAgentPath,
    $finalizeUnactivatedWindowsAgentMigrationPath,
    $recoverUnactivatedWindowsAgentMigrationPath
)) {
    Assert-True (Test-Path -LiteralPath $migrationToolPath -PathType Leaf) "Unactivated migration tool exists: $migrationToolPath"
    if (Test-Path -LiteralPath $migrationToolPath -PathType Leaf) {
        $migrationTool = Get-Content -LiteralPath $migrationToolPath -Raw
        Assert-True ($migrationTool -match 'Global\\DifyCommercialLicenseMaintenance') "Unactivated migration tool shares the maintenance mutex: $migrationToolPath"
        try {
            [void][scriptblock]::Create($migrationTool)
            Add-Pass "Unactivated migration tool parses as PowerShell: $migrationToolPath"
        }
        catch {
            Add-Failure "Unactivated migration tool parses as PowerShell: $migrationToolPath ($($_.Exception.Message))"
        }
    }
}

Assert-True (Test-Path -LiteralPath $finalizeWindowsAgentUpgradePath) 'Windows Agent upgrade finalizer exists'
if (Test-Path -LiteralPath $finalizeWindowsAgentUpgradePath) {
    $finalizer = Get-Content -LiteralPath $finalizeWindowsAgentUpgradePath -Raw
    Assert-True ($finalizer -match 'Global\\DifyCommercialLicenseMaintenance' -and $finalizer -match 'WaitOne\(0\)') 'Windows Agent upgrade finalizer shares the maintenance mutex'
    Assert-True ($finalizer -match 'AwaitingLicense' -and $finalizer -match 'Committed') 'Windows Agent upgrade finalizer enforces the persistent phase transition'
    Assert-True ($finalizer -match '/license/upload' -and $finalizer -match '/license/status') 'Windows Agent upgrade finalizer uploads and validates the replacement license'
    Assert-True ($finalizer -match 'license_id' -and $finalizer -match 'valid') 'Windows Agent upgrade finalizer verifies the expected signed license id and valid state'
    Assert-True ($finalizer -match 'internal/authorize' -and $finalizer -match 'X-Commercial-License-Internal') 'Windows Agent upgrade finalizer proves authorization from the API network'
    Assert-True ($finalizer -match 'candidate_agent_sha256' -and $finalizer -match 'candidate_gateway_image_id') 'Windows Agent upgrade finalizer binds commit evidence to both candidate components'
    Assert-True ($finalizer -match 'com\.docker\.compose\.project' -and $finalizer -match 'com\.docker\.compose\.service' -and $finalizer -match "'\{\{\.Image\}\}'") 'Windows Agent upgrade finalizer verifies local Compose ownership and exact Gateway image ID'
    Assert-True ($finalizer -match 'IsLoopback' -and $finalizer -match 'http://commercial_license_gateway:8080') 'Windows Agent upgrade finalizer rejects remote public evidence and probes through the local Compose network'
    Assert-True ($finalizer -match 'Assert-ServiceBinding' -and $finalizer -match 'OwningProcess' -and $finalizer -match 'ProcessId') 'Windows Agent upgrade finalizer proves SCM binding and Agent listener ownership'
    Assert-True ($finalizer -match 'direct child' -and $finalizer -match 'schema_version' -and $finalizer -match 'Assert-NoReparsePoint') 'Windows Agent upgrade finalizer validates transaction ancestry, schema and reparse boundaries'
    try {
        [void][scriptblock]::Create($finalizer)
        Add-Pass 'Windows Agent upgrade finalizer parses as PowerShell'
    }
    catch {
        Add-Failure "Windows Agent upgrade finalizer parses as PowerShell ($($_.Exception.Message))"
    }
}

Assert-True (Test-Path -LiteralPath $recoverWindowsAgentUpgradePath) 'Windows Agent interrupted-upgrade recovery tool exists'
if (Test-Path -LiteralPath $recoverWindowsAgentUpgradePath) {
    $recoveryTool = Get-Content -LiteralPath $recoverWindowsAgentUpgradePath -Raw
    Assert-True ($recoveryTool -match 'Global\\DifyCommercialLicenseMaintenance' -and $recoveryTool -match 'WaitOne\(0\)') 'Windows Agent recovery shares the maintenance mutex'
    Assert-True ($recoveryTool -match 'Prepared' -and $recoveryTool -match 'AgentReplacing' -and $recoveryTool -match 'AgentReplaced' -and $recoveryTool -match 'GatewayReplacing' -and $recoveryTool -match 'GatewayReplaced') 'Windows Agent recovery accepts prepared and every persisted component mutation phase'
    Assert-True ($recoveryTool -match 'expected_license_id' -and $recoveryTool -match 'ForwardRepairRequired') 'Windows Agent recovery refuses rollback after the replacement license commit point'
    Assert-True ($recoveryTool -match 'previous_agent_sha256' -and $recoveryTool -match 'gateway_archive_sha256') 'Windows Agent recovery authenticates both rollback artifacts by transaction hashes'
    Assert-True ($recoveryTool -match 'candidate_agent_sha256' -and $recoveryTool -match 'baseline_license_sha256') 'Windows Agent recovery verifies the candidate Agent domain and protected baseline license hash'
    Assert-True ($recoveryTool -match 'Join-Path \$stateRoot ''license\.json''' -and $recoveryTool -match 'ForwardRepairRequired') 'Windows Agent recovery fails closed before component changes when protected license state drifted'
    Assert-True (([regex]::Matches($recoveryTool, 'Get-FileHash -LiteralPath \$installedLicensePath').Count -ge 2) -and $recoveryTool -match 'docker compose .* stop commercial_license_gateway') 'Windows Agent recovery rechecks the protected license boundary after Gateway stop and before Agent stop'
    Assert-True ($recoveryTool -notmatch '/license/upload' -and $recoveryTool -notmatch '(?im)^\s*(Copy-Item|Move-Item|Remove-Item).*\$installedLicensePath') 'Windows Agent recovery never installs or writes a license'
    Assert-True ($recoveryTool -match 'docker image load' -and $recoveryTool -match 'previous_gateway_image_id') 'Windows Agent recovery restores the exact previous Gateway image'
    Assert-True ($recoveryTool -match 'com\.docker\.compose\.project' -and $recoveryTool -match 'com\.docker\.compose\.service' -and $recoveryTool -match "'\{\{\.Image\}\}'") 'Windows Agent recovery verifies Compose ownership and the exact recovered Gateway image ID'
    Assert-True ($recoveryTool -match 'RecoveryInProgress' -and $recoveryTool -match 'recovery_attempt_id' -and $recoveryTool -match 'last_recovery_error') 'Windows Agent recovery persists each attempt and preserves nonterminal failure evidence'
    Assert-True ($recoveryTool -match 'pre_recovery_probe_error' -and $recoveryTool -match 'authenticated offline archive') 'Windows Agent recovery can continue from authenticated offline artifacts when the interrupted Gateway is unavailable'
    Assert-True ($recoveryTool -match 'OwningProcess' -and $recoveryTool -match 'ProcessId') 'Windows Agent recovery verifies that the service owns the Agent listener'
    Assert-True (([regex]::Matches($recoveryTool, 'Assert-IdentityMatches').Count -ge 3) -and $recoveryTool -match '/license/status') 'Windows Agent recovery proves identity before mutation and after rollback'
    Assert-True ($recoveryTool -match "@\('valid', 'grace'\)") 'Windows Agent recovery accepts natural valid-to-grace baseline progression'
    Assert-True ($recoveryTool -match 'internal/authorize' -and $recoveryTool -match 'X-Commercial-License-Internal') 'Windows Agent recovery proves restored authorization from the API network'
    Assert-True ($recoveryTool -match 'RolledBack' -and $recoveryTool -match 'recovered_at') 'Windows Agent recovery records a durable successful terminal phase'
    try {
        [void][scriptblock]::Create($recoveryTool)
        Add-Pass 'Windows Agent interrupted-upgrade recovery tool parses as PowerShell'
    }
    catch {
        Add-Failure "Windows Agent interrupted-upgrade recovery tool parses as PowerShell ($($_.Exception.Message))"
    }
}

Assert-True (Test-Path -LiteralPath $gatewayApplicationPath) 'Gateway application source exists'
if (Test-Path -LiteralPath $gatewayApplicationPath) {
    $gatewayApplication = Get-Content -LiteralPath $gatewayApplicationPath -Raw
    Assert-True ($gatewayApplication -match 'license_id\s*=\s*document\.Payload\.LicenseId') 'Gateway license status exposes the signed license id for upgrade commit recovery'
}

Assert-True (Test-Path -LiteralPath $proxyConfigPath) "nginx proxy config exists"
if (Test-Path -LiteralPath $proxyConfigPath) {
    $proxyConfig = Get-Content -LiteralPath $proxyConfigPath -Raw
    Assert-True ($proxyConfig -match '(?m)^proxy_buffering\s+off;\s*$') 'nginx preserves proxy_buffering off for streaming responses'
}

$expectedRecoveryRoutes = @(
    'GET /health/live',
    'GET /license',
    'GET /license/machine',
    'GET /license/status',
    'POST /license/upload'
) | Sort-Object
Assert-True (Test-Path -LiteralPath $gatewayPolicyPath) "Gateway recovery policy exists"
if (Test-Path -LiteralPath $gatewayPolicyPath) {
    $gatewayPolicy = Get-Content -LiteralPath $gatewayPolicyPath -Raw
    $actualRecoveryRoutes = @(
        [regex]::Matches($gatewayPolicy, '\("(?<method>[A-Z]+)",\s*"(?<path>/[^" ]+)"\)') |
            ForEach-Object { "$($_.Groups['method'].Value) $($_.Groups['path'].Value)" } |
            Sort-Object
    )
    Assert-True (
        (@($actualRecoveryRoutes).Count -eq @($expectedRecoveryRoutes).Count) -and
        (($actualRecoveryRoutes -join "`n") -ceq ($expectedRecoveryRoutes -join "`n"))
    ) "Gateway recovery allowlist is exact (actual: $($actualRecoveryRoutes -join ', '))"
}

Assert-True (Test-Path -LiteralPath $commercialEnvExamplePath) 'commercial-license.env.example exists'
if (Test-Path -LiteralPath $commercialEnvExamplePath) {
    $commercialEnv = Get-Content -LiteralPath $commercialEnvExamplePath -Raw
    Assert-True ($commercialEnv -match '(?m)^COMMERCIAL_LICENSE_ENABLED=') 'commercial-license.env.example declares COMMERCIAL_LICENSE_ENABLED'
}

Assert-True (Test-Path -LiteralPath $dockerEnvExamplePath) 'docker/.env.example exists'
if (Test-Path -LiteralPath $dockerEnvExamplePath) {
    $dockerEnvExample = Get-Content -LiteralPath $dockerEnvExamplePath -Raw
    Assert-True ($dockerEnvExample -match '(?m)^DIFY_AGENT_API_TOKEN=\r?$') 'docker/.env.example does not ship a Dify Agent API token'
    Assert-True ($dockerEnvExample -match '(?m)^DIFY_AGENT_SERVER_SECRET_KEY=\r?$') 'docker/.env.example does not ship a Dify Agent server secret'
    Assert-True ($dockerEnvExample -match '(?m)^WEAVIATE_API_KEY=\r?$') 'docker/.env.example does not ship a Weaviate API key'
    Assert-True ($dockerEnvExample -match '(?m)^WEAVIATE_AUTHENTICATION_APIKEY_ALLOWED_KEYS=\r?$') 'docker/.env.example does not ship a Weaviate allowed key'
    Assert-True ($dockerEnvExample -match '(?m)^DB_PASSWORD=\r?$') 'docker/.env.example does not ship a database password'
    Assert-True ($dockerEnvExample -match '(?m)^REDIS_PASSWORD=\r?$') 'docker/.env.example does not ship a Redis password'
}

Assert-True (Test-Path -LiteralPath $prepareDeploymentPath) 'commercial deployment preparation script exists'
if (Test-Path -LiteralPath $prepareDeploymentPath) {
    $prepareDeployment = Get-Content -LiteralPath $prepareDeploymentPath -Raw
    Assert-True ($prepareDeployment -match '(?m)^\s*DIFY_AGENT_API_TOKEN\s*=\s*New-Base64UrlSecret') 'deployment preparation rotates the Dify Agent API token'
    Assert-True ($prepareDeployment -match '(?m)^\s*DIFY_AGENT_SERVER_SECRET_KEY\s*=\s*New-Base64UrlSecret') 'deployment preparation rotates the Dify Agent server secret'
    Assert-True ($prepareDeployment -match '(?m)^\s*WEAVIATE_API_KEY\s*=\s*\$weaviateApiKey') 'deployment preparation rotates the Weaviate API key'
    Assert-True ($prepareDeployment -match '(?m)^\s*WEAVIATE_AUTHENTICATION_APIKEY_ALLOWED_KEYS\s*=\s*\$weaviateApiKey') 'deployment preparation keeps the Weaviate client and allowed keys aligned'
    Assert-True ($prepareDeployment -match '(?m)^\s*CELERY_BROKER_URL\s*=') 'deployment preparation derives the Celery broker URL from the rotated Redis password'
}

$apiConfigFiles = Get-ChildItem -LiteralPath (Join-Path $repoRoot 'api\configs') -Recurse -Filter '*.py' -File
$apiConfigHasCommercialFlag = $false
foreach ($apiConfigFile in $apiConfigFiles) {
    if ((Get-Content -LiteralPath $apiConfigFile.FullName -Raw) -match 'COMMERCIAL_LICENSE_ENABLED') {
        $apiConfigHasCommercialFlag = $true
        break
    }
}
Assert-True $apiConfigHasCommercialFlag 'API configuration declares COMMERCIAL_LICENSE_ENABLED'

foreach ($message in $script:Passes) {
    Write-Host "[PASS] $message"
}
foreach ($message in $script:Failures) {
    Write-Host "[FAIL] $message"
}

Write-Host "Phase 3 static acceptance: $($script:Passes.Count) passed, $($script:Failures.Count) failed."
if ($script:Failures.Count -gt 0) {
    exit 1
}
exit 0
