[CmdletBinding()]
param(
    [string]$RepositoryRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this script with pwsh.'
}
if (-not $RepositoryRoot) {
    $RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
}

Push-Location $RepositoryRoot
try {
    $files = @(& git ls-files --cached --others --exclude-standard)
    if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate release files with Git.' }

    $forbiddenPaths = @(
        '(?i)(^|/)commercial-license/(private-issuer|runtime|artifacts)(/|$)',
        '(?i)(^|/)\.env$',
        '(?i)\.(pfx|p12|p7b|jks|keystore)$',
        '(?i)(^|/)(license\.json|activation\.dpapi|device-seed\.dpapi)$',
        '(?i)\.(sqlite|sqlite3|db|dump)$'
    )
    $pathFailures = foreach ($file in $files) {
        $normalized = $file -replace '\\', '/'
        $allowedVolumeConfig = $normalized -in @(
            'docker/volumes/myscale/config/users.d/custom_users_config.xml',
            'docker/volumes/oceanbase/init.d/vec_memory.sql',
            'docker/volumes/opensearch/opensearch_dashboards.yml',
            'docker/volumes/sandbox/conf/config.yaml',
            'docker/volumes/sandbox/conf/config.yaml.example'
        )
        if (($normalized.StartsWith('docker/volumes/', [StringComparison]::OrdinalIgnoreCase) -and -not $allowedVolumeConfig) -or
            $forbiddenPaths.Where({ $normalized -match $_ }, 'First').Count -gt 0) { $file }
    }
    if ($pathFailures) {
        throw "Forbidden release paths found:`n$($pathFailures -join [Environment]::NewLine)"
    }

    $privateKeyMarkers = @(
        ('BEGIN ' + 'PRIVATE KEY'),
        ('BEGIN RSA ' + 'PRIVATE KEY'),
        ('BEGIN EC ' + 'PRIVATE KEY'),
        ('BEGIN OPENSSH ' + 'PRIVATE KEY'),
        ('BEGIN ENCRYPTED ' + 'PRIVATE KEY')
    )
    $binaryExtensions = @(
        '.7z', '.avi', '.bin', '.bmp', '.dll', '.doc', '.docx', '.eot', '.exe', '.gif', '.gz',
        '.ico', '.jar', '.jpeg', '.jpg', '.mov', '.mp3', '.mp4', '.pdf', '.png', '.so', '.tar',
        '.tif', '.tiff', '.ttf', '.wav', '.webm', '.webp', '.woff', '.woff2', '.xls', '.xlsx', '.zip'
    )
    $secretFailures = [Collections.Generic.List[string]]::new()
    $contentScanCount = 0
    foreach ($file in $files) {
        $normalized = $file -replace '\\', '/'
        $path = Join-Path $RepositoryRoot $file
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        $item = Get-Item -LiteralPath $path
        if ($item.Length -gt 2MB -or $binaryExtensions -contains $item.Extension.ToLowerInvariant()) { continue }
        try {
            $content = [IO.File]::ReadAllText($path)
            $contentScanCount++
        }
        catch {
            throw "Unable to scan candidate text file '$file': $($_.Exception.Message)"
        }
        foreach ($marker in $privateKeyMarkers) {
            if ($content.Contains($marker, [StringComparison]::Ordinal)) {
                $secretFailures.Add("$file contains a private-key PEM marker")
                break
            }
        }
        if ($normalized.StartsWith('examples/dsl/', [StringComparison]::Ordinal) -and
            $content -match '(?i)(api[_-]?key|password|secret)\s*:\s*(?![\s"'']*(|__CONFIGURE_|null|false))\S+') {
            $secretFailures.Add("$file contains a non-placeholder credential-like DSL value")
        }
    }
    if ($secretFailures.Count -gt 0) {
        throw "Sensitive release content found:`n$($secretFailures -join [Environment]::NewLine)"
    }

    & git diff --check
    if ($LASTEXITCODE -ne 0) { throw 'git diff --check failed.' }
    Write-Host "Release path scan passed for $($files.Count) tracked/unignored files."
    Write-Host "Release content scan passed for $contentScanCount candidate text files (files larger than 2 MiB and known binary extensions excluded)."
}
finally {
    Pop-Location
}
