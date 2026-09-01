[CmdletBinding()]
param(
    [string]$RepositoryRoot,
    [string]$StateRoot = (Join-Path $env:ProgramData 'DifyCommercialLicense'),
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'DifyCommercialLicense'),
    [int]$Port = 19443
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this installer with pwsh.'
}
if (-not $RepositoryRoot) {
    $RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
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
        throw 'Run this installer from an elevated PowerShell window.'
    }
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

function New-RandomPassword {
    $bytes = [byte[]]::new(32)
    [Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    return [Convert]::ToBase64String($bytes)
}

function Assert-InstallTargetsAbsent {
    param(
        [Parameter(Mandatory)]
        [string[]]$Paths
    )

    foreach ($path in $Paths) {
        if (Test-Path -LiteralPath $path) {
            throw "A Windows Agent installation target already exists and will not be overwritten: $path"
        }
    }
}

function Get-DockerDesktopRemoteNetworks {
    $networks = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object {
            $_.AddressState -eq 'Preferred' -and
            ($_.InterfaceAlias -match 'WSL' -or $_.InterfaceAlias -match 'Docker') -and
            $_.PrefixLength -gt 0 -and $_.PrefixLength -lt 32
        } |
        ForEach-Object { "{0}/{1}" -f $_.IPAddress, $_.PrefixLength } |
        Sort-Object -Unique
    if (-not $networks) {
        throw 'Docker Desktop/WSL virtual network was not found. Start Docker Desktop, then run the installer again.'
    }
    return @($networks)
}

Assert-Administrator
if ($Port -ne 19443) {
    throw 'Version 1 fixes the Agent endpoint to TCP 19443.'
}

$serviceName = 'DifyCommercialLicenseAgent'
if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
    throw "Service $serviceName already exists. This installer refuses to overwrite an activated machine."
}
if (Test-Path -LiteralPath $StateRoot) {
    throw "State directory already exists: $StateRoot. Refusing to rotate the device identity or trusted-time state."
}

$payloadRoot = Join-Path $RepositoryRoot 'payload\windows-agent'
$dockerSecrets = Join-Path $RepositoryRoot 'docker\volumes\commercial-license'
Assert-InstallTargetsAbsent -Paths @(
    (Join-Path $InstallRoot 'CommercialLicense.WindowsAgent.Host.exe'),
    (Join-Path $dockerSecrets 'agent-ca.cer'),
    (Join-Path $dockerSecrets 'gateway-client.pfx'),
    (Join-Path $dockerSecrets 'gateway-client-password')
)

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

$staging = Join-Path ([IO.Path]::GetTempPath()) ("dify-commercial-agent-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $staging | Out-Null
$installRootPreexisting = Test-Path -LiteralPath $InstallRoot
$dockerSecretsPreexisting = Test-Path -LiteralPath $dockerSecrets
$root = $null
$server = $null
$gateway = $null
$serviceCreated = $false
$payloadValidated = $false
try {
    $stagedExecutable = Copy-ValidatedWindowsAgentPayload -PayloadRoot $payloadRoot -StagingRoot $staging
    $payloadValidated = $true

    New-Item -ItemType Directory -Path $InstallRoot | Out-Null
    New-Item -ItemType Directory -Path $StateRoot | Out-Null
    New-Item -ItemType Directory -Path $dockerSecrets -Force | Out-Null
    Set-PrivateDirectoryAcl -Path $InstallRoot
    Set-PrivateDirectoryAcl -Path $StateRoot
    Set-PrivateDirectoryAcl -Path $dockerSecrets -AllowCurrentUserRead

    $installedExecutable = Join-Path $InstallRoot 'CommercialLicense.WindowsAgent.Host.exe'
    Copy-Item -LiteralPath $stagedExecutable -Destination $installedExecutable
    $stagedExecutableHash = (Get-FileHash -LiteralPath $stagedExecutable -Algorithm SHA256).Hash
    $installedExecutableHash = (Get-FileHash -LiteralPath $installedExecutable -Algorithm SHA256).Hash
    if ($installedExecutableHash -cne $stagedExecutableHash) {
        throw 'Installed Windows Agent executable failed post-copy SHA-256 verification.'
    }

    $serverPassword = New-RandomPassword
    $gatewayPassword = New-RandomPassword
    $serverPasswordPath = Join-Path $StateRoot 'agent-server-password'
    $serverPfxPath = Join-Path $StateRoot 'agent-server.pfx'
    $rootCertificatePath = Join-Path $dockerSecrets 'agent-ca.cer'
    $gatewayPfxPath = Join-Path $dockerSecrets 'gateway-client.pfx'
    $gatewayPasswordPath = Join-Path $dockerSecrets 'gateway-client-password'
    [IO.File]::WriteAllText($serverPasswordPath, $serverPassword)
    [IO.File]::WriteAllText($gatewayPasswordPath, $gatewayPassword)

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

    Export-Certificate -Cert $root -FilePath $rootCertificatePath -Force | Out-Null
    Export-PfxCertificate -Cert $server -FilePath $serverPfxPath `
        -Password (ConvertTo-SecureString $serverPassword -AsPlainText -Force) -ChainOption BuildChain -Force | Out-Null
    Export-PfxCertificate -Cert $gateway -FilePath $gatewayPfxPath `
        -Password (ConvertTo-SecureString $gatewayPassword -AsPlainText -Force) -ChainOption BuildChain -Force | Out-Null

    $executable = $installedExecutable
    $env:COMMERCIAL_LICENSE_STATE_DIR = $StateRoot
    & $executable provision
    if ($LASTEXITCODE -ne 0) { throw 'Device provisioning failed.' }

    New-Service -Name $serviceName -BinaryPathName ('"{0}"' -f $executable) `
        -DisplayName 'Dify Commercial License Agent' -StartupType Automatic
    $serviceCreated = $true
    $serviceEnvironment = @(
        "COMMERCIAL_LICENSE_STATE_DIR=$StateRoot",
        "COMMERCIAL_LICENSE_AGENT_SERVER_PFX=$serverPfxPath",
        "COMMERCIAL_LICENSE_AGENT_SERVER_PASSWORD_FILE=$serverPasswordPath",
        "COMMERCIAL_LICENSE_GATEWAY_CA_CERT=$rootCertificatePath",
        "COMMERCIAL_LICENSE_AGENT_PORT=$Port"
    )
    New-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName" `
        -Name Environment -PropertyType MultiString -Value $serviceEnvironment -Force | Out-Null

    $remoteNetworks = Get-DockerDesktopRemoteNetworks
    New-NetFirewallRule -Name 'DifyCommercialLicenseAgent-In' -DisplayName 'Dify Commercial License Agent (Docker Desktop)' `
        -Direction Inbound -Action Allow -Enabled True -Profile Any -Protocol TCP -LocalPort $Port `
        -Program $executable -RemoteAddress $remoteNetworks | Out-Null

    Start-Service -Name $serviceName
    $service = Get-Service -Name $serviceName
    if ($service.Status -ne 'Running') { throw 'Windows Agent service did not reach Running state.' }
    $serviceProcess = Get-CimInstance -ClassName Win32_Service -Filter "Name='$serviceName'"
    if ($null -eq $serviceProcess -or $serviceProcess.State -ne 'Running' -or $serviceProcess.ProcessId -le 0) {
        throw 'Windows Agent service process identity could not be verified.'
    }
    $listener = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction Stop)
    if (-not $listener) { throw "Windows Agent is not listening on TCP $Port." }
    if (-not ($listener.OwningProcess -contains [uint32]$serviceProcess.ProcessId)) {
        throw "TCP $Port is not owned by the Windows Agent service process."
    }

    Write-Host 'Windows Agent installed. The machine code and device key were printed above.'
    Write-Host "Docker mTLS files: $dockerSecrets"
    Write-Host 'Next: run commercial-license/scripts/Prepare-CommercialDeployment.ps1, then start Compose.'
}
catch {
    if ($payloadValidated) {
        if ($serviceCreated -or (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
            Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
            & sc.exe delete $serviceName | Out-Null
        }
        Get-NetFirewallRule -Name 'DifyCommercialLicenseAgent-In' -ErrorAction SilentlyContinue |
            Remove-NetFirewallRule -ErrorAction SilentlyContinue
        foreach ($certificate in @($server, $gateway, $root)) {
            if ($null -ne $certificate) {
                Remove-Item -LiteralPath "Cert:\LocalMachine\My\$($certificate.Thumbprint)" -Force -ErrorAction SilentlyContinue
            }
        }
        foreach ($generatedFile in @(
            (Join-Path $InstallRoot 'CommercialLicense.WindowsAgent.Host.exe'),
            (Join-Path $dockerSecrets 'agent-ca.cer'),
            (Join-Path $dockerSecrets 'gateway-client.pfx'),
            (Join-Path $dockerSecrets 'gateway-client-password')
        )) {
            Remove-Item -LiteralPath $generatedFile -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $StateRoot) {
            Remove-Item -LiteralPath $StateRoot -Recurse -Force
        }
        if (-not $installRootPreexisting -and (Test-Path -LiteralPath $InstallRoot)) {
            Remove-Item -LiteralPath $InstallRoot -Recurse -Force
        }
        if (-not $dockerSecretsPreexisting -and (Test-Path -LiteralPath $dockerSecrets)) {
            Remove-Item -LiteralPath $dockerSecrets -Force -ErrorAction SilentlyContinue
        }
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
    if (Test-Path -LiteralPath $staging) {
        Remove-Item -LiteralPath $staging -Recurse -Force
    }
}
