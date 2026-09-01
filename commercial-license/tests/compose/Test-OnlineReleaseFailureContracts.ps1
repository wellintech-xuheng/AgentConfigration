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
        'Test-WindowsUnactivatedMigrationContract.ps1',
        'Test-WindowsAgentReleasePayloadContract.ps1',
        'Test-OnlineReleaseContract.ps1',
        'Test-OnlineReleaseFailureContracts.ps1'
    )) {
        Assert-True -Condition $workflow.Contains($contractScript, [StringComparison]::Ordinal) -Message "CI runs $contractScript"
    }
    $buildJobMatch = [regex]::Match($workflow, '(?ms)^  build-release-assets:\s*\r?\n(?<body>.*?)(?=^  publish-release:)', [Text.RegularExpressions.RegexOptions]::Multiline)
    $publishJobMatch = [regex]::Match($workflow, '(?ms)^  publish-release:\s*\r?\n(?<body>.*)\z', [Text.RegularExpressions.RegexOptions]::Multiline)
    Assert-True -Condition $buildJobMatch.Success -Message 'CI declares a gated read-only build-release-assets job'
    Assert-True -Condition $publishJobMatch.Success -Message 'CI declares a separate publish-release job'
    if ($buildJobMatch.Success) {
        $buildJob = $buildJobMatch.Groups['body'].Value
        Assert-True -Condition ($buildJob -match '(?m)^    needs: \[license-and-static, api-commercial-tests, offline-web, production-images\]\s*$') -Message 'Release asset build waits for every validation and production-image job'
        Assert-True -Condition ($buildJob -match "startsWith\(github\.ref, 'refs/tags/commercial-online-'\)") -Message 'Release asset build runs only for commercial-online tags'
        Assert-True -Condition ($buildJob -match '(?m)^\s+contents: read\s*$') -Message 'Release asset build retains read-only repository permission'
        Assert-True -Condition ($buildJob -match '(?m)^\s+persist-credentials: false\s*$') -Message 'Release asset checkout does not persist Git credentials'
        Assert-True -Condition ($buildJob.Contains('Build-OnlineRelease.ps1', [StringComparison]::Ordinal) -and
            $buildJob.Contains('release-metadata.json', [StringComparison]::Ordinal) -and
            $buildJob -match 'actions/upload-artifact@[0-9a-f]{40}') -Message 'Read-only job builds and transfers immutable release assets with metadata'
        Assert-True -Condition ($buildJob.Contains('github.run_attempt', [StringComparison]::Ordinal) -and
            $buildJob.Contains('github.run_id', [StringComparison]::Ordinal) -and
            $buildJob.Contains('outputs:', [StringComparison]::Ordinal) -and
            $buildJob.Contains('artifact-name:', [StringComparison]::Ordinal)) -Message 'Release artifact identity is immutable across full workflow reruns and exported for failed-job reruns'
        Assert-True -Condition (-not $buildJob.Contains('contents: write', [StringComparison]::Ordinal) -and
            -not $buildJob.Contains('GH_TOKEN:', [StringComparison]::Ordinal) -and
            -not $buildJob.Contains('gh release ', [StringComparison]::Ordinal)) -Message 'Build and dependency execution cannot access release write credentials'
    }
    if ($publishJobMatch.Success) {
        $publishJob = $publishJobMatch.Groups['body'].Value
        Assert-True -Condition ($publishJob -match '(?m)^    needs: \[build-release-assets\]\s*$') -Message 'Publication consumes only the validated release-assets job'
        Assert-True -Condition ($publishJob -match "startsWith\(github\.ref, 'refs/tags/commercial-online-'\)") -Message 'Release publication runs only for commercial-online tags'
        Assert-True -Condition ($publishJob -match '(?m)^\s+contents: write\s*$') -Message 'Publication has only contents write permission'
        Assert-True -Condition ($publishJob -match 'actions/download-artifact@[0-9a-f]{40}') -Message 'Publication downloads the exact artifact produced by the read-only job'
        Assert-True -Condition ($publishJob.Contains('needs.build-release-assets.outputs.artifact-name', [StringComparison]::Ordinal)) -Message 'Publication downloads the exact artifact identity exported by the successful build attempt'
        Assert-True -Condition (-not $publishJob.Contains('actions/checkout@', [StringComparison]::Ordinal) -and
            -not $publishJob.Contains('Build-OnlineRelease.ps1', [StringComparison]::Ordinal) -and
            -not $publishJob.Contains('dotnet ', [StringComparison]::Ordinal)) -Message 'Write-capable publication never checks out or executes repository and dependency code'
        Assert-True -Condition ($publishJob -notmatch '(?ms)^    env:.*?GH_TOKEN:' -and
            $publishJob -match '(?ms)- name: Publish verified release.*?env:\s*\r?\n\s+GH_TOKEN: \$\{\{ github\.token \}\}') -Message 'Ephemeral write token is scoped only to the publication step'
        Assert-True -Condition ($publishJob.Contains('release-metadata.json', [StringComparison]::Ordinal) -and
            $publishJob.Contains('GITHUB_SHA', [StringComparison]::Ordinal) -and
            $publishJob.Contains('git/ref/tags', [StringComparison]::Ordinal) -and
            $publishJob.Contains('git/tags', [StringComparison]::Ordinal) -and
            ([regex]::Matches($publishJob, 'Resolve-RemoteTagCommit')).Count -ge 3) -Message 'Publication binds metadata and rechecks the resolved remote tag target immediately before publish'
        Assert-True -Condition ($publishJob.Contains('gh release view', [StringComparison]::Ordinal) -and
            $publishJob.Contains('gh release download', [StringComparison]::Ordinal) -and
            $publishJob.Contains('isDraft', [StringComparison]::Ordinal) -and
            $publishJob.Contains('gh release upload', [StringComparison]::Ordinal) -and
            $publishJob.Contains('gh release edit', [StringComparison]::Ordinal)) -Message 'Publication handles matching releases and recoverable drafts idempotently'
        Assert-True -Condition ($publishJob.Contains('Final draft release asset set changed', [StringComparison]::Ordinal) -and
            $publishJob.Contains('Final draft state changed before publication', [StringComparison]::Ordinal) -and
            $publishJob.Contains('Final draft prerelease state changed before publication', [StringComparison]::Ordinal) -and
            $publishJob.Contains('--prerelease=false', [StringComparison]::Ordinal)) -Message 'Publication rechecks exact draft, prerelease and asset state before upload becomes public'
        Assert-True -Condition ($publishJob.Contains('isPrerelease,name,body', [StringComparison]::Ordinal) -and
            $publishJob.Contains('Assert-ReleaseMetadata', [StringComparison]::Ordinal)) -Message 'Idempotent success verifies release title, body and prerelease state'
        Assert-True -Condition ($publishJob.Contains('gh release create', [StringComparison]::Ordinal) -and
            $publishJob.Contains('.zip.sha256', [StringComparison]::Ordinal) -and
            $publishJob.Contains('--verify-tag', [StringComparison]::Ordinal)) -Message 'Publication creates a verified-tag release with ZIP and SHA-256 sidecar'
    }
}

foreach ($message in $script:Passes) { Write-Host "[PASS] $message" }
foreach ($message in $script:Failures) { Write-Host "[FAIL] $message" }
Write-Host "Online release failure contracts: $($script:Passes.Count) passed, $($script:Failures.Count) failed."
if ($script:Failures.Count -gt 0) { exit 1 }
exit 0
