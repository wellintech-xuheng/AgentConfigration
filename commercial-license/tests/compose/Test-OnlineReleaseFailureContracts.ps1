[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$script:Failures = [Collections.Generic.List[string]]::new()
$script:Passes = [Collections.Generic.List[string]]::new()
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$builderPath = Join-Path $repoRoot 'commercial-license\scripts\Build-OnlineRelease.ps1'
$workflowPath = Join-Path $repoRoot '.github\workflows\commercial-release-validation.yml'

function Assert-True([bool]$Condition, [string]$Message) {
    if ($Condition) { $script:Passes.Add($Message) }
    else { $script:Failures.Add($Message) }
}

function Write-Utf8([string]$Path, [string]$Content) {
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

function Invoke-ChecksumMoveFailureFixture {
    $temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $fixtureRoot = Join-Path $temporaryBase ('dify-commercial-online-failure-' + [guid]::NewGuid().ToString('N'))
    $fixtureRepository = Join-Path $fixtureRoot 'repository'
    $fixtureOutput = Join-Path $fixtureRoot 'output'
    $releaseName = 'checksum-move-failure'
    try {
        New-Item -ItemType Directory -Path $fixtureRepository | Out-Null
        Write-Utf8 -Path (Join-Path $fixtureRepository 'README.md') -Content "fixture`n"
        Write-Utf8 -Path (Join-Path $fixtureRepository 'docker\docker-compose.yaml') -Content "services: {}`n"
        Write-Utf8 -Path (Join-Path $fixtureRepository 'commercial-license\scripts\Install-WindowsAgent.ps1') -Content "# fixture`n"
        Write-Utf8 -Path (Join-Path $fixtureRepository 'commercial-license\scripts\Test-ReleaseSafety.ps1') -Content @'
[CmdletBinding()]
param([string]$RepositoryRoot)
exit 0
'@
        Write-Utf8 -Path (Join-Path $fixtureRepository 'commercial-license\scripts\Build-WindowsAgentPayload.ps1') -Content @'
[CmdletBinding()]
param([string]$RepositoryRoot, [string]$OutputRoot)
$target = Join-Path $OutputRoot 'payload\windows-agent'
New-Item -ItemType Directory -Path $target -Force | Out-Null
$exe = Join-Path $target 'CommercialLicense.WindowsAgent.Host.exe'
$bytes = [byte[]](1..64)
[IO.File]::WriteAllBytes($exe, $bytes)
$hash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
$manifest = [ordered]@{
    schemaVersion = 1
    product = 'dify-commercial-windows-agent'
    runtime = 'win-x64'
    entryPoint = 'CommercialLicense.WindowsAgent.Host.exe'
    files = @([ordered]@{ path = 'CommercialLicense.WindowsAgent.Host.exe'; size = $bytes.Length; sha256 = $hash })
}
[IO.File]::WriteAllText((Join-Path $target 'manifest.json'), ($manifest | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
'@

        & git -C $fixtureRepository init --quiet
        if ($LASTEXITCODE -ne 0) { throw 'Unable to initialize release failure fixture.' }
        & git -C $fixtureRepository config user.name 'Release Contract Test'
        & git -C $fixtureRepository config user.email 'release-contract@example.invalid'
        & git -C $fixtureRepository add .
        & git -C $fixtureRepository commit --quiet -m fixture
        if ($LASTEXITCODE -ne 0) { throw 'Unable to commit release failure fixture.' }

        function Move-Item {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]$LiteralPath,
                [Parameter(Mandatory)]
                [string]$Destination
            )
            if ($Destination.EndsWith('.zip.sha256', [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Injected checksum move failure.'
            }
            Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath -Destination $Destination
        }

        $failedAtInjectedBoundary = $false
        try {
            & $builderPath -RepositoryRoot $fixtureRepository -OutputRoot $fixtureOutput -ReleaseName $releaseName
        }
        catch {
            $failedAtInjectedBoundary = $_.Exception.Message -match 'Injected checksum move failure'
        }
        Assert-True -Condition $failedAtInjectedBoundary -Message 'Checksum sidecar move failure is injected after the final ZIP move'
        Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $fixtureOutput $releaseName))) -Message 'Checksum move failure removes the final release directory'
        Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $fixtureOutput ($releaseName + '.zip')))) -Message 'Checksum move failure removes the orphan final ZIP'
        Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $fixtureOutput ($releaseName + '.zip.sha256')))) -Message 'Checksum move failure removes the final checksum path'
    }
    finally {
        if (Test-Path -LiteralPath $fixtureRoot) {
            $resolvedFixtureRoot = [IO.Path]::GetFullPath($fixtureRoot)
            if (-not $resolvedFixtureRoot.StartsWith($temporaryBase, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Refusing to clean failure fixture outside the temporary directory: $resolvedFixtureRoot"
            }
            Remove-Item -LiteralPath $resolvedFixtureRoot -Recurse -Force
        }
    }
}

Assert-True -Condition (Test-Path -LiteralPath $builderPath -PathType Leaf) -Message 'Online release builder exists'
if (Test-Path -LiteralPath $builderPath -PathType Leaf) {
    $builder = [IO.File]::ReadAllText($builderPath, [Text.UTF8Encoding]::new($false, $true))
    Assert-True -Condition ($builder -match '(?is)(?:if\s*\(\s*-not\s+\$AllowDirty\s*\).*?)?git[^\r\n]*archive[^\r\n]*HEAD') -Message 'Clean production release copies an immutable git archive of HEAD rather than the mutable worktree'
    Assert-True -Condition ($builder -match 'git-archive-head' -and $builder -match 'working-tree') -Message 'Release manifest distinguishes clean HEAD archives from AllowDirty working-tree builds'
    Invoke-ChecksumMoveFailureFixture
}

Assert-True -Condition (Test-Path -LiteralPath $workflowPath -PathType Leaf) -Message 'Commercial release validation workflow exists'
if (Test-Path -LiteralPath $workflowPath -PathType Leaf) {
    $workflow = [IO.File]::ReadAllText($workflowPath, [Text.UTF8Encoding]::new($false, $true))
    foreach ($contractScript in @(
        'Test-Phase3StaticAcceptance.ps1',
        'Test-WindowsAgentReleasePayloadContract.ps1',
        'Test-OnlineReleaseContract.ps1',
        'Test-OnlineReleaseFailureContracts.ps1'
    )) {
        Assert-True -Condition $workflow.Contains($contractScript, [StringComparison]::Ordinal) -Message "CI runs $contractScript"
    }
}

foreach ($message in $script:Passes) { Write-Host "[PASS] $message" }
foreach ($message in $script:Failures) { Write-Host "[FAIL] $message" }
Write-Host "Online release failure contracts: $($script:Passes.Count) passed, $($script:Failures.Count) failed."
if ($script:Failures.Count -gt 0) { exit 1 }
exit 0
