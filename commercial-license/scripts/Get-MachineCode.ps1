[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'DifyCommercialLicense'),
    [string]$StateRoot = (Join-Path $env:ProgramData 'DifyCommercialLicense'),
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this script with pwsh.'
}
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$currentPrincipal = [Security.Principal.WindowsPrincipal]::new($currentIdentity)
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Get-MachineCode.ps1 must run from an elevated pwsh window because the provisioned device identity is protected for LocalSystem and Administrators.'
}
$executable = Join-Path $InstallRoot 'CommercialLicense.WindowsAgent.Host.exe'
if (-not (Test-Path -LiteralPath $executable)) {
    throw 'Dify Commercial License Agent is not installed.'
}
$env:COMMERCIAL_LICENSE_STATE_DIR = $StateRoot
$request = & $executable request
if ($LASTEXITCODE -ne 0) { throw 'Unable to read the provisioned machine identity.' }
$requestText = $request -join [Environment]::NewLine
if ($OutputPath) {
    $resolvedOutput = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
    $parent = Split-Path -Parent $resolvedOutput
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [IO.File]::WriteAllText($resolvedOutput, $requestText, [Text.UTF8Encoding]::new($false))
    Write-Host "License request saved to: $resolvedOutput"
}
$requestText
