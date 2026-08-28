[CmdletBinding()]
param(
    [string]$OutputDirectory,
    [string[]]$Image = @(
        'dify-commercial-api:local',
        'dify-commercial-web:local',
        'dify-commercial-license-gateway:local'
    )
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    throw 'PowerShell 7.4 or later is required. Run this script with pwsh.'
}
$OutputDirectory = if ($OutputDirectory) { $OutputDirectory } else { Join-Path $PSScriptRoot '..\artifacts\sbom' }
$repositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDirectory)
$temporaryDirectory = Join-Path $resolvedOutput '.scout-temp'

New-Item -ItemType Directory -Path $resolvedOutput -Force | Out-Null
New-Item -ItemType Directory -Path $temporaryDirectory -Force | Out-Null

$images = @($Image | Where-Object { $_ } | Sort-Object -Unique)
if ($images.Count -eq 0) {
    throw 'At least one release image must be supplied with -Image.'
}
$originalTemp = $env:TEMP
$originalTmp = $env:TMP
try {
    # Docker Scout expands image layers under the process temporary directory.
    # Keep that potentially large working set beside the ignored release output
    # instead of consuming the Windows system drive.
    $env:TEMP = $temporaryDirectory
    $env:TMP = $temporaryDirectory

    foreach ($image in $images) {
        & docker image inspect $image *> $null
        if ($LASTEXITCODE -ne 0) {
            throw "Required release image is not present locally: $image"
        }

        $safeName = $image -replace '[^A-Za-z0-9._-]', '_'
        $destination = Join-Path $resolvedOutput "$safeName.spdx.json"
        & docker scout sbom --format spdx --output $destination "local://$image"
        if ($LASTEXITCODE -ne 0) {
            throw "SBOM generation failed for image: $image"
        }
    }
}
finally {
    $env:TEMP = $originalTemp
    $env:TMP = $originalTmp
    if (Test-Path -LiteralPath $temporaryDirectory) {
        Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force
    }
}

Write-Host "Generated $($images.Count) SPDX SBOM files in $resolvedOutput"
