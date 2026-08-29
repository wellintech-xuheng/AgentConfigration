[CmdletBinding()]
param(
    [string]$RepositoryRoot,
    [string]$StateRoot = (Join-Path $env:ProgramData 'DifyCommercialLicense'),
    [string]$ComposeProject = 'dify-commercial',
    [uri]$LicenseMachineUri = 'http://127.0.0.1/license/machine'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this renewal tool with pwsh.'
}
if (-not $RepositoryRoot) {
    $RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
}

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this renewal tool from an elevated PowerShell window.'
    }
}

function New-RandomPassword {
    $bytes = [byte[]]::new(32)
    [Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    return [Convert]::ToBase64String($bytes)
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

Assert-Administrator

$serviceName = 'DifyCommercialLicenseAgent'
$service = Get-Service -Name $serviceName -ErrorAction Stop
if ($service.Status -ne 'Running') {
    throw "Service $serviceName must be running before certificate renewal."
}

$composeFile = Join-Path $RepositoryRoot 'docker\docker-compose.yaml'
$envFile = Join-Path $RepositoryRoot 'docker\.env'
$dockerSecrets = Join-Path $RepositoryRoot 'docker\volumes\commercial-license'
foreach ($requiredPath in @($composeFile, $envFile, $StateRoot, $dockerSecrets)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "Required deployment path does not exist: $requiredPath"
    }
}

$serverPasswordPath = Join-Path $StateRoot 'agent-server-password'
$serverPfxPath = Join-Path $StateRoot 'agent-server.pfx'
$rootCertificatePath = Join-Path $dockerSecrets 'agent-ca.cer'
$gatewayPfxPath = Join-Path $dockerSecrets 'gateway-client.pfx'
$gatewayPasswordPath = Join-Path $dockerSecrets 'gateway-client-password'
$managedFiles = @(
    $serverPasswordPath,
    $serverPfxPath,
    $rootCertificatePath,
    $gatewayPfxPath,
    $gatewayPasswordPath
)
foreach ($managedFile in $managedFiles) {
    if (-not (Test-Path -LiteralPath $managedFile -PathType Leaf)) {
        throw "Existing mTLS file is missing: $managedFile"
    }
}

& docker version --format '{{.Server.Version}}' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Docker Desktop is not available.' }

$maintenanceMutex = [Threading.Mutex]::new($false, 'Global\DifyCommercialLicenseMaintenance')
$maintenanceLockHeld = $false
try {
    try { $maintenanceLockHeld = $maintenanceMutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $maintenanceLockHeld = $true }
    if (-not $maintenanceLockHeld) { throw 'Another commercial-license maintenance operation is already running.' }
}
catch {
    $maintenanceMutex.Dispose()
    throw
}

$staging = Join-Path ([IO.Path]::GetTempPath()) ("dify-commercial-mtls-" + [guid]::NewGuid().ToString('N'))
$backupRoot = Join-Path $StateRoot ("mtls-renewal-backup-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $staging | Out-Null
New-Item -ItemType Directory -Path $backupRoot | Out-Null

$root = $null
$server = $null
$gateway = $null
$mutationStarted = $false
$gatewayStopped = $false
$renewalSucceeded = $false
try {
    $serverPassword = New-RandomPassword
    $gatewayPassword = New-RandomPassword
    $notAfter = (Get-Date).AddYears(10)
    $root = New-SelfSignedCertificate -Type Custom -Subject 'CN=Dify Commercial License Local Root' `
        -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyUsage CertSign, CRLSign, DigitalSignature `
        -KeyExportPolicy NonExportable -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter $notAfter `
        -TextExtension @('2.5.29.19={critical}{text}ca=true&pathlength=0')
    $server = New-SelfSignedCertificate -Type SSLServerAuthentication -Subject 'CN=host.docker.internal' `
        -DnsName 'host.docker.internal' -Signer $root -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 `
        -KeyExportPolicy Exportable -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter $notAfter
    $gateway = New-SelfSignedCertificate -Type Custom -Subject 'CN=Dify Commercial License Gateway' `
        -Signer $root -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyUsage DigitalSignature `
        -KeyExportPolicy Exportable -CertStoreLocation 'Cert:\LocalMachine\My' -NotAfter $notAfter `
        -TextExtension @('2.5.29.37={critical}{text}1.3.6.1.5.5.7.3.2')

    $stagedServerPfx = Join-Path $staging 'agent-server.pfx'
    $stagedServerPassword = Join-Path $staging 'agent-server-password'
    $stagedRootCertificate = Join-Path $staging 'agent-ca.cer'
    $stagedGatewayPfx = Join-Path $staging 'gateway-client.pfx'
    $stagedGatewayPassword = Join-Path $staging 'gateway-client-password'
    [IO.File]::WriteAllText($stagedServerPassword, $serverPassword)
    [IO.File]::WriteAllText($stagedGatewayPassword, $gatewayPassword)
    Export-Certificate -Cert $root -FilePath $stagedRootCertificate -Force | Out-Null
    Export-PfxCertificate -Cert $server -FilePath $stagedServerPfx `
        -Password (ConvertTo-SecureString $serverPassword -AsPlainText -Force) -ChainOption BuildChain -Force | Out-Null
    Export-PfxCertificate -Cert $gateway -FilePath $stagedGatewayPfx `
        -Password (ConvertTo-SecureString $gatewayPassword -AsPlainText -Force) -ChainOption BuildChain -Force | Out-Null

    $serverProbe = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $stagedServerPfx,
        $serverPassword,
        [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
    )
    $gatewayProbe = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $stagedGatewayPfx,
        $gatewayPassword,
        [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
    )
    try {
        if (-not $serverProbe.HasPrivateKey -or -not $gatewayProbe.HasPrivateKey) {
            throw 'Generated mTLS certificate package is missing a private key.'
        }
    }
    finally {
        $serverProbe.Dispose()
        $gatewayProbe.Dispose()
    }

    foreach ($managedFile in $managedFiles) {
        Copy-Item -LiteralPath $managedFile -Destination (Join-Path $backupRoot (Split-Path -Leaf $managedFile))
    }

    & docker compose --env-file $envFile -p $ComposeProject -f $composeFile stop commercial_license_gateway
    if ($LASTEXITCODE -ne 0) { throw 'Unable to stop the commercial license Gateway.' }
    $gatewayStopped = $true
    Stop-Service -Name $serviceName -Force
    $mutationStarted = $true

    Copy-Item -LiteralPath $stagedServerPassword -Destination $serverPasswordPath -Force
    Copy-Item -LiteralPath $stagedServerPfx -Destination $serverPfxPath -Force
    Copy-Item -LiteralPath $stagedRootCertificate -Destination $rootCertificatePath -Force
    Copy-Item -LiteralPath $stagedGatewayPfx -Destination $gatewayPfxPath -Force
    Copy-Item -LiteralPath $stagedGatewayPassword -Destination $gatewayPasswordPath -Force

    Start-Service -Name $serviceName
    $listener = Get-NetTCPConnection -State Listen -LocalPort 19443 -ErrorAction Stop
    if (-not $listener) { throw 'Renewed Windows Agent did not open TCP 19443.' }

    & docker compose --env-file $envFile -p $ComposeProject -f $composeFile up -d --no-deps commercial_license_gateway
    if ($LASTEXITCODE -ne 0) { throw 'Unable to restart the commercial license Gateway.' }

    $response = Invoke-WebRequest -UseBasicParsing -Uri $LicenseMachineUri -TimeoutSec 15
    $machinePayload = $response.Content | ConvertFrom-Json
    $machineCodeProperty = $machinePayload.PSObject.Properties['machineCode']
    if ($null -eq $machineCodeProperty) {
        $machineCodeProperty = $machinePayload.PSObject.Properties['machine_code']
    }
    if ($response.StatusCode -ne 200 -or $null -eq $machineCodeProperty -or [string]::IsNullOrWhiteSpace([string]$machineCodeProperty.Value)) {
        throw 'The post-renewal Agent-Gateway probe did not return machine identity.'
    }

    $renewalSucceeded = $true
    Write-Host "mTLS renewal succeeded through $($notAfter.ToString('u'))."
    Write-Host 'The device identity, activation history, trusted time and installed license were not changed.'
}
catch {
    if ($mutationStarted) {
        foreach ($managedFile in $managedFiles) {
            $backupFile = Join-Path $backupRoot (Split-Path -Leaf $managedFile)
            if (Test-Path -LiteralPath $backupFile -PathType Leaf) {
                Copy-Item -LiteralPath $backupFile -Destination $managedFile -Force
            }
        }
        Start-Service -Name $serviceName -ErrorAction SilentlyContinue
    }
    if ($gatewayStopped) {
        & docker compose --env-file $envFile -p $ComposeProject -f $composeFile up -d --no-deps commercial_license_gateway | Out-Null
    }
    throw
}
finally {
    if ($maintenanceLockHeld) {
        $maintenanceMutex.ReleaseMutex()
    }
    $maintenanceMutex.Dispose()
    foreach ($certificate in @($server, $gateway, $root)) {
        if ($null -ne $certificate) {
            Remove-Item -LiteralPath "Cert:\LocalMachine\My\$($certificate.Thumbprint)" -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-ExactChildDirectory -Parent ([IO.Path]::GetTempPath()) -Child $staging
    if ($renewalSucceeded) {
        Remove-ExactChildDirectory -Parent $StateRoot -Child $backupRoot
    }
    else {
        Write-Warning "Renewal backup retained for recovery: $backupRoot"
    }
}
