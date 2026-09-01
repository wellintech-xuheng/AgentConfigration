[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$script:Failures = [Collections.Generic.List[string]]::new()
$script:Passes = [Collections.Generic.List[string]]::new()
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$builderPath = Join-Path $repoRoot 'commercial-license\scripts\Build-OnlineRelease.ps1'
$scriptDocumentationPath = Join-Path $repoRoot 'commercial-license\scripts\README.md'
$customerDocumentationPaths = @(
    (Join-Path $repoRoot 'README.md'),
    (Join-Path $repoRoot 'docs\commercial\WINDOWS-DOCKER-DEPLOYMENT.md'),
    (Join-Path $repoRoot 'docs\commercial\CUSTOMER-MANUAL-INSTALLATION.md')
)

function Assert-True([bool]$Condition, [string]$Message) {
    if ($Condition) { $script:Passes.Add($Message) }
    else { $script:Failures.Add($Message) }
}

function Add-Failure([string]$Message) {
    $script:Failures.Add($Message)
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Remove-TestOutput([string]$Path) {
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            return
        }
        catch {
            if ($attempt -eq 20) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

function Test-ForbiddenReleasePath([string]$RelativePath) {
    $normalized = $RelativePath.Replace('\', '/')
    return (
        $normalized -match '(?i)(^|/)(?:\.git|\.codegraph|node_modules|\.venv|venv|__pycache__|\.pytest_cache|\.mypy_cache|\.ruff_cache)(/|$)' -or
        $normalized -match '(?i)^commercial-license/(?:runtime|artifacts|private-issuer)(/|$)' -or
        ($normalized.StartsWith('docker/volumes/', [StringComparison]::OrdinalIgnoreCase) -and
            $normalized -notin @(
                'docker/volumes/myscale/config/users.d/custom_users_config.xml',
                'docker/volumes/oceanbase/init.d/vec_memory.sql',
                'docker/volumes/opensearch/opensearch_dashboards.yml',
                'docker/volumes/sandbox/conf/config.yaml',
                'docker/volumes/sandbox/conf/config.yaml.example'
            )) -or
        $normalized -match '(?i)(^|/)\.env$' -or
        $normalized -match '(?i)\.(?:pfx|p12|p7b|jks|keystore)$' -or
        $normalized -match '(?i)(^|/)(?:license\.json|activation\.dpapi|device-seed\.dpapi)$' -or
        $normalized -match '(?i)(^|/)(?:gitee|github|token|credentials?)\.txt$' -or
        $normalized -match '(?i)(^|/)\.(?:npmrc|pypirc|netrc)$'
    )
}

$builderExists = Test-Path -LiteralPath $builderPath -PathType Leaf
Assert-True -Condition $builderExists -Message 'Online release builder exists'
if ($builderExists) {
    $source = [IO.File]::ReadAllText($builderPath, [Text.UTF8Encoding]::new($false, $true))
    $tokens = $null
    $parseErrors = $null
    [void][Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$parseErrors)
    Assert-True -Condition ($parseErrors.Count -eq 0) -Message 'Online release builder parses as PowerShell'
    foreach ($parameter in @('RepositoryRoot', 'OutputRoot', 'ReleaseName', 'AllowDirty')) {
        Assert-True -Condition ($source -match ('(?i)\$' + [regex]::Escape($parameter) + '\b')) -Message "Online release builder exposes $parameter"
    }
    $safetyIndex = $source.IndexOf('Test-ReleaseSafety.ps1', [StringComparison]::OrdinalIgnoreCase)
    $inventoryIndex = $source.IndexOf('ls-files', [StringComparison]::OrdinalIgnoreCase)
    $copyIndex = $source.IndexOf('Copy-Item', [StringComparison]::OrdinalIgnoreCase)
    Assert-True -Condition ($safetyIndex -ge 0 -and $inventoryIndex -ge 0 -and $copyIndex -ge 0 -and $safetyIndex -lt $inventoryIndex -and $safetyIndex -lt $copyIndex) -Message 'Release safety runs before source inventory and copying'
    Assert-True -Condition ($source -match '(?i)ls-files[^\r\n]*--cached[^\r\n]*--others[^\r\n]*--exclude-standard') -Message 'Release inventory prefers tracked files and includes safe untracked development files'
    Assert-True -Condition ($source -match '(?i)sourceStatus\.Count\s+-gt\s+0\s+-and\s+-not\s+\$AllowDirty') -Message 'Production release rejects a dirty worktree unless development validation explicitly opts in'
    foreach ($boundary in @('.git', '.codegraph', 'node_modules', '.venv', 'commercial-license/runtime', 'commercial-license/artifacts', 'commercial-license/private-issuer', 'docker/volumes', '.env')) {
        Assert-True -Condition ($source.Contains($boundary, [StringComparison]::OrdinalIgnoreCase)) -Message "Release builder has an exclusion boundary for $boundary"
    }
    Assert-True -Condition ($source -match '(?i)Build-WindowsAgentPayload\.ps1') -Message 'Release builder invokes the Windows Agent payload builder'
    Assert-True -Condition ($source -notmatch '(?s)&\s*\$payloadBuilderPath.*?\$LASTEXITCODE') -Message 'Release builder trusts PowerShell exceptions and does not misread a cleanup command exit code'
    Assert-True -Condition ($source -match '(?i)release-manifest\.json') -Message 'Release builder emits a release manifest'
    Assert-True -Condition ($source -match '(?i)(?:ZipFile|Compress-Archive)') -Message 'Release builder emits a ZIP archive'
    Assert-True -Condition ($source -match '(?i)Get-FileHash[^\r\n]*SHA256') -Message 'Release builder emits SHA-256 evidence'
}

Assert-True -Condition (Test-Path -LiteralPath $scriptDocumentationPath -PathType Leaf) -Message 'Release-maintainer documentation exists'
if (Test-Path -LiteralPath $scriptDocumentationPath -PathType Leaf) {
    $scriptDocumentation = [IO.File]::ReadAllText($scriptDocumentationPath, [Text.UTF8Encoding]::new($false, $true))
    $normalizedScriptDocumentation = $scriptDocumentation -replace '\s+', ' '
    Assert-True -Condition ($normalizedScriptDocumentation -match 'Build-OnlineRelease\.ps1' -and
        $normalizedScriptDocumentation -match 'GitHub Releases' -and
        $normalizedScriptDocumentation -match '(?i)-AllowDirty.{0,160}(?:development|test)') -Message 'Maintainer documentation requires the generated ZIP and limits AllowDirty to development validation'
}
foreach ($documentationPath in $customerDocumentationPaths) {
    Assert-True -Condition (Test-Path -LiteralPath $documentationPath -PathType Leaf) -Message "Customer release documentation exists: $documentationPath"
    if (Test-Path -LiteralPath $documentationPath -PathType Leaf) {
        $documentation = [IO.File]::ReadAllText($documentationPath, [Text.UTF8Encoding]::new($false, $true))
        $normalizedDocumentation = $documentation -replace '\s+', ' '
        Assert-True -Condition ($normalizedDocumentation -match 'GitHub Releases' -and
            $normalizedDocumentation -match 'Source code' -and
            $normalizedDocumentation -match '(?i)(?:git clone|Download ZIP)' -and
            $normalizedDocumentation -match '(?i)预编译.{0,80}自包含.{0,80}Windows Agent' -and
            $normalizedDocumentation -match '(?i)不能(?:作为|完成).{0,80}(?:安装包|安装)' -and
            $normalizedDocumentation -match 'payload/windows-agent/manifest\.json' -and
            $normalizedDocumentation -match '(?i)(?:大小|size)' -and
            $normalizedDocumentation -match '(?i)SHA-256') -Message "Customer documentation rejects clone/source archives without the manifest-verified precompiled Agent: $documentationPath"
    }
}

if ($builderExists) {
    $temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $outputRoot = Join-Path $temporaryBase ('dify-commercial-online-release-contract-' + [guid]::NewGuid().ToString('N'))
    $releaseName = 'dify-commercial-contract-test'
    $releaseRoot = Join-Path $outputRoot $releaseName
    $zipPath = Join-Path $outputRoot ($releaseName + '.zip')
    $checksumPath = $zipPath + '.sha256'
    $sourceStatus = @(& git -C $repoRoot status --porcelain=v1 --untracked-files=all)
    if ($LASTEXITCODE -ne 0) {
        throw 'Unable to inspect the source worktree before the online release contract test.'
    }
    $sourceDirty = $sourceStatus.Count -gt 0
    $buildArguments = @{
        RepositoryRoot = $repoRoot
        OutputRoot = $outputRoot
        ReleaseName = $releaseName
    }
    if ($sourceDirty) {
        $buildArguments.AllowDirty = $true
    }
    try {
        & $builderPath @buildArguments

        Assert-True -Condition (Test-Path -LiteralPath $releaseRoot -PathType Container) -Message 'Release builder emits a customer directory'
        Assert-True -Condition (Test-Path -LiteralPath $zipPath -PathType Leaf) -Message 'Release builder emits a customer ZIP'
        Assert-True -Condition (Test-Path -LiteralPath $checksumPath -PathType Leaf) -Message 'Release builder emits a ZIP checksum file'

        $manifestPath = Join-Path $releaseRoot 'release-manifest.json'
        Assert-True -Condition (Test-Path -LiteralPath $manifestPath -PathType Leaf) -Message 'Customer directory contains release-manifest.json'
        if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
            $manifest = [IO.File]::ReadAllText($manifestPath, [Text.UTF8Encoding]::new($false, $true)) | ConvertFrom-Json
            Assert-True -Condition ([int]$manifest.schemaVersion -eq 1) -Message 'Release manifest schemaVersion is 1'
            Assert-True -Condition ([string]$manifest.product -ceq 'dify-commercial-online-release') -Message 'Release manifest product is frozen'
            Assert-True -Condition ([string]$manifest.releaseName -ceq $releaseName) -Message 'Release manifest binds the release name'
            $expectedInventoryMode = if ($sourceDirty) { 'working-tree' } else { 'git-archive-head' }
            Assert-True -Condition ([bool]$manifest.source.dirty -eq $sourceDirty) -Message 'Release manifest records whether its source worktree was dirty'
            Assert-True -Condition ([string]$manifest.source.inventoryMode -ceq $expectedInventoryMode) -Message "Release manifest records source inventory mode $expectedInventoryMode"
            Assert-True -Condition ([string]$manifest.agentPayload.manifestPath -ceq 'payload/windows-agent/manifest.json') -Message 'Release manifest records the Agent payload manifest path'
            Assert-True -Condition ([string]$manifest.agentPayload.entryPoint -ceq 'payload/windows-agent/CommercialLicense.WindowsAgent.Host.exe') -Message 'Release manifest records the Agent entry point'

            $listedFiles = @($manifest.content.files)
            Assert-True -Condition ([int]$manifest.content.fileCount -eq $listedFiles.Count) -Message 'Release manifest fileCount matches its content inventory'
            foreach ($requiredPath in @(
                'README.md',
                'docker/docker-compose.yaml',
                'commercial-license/scripts/Install-WindowsAgent.ps1',
                'commercial-license/scripts/Migrate-UnactivatedWindowsAgent.ps1',
                'commercial-license/scripts/Finalize-UnactivatedWindowsAgentMigration.ps1',
                'commercial-license/scripts/Recover-UnactivatedWindowsAgentMigration.ps1',
                'payload/windows-agent/manifest.json',
                'payload/windows-agent/CommercialLicense.WindowsAgent.Host.exe'
            )) {
                Assert-True -Condition ($listedFiles.path -ccontains $requiredPath) -Message "Release manifest contains required file: $requiredPath"
            }

            foreach ($file in $listedFiles) {
                $relativePath = [string]$file.path
                $candidate = Join-Path $releaseRoot $relativePath.Replace('/', [IO.Path]::DirectorySeparatorChar)
                if (Test-ForbiddenReleasePath -RelativePath $relativePath) {
                    Add-Failure -Message "Release manifest contains forbidden path: $relativePath"
                    continue
                }
                if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
                    Add-Failure -Message "Release manifest points to a missing file: $relativePath"
                    continue
                }
                if ([long]$file.size -ne (Get-Item -LiteralPath $candidate).Length) {
                    Add-Failure -Message "Release manifest size mismatch: $relativePath"
                }
                if ([string]$file.sha256 -cne (Get-Sha256 -Path $candidate)) {
                    Add-Failure -Message "Release manifest SHA-256 mismatch: $relativePath"
                }
            }
            Assert-True -Condition (-not ($listedFiles.path | Where-Object { Test-ForbiddenReleasePath -RelativePath ([string]$_) })) -Message 'Release manifest excludes every forbidden runtime and sensitive path'
        }

        if ((Test-Path -LiteralPath $zipPath -PathType Leaf) -and
            (Test-Path -LiteralPath $checksumPath -PathType Leaf)) {
            $checksumText = [IO.File]::ReadAllText($checksumPath, [Text.UTF8Encoding]::new($false, $true)).Trim()
            $expectedChecksumLine = (Get-Sha256 -Path $zipPath) + '  ' + [IO.Path]::GetFileName($zipPath)
            Assert-True -Condition ($checksumText -ceq $expectedChecksumLine) -Message 'ZIP checksum file matches the emitted archive'

            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                $entryNames = @($archive.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
                Assert-True -Condition ($entryNames -ccontains 'release-manifest.json') -Message 'ZIP contains release-manifest.json'
                Assert-True -Condition ($entryNames -ccontains 'payload/windows-agent/CommercialLicense.WindowsAgent.Host.exe') -Message 'ZIP contains the precompiled Agent'
                Assert-True -Condition (-not ($entryNames | Where-Object { Test-ForbiddenReleasePath -RelativePath $_ })) -Message 'ZIP excludes every forbidden runtime and sensitive path'
            }
            finally {
                $archive.Dispose()
            }
        }
    }
    catch {
        Add-Failure -Message "Online release build completes: $($_.Exception.Message)"
    }
    finally {
        if (Test-Path -LiteralPath $outputRoot) {
            $resolvedOutputRoot = [IO.Path]::GetFullPath($outputRoot)
            if (-not $resolvedOutputRoot.StartsWith($temporaryBase, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Refusing to clean release-test output outside the temporary directory: $resolvedOutputRoot"
            }
            try {
                Remove-TestOutput -Path $resolvedOutputRoot
            }
            catch {
                Add-Failure -Message "Online release test output cleanup completes: $($_.Exception.Message)"
            }
        }
    }
}

foreach ($message in $script:Passes) { Write-Host "[PASS] $message" }
foreach ($message in $script:Failures) { Write-Host "[FAIL] $message" }
Write-Host "Online release contract: $($script:Passes.Count) passed, $($script:Failures.Count) failed."
if ($script:Failures.Count -gt 0) { exit 1 }
exit 0
