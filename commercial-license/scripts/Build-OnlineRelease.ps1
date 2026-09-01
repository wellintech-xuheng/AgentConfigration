[CmdletBinding()]
param(
    [string]$RepositoryRoot,

    [Parameter(Mandatory)]
    [string]$OutputRoot,

    [string]$ReleaseName,

    [switch]$AllowDirty
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this release build with pwsh.'
}
if (-not $RepositoryRoot) {
    $RepositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
}
else {
    $RepositoryRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
}

$releaseSafetyPath = Join-Path $RepositoryRoot 'commercial-license\scripts\Test-ReleaseSafety.ps1'
if (-not (Test-Path -LiteralPath $releaseSafetyPath -PathType Leaf)) {
    throw "Release safety script was not found: $releaseSafetyPath"
}
& $releaseSafetyPath -RepositoryRoot $RepositoryRoot
if ($LASTEXITCODE -ne 0) {
    throw 'Release safety validation failed.'
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-ForbiddenReleasePath([string]$RelativePath) {
    $normalized = $RelativePath.Replace('\', '/')
    $forbiddenCommercialPrefixes = @(
        'commercial-license/runtime/',
        'commercial-license/artifacts/',
        'commercial-license/private-issuer/'
    )
    $allowedVolumeConfigs = @(
        'docker/volumes/myscale/config/users.d/custom_users_config.xml',
        'docker/volumes/oceanbase/init.d/vec_memory.sql',
        'docker/volumes/opensearch/opensearch_dashboards.yml',
        'docker/volumes/sandbox/conf/config.yaml',
        'docker/volumes/sandbox/conf/config.yaml.example'
    )

    if ($normalized -match '(?i)(^|/)(?:\.git|\.codegraph|node_modules|\.venv|venv|__pycache__|\.pytest_cache|\.mypy_cache|\.ruff_cache)(/|$)') {
        return $true
    }
    foreach ($forbiddenPrefix in $forbiddenCommercialPrefixes) {
        if ($normalized.StartsWith($forbiddenPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    if ($normalized.StartsWith('docker/volumes/', [StringComparison]::OrdinalIgnoreCase) -and
        $normalized -notin $allowedVolumeConfigs) {
        return $true
    }
    if ($normalized -match '(?i)(^|/)\.env$') {
        return $true
    }
    if ($normalized -match '(?i)\.(?:pfx|p12|p7b|jks|keystore)$') {
        return $true
    }
    if ($normalized -match '(?i)(^|/)(?:license\.json|activation\.dpapi|device-seed\.dpapi)$') {
        return $true
    }
    if ($normalized -match '(?i)(^|/)(?:gitee|github|token|credentials?)\.txt$' -or
        $normalized -match '(?i)(^|/)\.(?:npmrc|pypirc|netrc)$') {
        return $true
    }
    return $false
}

function Remove-VerifiedTemporaryDirectory([string]$Path, [string]$ExpectedParent) {
    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }
    $resolvedPath = [IO.Path]::GetFullPath($Path)
    $resolvedParent = [IO.Path]::GetFullPath($ExpectedParent)
    $parentPrefix = $resolvedParent.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolvedPath.StartsWith($parentPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to clean a release path outside the output root: $resolvedPath"
    }
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        try {
            Remove-Item -LiteralPath $resolvedPath -Recurse -Force -ErrorAction Stop
            return
        }
        catch {
            if ($attempt -eq 20) {
                throw
            }
            Start-Sleep -Milliseconds 500
        }
    }
}

function Remove-VerifiedTemporaryFile([string]$Path, [string]$ExpectedParent) {
    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }
    $resolvedPath = [IO.Path]::GetFullPath($Path)
    $resolvedParent = [IO.Path]::GetFullPath($ExpectedParent)
    $parentPrefix = $resolvedParent.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolvedPath.StartsWith($parentPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to clean a release file outside the output root: $resolvedPath"
    }
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        try {
            Remove-Item -LiteralPath $resolvedPath -Force -ErrorAction Stop
            return
        }
        catch {
            if ($attempt -eq 20) {
                throw
            }
            Start-Sleep -Milliseconds 500
        }
    }
}

$git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $git) {
    throw 'Git is required on the release build machine.'
}
$gitDirectory = Join-Path $RepositoryRoot '.git'
if (-not (Test-Path -LiteralPath $gitDirectory)) {
    throw "RepositoryRoot is not a Git worktree: $RepositoryRoot"
}

$sourceCommit = (& $git.Source -C $RepositoryRoot rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $sourceCommit -cnotmatch '^[0-9a-f]{40}$') {
    throw 'Unable to resolve the source commit.'
}
$sourceStatus = @(& $git.Source -C $RepositoryRoot -c core.quotepath=false status --porcelain=v1 --untracked-files=normal)
if ($LASTEXITCODE -ne 0) {
    throw 'Unable to inspect the source worktree status.'
}
if ($sourceStatus.Count -gt 0 -and -not $AllowDirty) {
    throw "The source worktree is dirty. Commit and review the release source, or use -AllowDirty only for development contract validation.`n$($sourceStatus -join [Environment]::NewLine)"
}

if ([string]::IsNullOrWhiteSpace($ReleaseName)) {
    $ReleaseName = 'dify-commercial-online-' + $sourceCommit.Substring(0, 12)
}
if ($ReleaseName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' -or $ReleaseName.EndsWith('.')) {
    throw 'ReleaseName must be 1-80 safe ASCII filename characters and may not end with a dot.'
}

$outputRootPath = [IO.Path]::GetFullPath($OutputRoot, (Get-Location).ProviderPath)
$repositoryPrefix = $RepositoryRoot.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if ($outputRootPath -ceq $RepositoryRoot -or
    $outputRootPath.StartsWith($repositoryPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'OutputRoot must be outside RepositoryRoot so generated artifacts cannot enter the source inventory.'
}
New-Item -ItemType Directory -Path $outputRootPath -Force | Out-Null

$releaseRoot = Join-Path $outputRootPath $ReleaseName
$zipPath = Join-Path $outputRootPath ($ReleaseName + '.zip')
$checksumPath = $zipPath + '.sha256'
foreach ($reservedPath in @($releaseRoot, $zipPath, $checksumPath)) {
    if (Test-Path -LiteralPath $reservedPath) {
        throw "Release output already exists and will not be overwritten: $reservedPath"
    }
}

$stagingRoot = Join-Path $outputRootPath ('.' + $ReleaseName + '-' + [guid]::NewGuid().ToString('N') + '.tmp')
$temporarySourceArchive = Join-Path $outputRootPath ('.' + $ReleaseName + '-' + [guid]::NewGuid().ToString('N') + '.source.zip.tmp')
$temporaryZip = Join-Path $outputRootPath ('.' + $ReleaseName + '-' + [guid]::NewGuid().ToString('N') + '.zip.tmp')
$temporaryChecksum = $temporaryZip + '.sha256.tmp'
$releaseRootCreated = $false
$zipCreated = $false
$checksumCreated = $false
$inventoryMode = if ($AllowDirty) { 'working-tree' } else { 'git-archive-head' }
try {
    New-Item -ItemType Directory -Path $stagingRoot | Out-Null

    $copiedSourceCount = 0
    if (-not $AllowDirty) {
        & $git.Source -C $RepositoryRoot archive --format=zip --output=$temporarySourceArchive $sourceCommit
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $temporarySourceArchive -PathType Leaf)) {
            throw 'Unable to create the immutable Git HEAD release snapshot.'
        }

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($temporarySourceArchive, $stagingRoot, $false)
        Remove-Item -LiteralPath $temporarySourceArchive -Force

        foreach ($sourceFile in Get-ChildItem -LiteralPath $stagingRoot -Recurse -File) {
            $relativePath = [IO.Path]::GetRelativePath($stagingRoot, $sourceFile.FullName).Replace('\', '/')
            if (Test-ForbiddenReleasePath -RelativePath $relativePath) {
                throw "Forbidden path entered the immutable Git release snapshot: $relativePath"
            }
            if (($sourceFile.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "Immutable Git release source must not contain a reparse-point file: $relativePath"
            }
            $copiedSourceCount++
        }
    }
    else {
        $inventory = @(& $git.Source -C $RepositoryRoot -c core.quotepath=false ls-files --cached --others --exclude-standard)
        if ($LASTEXITCODE -ne 0) {
            throw 'Unable to enumerate tracked and safe untracked development source files.'
        }
        $inventory = @($inventory | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
        if ($inventory.Count -eq 0) {
            throw 'The development release source inventory is empty.'
        }

        foreach ($relativePath in $inventory) {
            $normalized = $relativePath.Replace('\', '/')
            if ($normalized -match '(?i)^payload/windows-agent(?:/|$)') {
                continue
            }
            if (Test-ForbiddenReleasePath -RelativePath $normalized) {
                continue
            }

            $sourcePath = [IO.Path]::GetFullPath((Join-Path $RepositoryRoot $relativePath))
            if (-not $sourcePath.StartsWith($repositoryPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Release source path escapes RepositoryRoot: $relativePath"
            }
            if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
                throw "Release source file does not exist: $relativePath"
            }
            $sourceItem = Get-Item -LiteralPath $sourcePath -Force
            if (($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "Release source file must not be a symbolic link or reparse point: $relativePath"
            }

            $destinationPath = Join-Path $stagingRoot $relativePath
            $destinationParent = Split-Path -Parent $destinationPath
            New-Item -ItemType Directory -Path $destinationParent -Force | Out-Null
            Copy-Item -LiteralPath $sourcePath -Destination $destinationPath
            $copiedSourceCount++
        }
    }
    if ($copiedSourceCount -eq 0) {
        throw 'No release source files remained after applying exclusion boundaries.'
    }

    $payloadBuilderPath = Join-Path $stagingRoot 'commercial-license\scripts\Build-WindowsAgentPayload.ps1'
    if (-not (Test-Path -LiteralPath $payloadBuilderPath -PathType Leaf)) {
        throw "Windows Agent payload builder was not found: $payloadBuilderPath"
    }
    & $payloadBuilderPath -RepositoryRoot $stagingRoot -OutputRoot $stagingRoot
    if ($LASTEXITCODE -ne 0) {
        throw 'Windows Agent payload build failed.'
    }

    $agentManifestPath = Join-Path $stagingRoot 'payload\windows-agent\manifest.json'
    $agentExecutablePath = Join-Path $stagingRoot 'payload\windows-agent\CommercialLicense.WindowsAgent.Host.exe'
    foreach ($requiredPayloadFile in @($agentManifestPath, $agentExecutablePath)) {
        if (-not (Test-Path -LiteralPath $requiredPayloadFile -PathType Leaf)) {
            throw "Windows Agent payload is incomplete: $requiredPayloadFile"
        }
    }
    $agentManifest = [IO.File]::ReadAllText($agentManifestPath, [Text.UTF8Encoding]::new($false, $true)) | ConvertFrom-Json
    $agentFile = @($agentManifest.files)[0]
    if ([int]$agentManifest.schemaVersion -ne 1 -or
        [string]$agentManifest.product -cne 'dify-commercial-windows-agent' -or
        [string]$agentManifest.runtime -cne 'win-x64' -or
        [string]$agentManifest.entryPoint -cne 'CommercialLicense.WindowsAgent.Host.exe' -or
        @($agentManifest.files).Count -ne 1 -or
        [string]$agentFile.path -cne 'CommercialLicense.WindowsAgent.Host.exe' -or
        [long]$agentFile.size -ne (Get-Item -LiteralPath $agentExecutablePath).Length -or
        [string]$agentFile.sha256 -cne (Get-Sha256 -Path $agentExecutablePath)) {
        throw 'Windows Agent payload failed release-level manifest verification.'
    }

    $contentFiles = [Collections.Generic.List[object]]::new()
    foreach ($file in Get-ChildItem -LiteralPath $stagingRoot -Recurse -File | Sort-Object FullName) {
        $relativePath = [IO.Path]::GetRelativePath($stagingRoot, $file.FullName).Replace('\', '/')
        if (Test-ForbiddenReleasePath -RelativePath $relativePath) {
            throw "Forbidden path entered the release staging directory: $relativePath"
        }
        $contentFiles.Add([ordered]@{
            path = $relativePath
            size = $file.Length
            sha256 = Get-Sha256 -Path $file.FullName
        })
    }

    $releaseManifest = [ordered]@{
        schemaVersion = 1
        product = 'dify-commercial-online-release'
        releaseName = $ReleaseName
        createdAtUtc = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        source = [ordered]@{
            commit = $sourceCommit
            dirty = $sourceStatus.Count -gt 0
            inventoryMode = $inventoryMode
            copiedSourceFileCount = $copiedSourceCount
            worktreeStatus = @($sourceStatus)
        }
        agentPayload = [ordered]@{
            manifestPath = 'payload/windows-agent/manifest.json'
            manifestSha256 = Get-Sha256 -Path $agentManifestPath
            entryPoint = 'payload/windows-agent/CommercialLicense.WindowsAgent.Host.exe'
            entryPointSize = (Get-Item -LiteralPath $agentExecutablePath).Length
            entryPointSha256 = Get-Sha256 -Path $agentExecutablePath
        }
        content = [ordered]@{
            fileCount = $contentFiles.Count
            files = @($contentFiles)
        }
    }
    $releaseManifestPath = Join-Path $stagingRoot 'release-manifest.json'
    $releaseManifestJson = $releaseManifest | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($releaseManifestPath, $releaseManifestJson + "`n", [Text.UTF8Encoding]::new($false))

    Move-Item -LiteralPath $stagingRoot -Destination $releaseRoot
    $releaseRootCreated = $true

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory(
        $releaseRoot,
        $temporaryZip,
        [IO.Compression.CompressionLevel]::Optimal,
        $false
    )
    $zipHash = Get-Sha256 -Path $temporaryZip
    $checksumLine = $zipHash + '  ' + [IO.Path]::GetFileName($zipPath) + "`n"
    [IO.File]::WriteAllText($temporaryChecksum, $checksumLine, [Text.UTF8Encoding]::new($false))

    Move-Item -LiteralPath $temporaryZip -Destination $zipPath
    $zipCreated = $true
    Move-Item -LiteralPath $temporaryChecksum -Destination $checksumPath
    $checksumCreated = $true

    Write-Host "Online release directory: $releaseRoot"
    Write-Host "Online release archive: $zipPath"
    Write-Host "SHA256: $zipHash"
}
catch {
    $releaseFailure = $_
    $cleanupFailures = [Collections.Generic.List[string]]::new()
    foreach ($cleanupFile in @(
        @{ Path = $checksumPath; Created = $checksumCreated },
        @{ Path = $zipPath; Created = $zipCreated },
        @{ Path = $temporaryZip; Created = $true },
        @{ Path = $temporaryChecksum; Created = $true },
        @{ Path = $temporarySourceArchive; Created = $true }
    )) {
        if ($cleanupFile.Created -and (Test-Path -LiteralPath $cleanupFile.Path)) {
            try {
                Remove-VerifiedTemporaryFile -Path $cleanupFile.Path -ExpectedParent $outputRootPath
            }
            catch {
                $cleanupFailures.Add("Unable to remove release file '$($cleanupFile.Path)': $($_.Exception.Message)")
            }
        }
    }
    foreach ($cleanupDirectory in @(
        @{ Path = $releaseRoot; Created = $releaseRootCreated },
        @{ Path = $stagingRoot; Created = $true }
    )) {
        if ($cleanupDirectory.Created -and (Test-Path -LiteralPath $cleanupDirectory.Path)) {
            try {
                Remove-VerifiedTemporaryDirectory -Path $cleanupDirectory.Path -ExpectedParent $outputRootPath
            }
            catch {
                $cleanupFailures.Add("Unable to remove release directory '$($cleanupDirectory.Path)': $($_.Exception.Message)")
            }
        }
    }
    if ($cleanupFailures.Count -gt 0) {
        Write-Warning ("Online release build also encountered cleanup failures:`n" +
            ($cleanupFailures -join [Environment]::NewLine))
    }
    throw $releaseFailure
}
