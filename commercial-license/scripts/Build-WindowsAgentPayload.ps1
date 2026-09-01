[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$OutputRoot,

    [string]$RepositoryRoot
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

$outputRoot = [IO.Path]::GetFullPath($OutputRoot, (Get-Location).ProviderPath)
$commercialLicenseRoot = Join-Path $RepositoryRoot 'commercial-license'
$hostProjectRelativePath = 'src\CommercialLicense.WindowsAgent.Host\CommercialLicense.WindowsAgent.Host.csproj'
$sourceItems = @(
    'global.json',
    'Directory.Build.props',
    'Directory.Packages.props',
    'src\CommercialLicense.Core',
    'src\CommercialLicense.WindowsAgent',
    'src\CommercialLicense.WindowsAgent.Host'
)

foreach ($sourceItem in $sourceItems) {
    $sourcePath = Join-Path $commercialLicenseRoot $sourceItem
    if (-not (Test-Path -LiteralPath $sourcePath)) {
        throw "Required Windows Agent source item was not found: $sourcePath"
    }
}

$sourceLockFiles = @(
    Join-Path $commercialLicenseRoot 'src\CommercialLicense.Core\packages.lock.json'
    Join-Path $commercialLicenseRoot 'src\CommercialLicense.WindowsAgent\packages.lock.json'
    Join-Path $commercialLicenseRoot 'src\CommercialLicense.WindowsAgent.Host\packages.lock.json'
)
$sourceLockHashes = @{}
foreach ($sourceLockFile in $sourceLockFiles) {
    if (-not (Test-Path -LiteralPath $sourceLockFile -PathType Leaf)) {
        throw "Required source lock file was not found: $sourceLockFile"
    }
    $sourceLockHashes[$sourceLockFile] = (Get-FileHash -LiteralPath $sourceLockFile -Algorithm SHA256).Hash
}

$dotnet = Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue
if ($null -eq $dotnet) {
    throw '.NET 8 SDK is required on the release build machine.'
}

$sdkVersions = @(& $dotnet.Source --list-sdks)
if ($LASTEXITCODE -ne 0 -or -not ($sdkVersions | Where-Object { $_ -match '^8\.' })) {
    throw '.NET 8 SDK is required on the release build machine.'
}

$payloadRoot = Join-Path $outputRoot 'payload'
$targetDirectory = Join-Path $payloadRoot 'windows-agent'
if (Test-Path -LiteralPath $targetDirectory) {
    throw "Windows Agent payload already exists and will not be overwritten: $targetDirectory"
}

function Copy-ReleaseSourceTree {
    param(
        [Parameter(Mandatory)]
        [string]$Source,

        [Parameter(Mandatory)]
        [string]$Destination
    )

    if (Test-Path -LiteralPath $Source -PathType Leaf) {
        $destinationParent = Split-Path -Parent $Destination
        New-Item -ItemType Directory -Path $destinationParent -Force | Out-Null
        Copy-Item -LiteralPath $Source -Destination $Destination
        return
    }

    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    $sourceRoot = [IO.Path]::GetFullPath($Source)
    foreach ($file in Get-ChildItem -LiteralPath $sourceRoot -Recurse -File) {
        $relativePath = [IO.Path]::GetRelativePath($sourceRoot, $file.FullName)
        $segments = $relativePath -split '[\\/]'
        if ($segments -contains 'bin' -or $segments -contains 'obj') {
            continue
        }

        $destinationPath = Join-Path $Destination $relativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $destinationPath) -Force | Out-Null
        Copy-Item -LiteralPath $file.FullName -Destination $destinationPath
    }
}

function Assert-PortableExecutable {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        if ($stream.Length -lt 64) {
            throw "Published executable is too small to be a PE file: $Path"
        }

        $reader = [IO.BinaryReader]::new($stream)
        try {
            if ($reader.ReadUInt16() -ne 0x5A4D) {
                throw "Published executable does not have an MZ header: $Path"
            }

            $stream.Position = 0x3C
            $peOffset = $reader.ReadInt32()
            if ($peOffset -lt 64 -or $peOffset -gt ($stream.Length - 4)) {
                throw "Published executable has an invalid PE header offset: $Path"
            }

            $stream.Position = $peOffset
            if ($reader.ReadUInt32() -ne 0x00004550) {
                throw "Published executable does not have a PE signature: $Path"
            }
        }
        finally {
            $reader.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }
}

function Remove-TemporaryDirectory {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    for ($attempt = 1; $attempt -le 10; $attempt++) {
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            return
        }
        catch {
            if ($attempt -eq 10) {
                throw
            }
            Start-Sleep -Milliseconds 500
        }
    }
}

function Assert-SourceLockFilesUnchanged {
    foreach ($sourceLockFile in $sourceLockFiles) {
        if (-not (Test-Path -LiteralPath $sourceLockFile -PathType Leaf)) {
            throw "Source lock file disappeared during the isolated build: $sourceLockFile"
        }

        $currentHash = (Get-FileHash -LiteralPath $sourceLockFile -Algorithm SHA256).Hash
        if ($currentHash -ne $sourceLockHashes[$sourceLockFile]) {
            throw "Source lock file changed during the isolated build: $sourceLockFile"
        }
    }
}

$buildRoot = Join-Path ([IO.Path]::GetTempPath()) ('dify-commercial-agent-payload-' + [guid]::NewGuid().ToString('N'))
$isolatedSourceRoot = Join-Path $buildRoot 'commercial-license'
$publishDirectory = Join-Path $buildRoot 'publish'
$outputStagingDirectory = Join-Path $payloadRoot ('.windows-agent-' + [guid]::NewGuid().ToString('N') + '.tmp')
$buildEnvironment = [ordered]@{
    DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    DOTNET_CLI_DO_NOT_USE_MSBUILD_SERVER = '1'
    MSBUILDDISABLENODEREUSE = '1'
}
$previousBuildEnvironment = @{}
$buildLocationPushed = $false
$targetDirectoryCreated = $false
$buildFailure = $null
$cleanupFailures = [Collections.Generic.List[string]]::new()
foreach ($entry in $buildEnvironment.GetEnumerator()) {
    $previousBuildEnvironment[$entry.Key] = [Environment]::GetEnvironmentVariable($entry.Key, 'Process')
    [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
}

try {
    New-Item -ItemType Directory -Path $isolatedSourceRoot -Force | Out-Null
    foreach ($sourceItem in $sourceItems) {
        Copy-ReleaseSourceTree `
            -Source (Join-Path $commercialLicenseRoot $sourceItem) `
            -Destination (Join-Path $isolatedSourceRoot $sourceItem)
    }

    $isolatedHostProject = Join-Path $isolatedSourceRoot $hostProjectRelativePath
    Push-Location $isolatedSourceRoot
    $buildLocationPushed = $true
    $effectiveSdkVersion = (& $dotnet.Source --version | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $effectiveSdkVersion -cnotmatch '^8\.\d+\.\d+(?:[-+].+)?$') {
        throw "The isolated Windows Agent build did not select a .NET 8 SDK: $effectiveSdkVersion"
    }

    & $dotnet.Source restore $isolatedHostProject -r win-x64 --force-evaluate --disable-parallel -p:BuildInParallel=false -p:UseSharedCompilation=false -m:1 -nr:false
    if ($LASTEXITCODE -ne 0) {
        throw 'Windows Agent isolated restore failed.'
    }

    & $dotnet.Source publish $isolatedHostProject -c Release -r win-x64 --self-contained true --no-restore `
        -p:PublishSingleFile=true -p:DebugType=None -p:DebugSymbols=false `
        -p:BuildInParallel=false -p:UseSharedCompilation=false -m:1 -nr:false -o $publishDirectory
    if ($LASTEXITCODE -ne 0) {
        throw 'Windows Agent isolated publish failed.'
    }

    $fileName = 'CommercialLicense.WindowsAgent.Host.exe'
    $publishedExecutable = Join-Path $publishDirectory $fileName
    if (-not (Test-Path -LiteralPath $publishedExecutable -PathType Leaf)) {
        throw "Windows Agent single-file executable was not published: $publishedExecutable"
    }

    Assert-PortableExecutable -Path $publishedExecutable
    $publishedFile = Get-Item -LiteralPath $publishedExecutable
    if ($publishedFile.Length -le 0) {
        throw "Windows Agent executable is empty: $publishedExecutable"
    }

    $publishedHash = (Get-FileHash -LiteralPath $publishedExecutable -Algorithm SHA256).Hash.ToLowerInvariant()
    $manifest = [ordered]@{
        schemaVersion = 1
        product = 'dify-commercial-windows-agent'
        runtime = 'win-x64'
        entryPoint = $fileName
        files = @(
            [ordered]@{
                path = $fileName
                size = $publishedFile.Length
                sha256 = $publishedHash
            }
        )
    }

    New-Item -ItemType Directory -Path $outputStagingDirectory -Force | Out-Null
    $stagedExecutable = Join-Path $outputStagingDirectory $fileName
    Copy-Item -LiteralPath $publishedExecutable -Destination $stagedExecutable
    $manifestPath = Join-Path $outputStagingDirectory 'manifest.json'
    $manifestJson = $manifest | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText($manifestPath, $manifestJson + "`n", [Text.UTF8Encoding]::new($false))

    Assert-PortableExecutable -Path $stagedExecutable
    $stagedFile = Get-Item -LiteralPath $stagedExecutable
    $stagedHash = (Get-FileHash -LiteralPath $stagedExecutable -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($stagedFile.Length -ne $publishedFile.Length -or $stagedHash -ne $publishedHash) {
        throw 'Staged Windows Agent payload does not match the verified publish output.'
    }

    Assert-SourceLockFilesUnchanged
    New-Item -ItemType Directory -Path $payloadRoot -Force | Out-Null
    Move-Item -LiteralPath $outputStagingDirectory -Destination $targetDirectory
    $targetDirectoryCreated = $true

    Write-Host "Windows Agent payload created: $targetDirectory"
    Write-Host "SHA256: $publishedHash"
}
catch {
    $buildFailure = $_
}
finally {
    if ($buildLocationPushed) {
        try {
            Pop-Location
            $buildLocationPushed = $false
        }
        catch {
            $cleanupFailures.Add("Unable to restore the caller location: $($_.Exception.Message)")
        }
    }

    try {
        & $dotnet.Source build-server shutdown 2>&1 | Out-Null
    }
    catch {
        $cleanupFailures.Add("Unable to stop .NET build servers: $($_.Exception.Message)")
    }

    if (Test-Path -LiteralPath $outputStagingDirectory) {
        try {
            Remove-TemporaryDirectory -Path $outputStagingDirectory
        }
        catch {
            $cleanupFailures.Add("Unable to remove payload staging: $($_.Exception.Message)")
        }
    }
    if (Test-Path -LiteralPath $buildRoot) {
        try {
            Remove-TemporaryDirectory -Path $buildRoot
        }
        catch {
            $cleanupFailures.Add("Unable to remove isolated build root: $($_.Exception.Message)")
        }
    }

    try {
        Assert-SourceLockFilesUnchanged
    }
    catch {
        $cleanupFailures.Add("Source lock invariant failed: $($_.Exception.Message)")
    }

    foreach ($entry in $previousBuildEnvironment.GetEnumerator()) {
        try {
            [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
        }
        catch {
            $cleanupFailures.Add("Unable to restore process environment '$($entry.Key)': $($_.Exception.Message)")
        }
    }
}

if (($null -ne $buildFailure -or $cleanupFailures.Count -gt 0) -and
    $targetDirectoryCreated -and (Test-Path -LiteralPath $targetDirectory)) {
    try {
        Remove-TemporaryDirectory -Path $targetDirectory
        $targetDirectoryCreated = $false
    }
    catch {
        $cleanupFailures.Add("Unable to remove the failed final payload: $($_.Exception.Message)")
    }
}

if ($null -ne $buildFailure) {
    if ($cleanupFailures.Count -gt 0) {
        Write-Warning ("Windows Agent payload build also encountered cleanup or invariant failures:`n" +
            ($cleanupFailures -join [Environment]::NewLine))
    }
    throw $buildFailure
}
if ($cleanupFailures.Count -gt 0) {
    throw ("Windows Agent payload cleanup or invariant validation failed:`n" +
        ($cleanupFailures -join [Environment]::NewLine))
}
