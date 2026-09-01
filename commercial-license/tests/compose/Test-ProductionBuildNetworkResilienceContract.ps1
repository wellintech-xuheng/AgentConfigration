$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$apiDockerfilePath = Join-Path $repoRoot 'api\Dockerfile'
$webDockerfilePath = Join-Path $repoRoot 'web\Dockerfile'

function Assert-Match {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Content,
        [Parameter(Mandatory = $true)]
        [string]$Pattern,
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if ($Content -notmatch $Pattern) {
        throw "FAILED: $Message"
    }

    Write-Host "PASS: $Message"
}

$utf8 = [Text.UTF8Encoding]::new($false, $true)
$apiDockerfile = [IO.File]::ReadAllText($apiDockerfilePath, $utf8)
$webDockerfile = [IO.File]::ReadAllText($webDockerfilePath, $utf8)

Assert-Match -Content $apiDockerfile -Pattern '(?m)^ENV PIP_DEFAULT_TIMEOUT=600\s*$' -Message 'API pip read timeout supports slow customer networks before uv is installed'
Assert-Match -Content $apiDockerfile -Pattern '(?m)^ENV PIP_RETRIES=5\s*$' -Message 'API pip retries transient HTTP failures before uv is installed'
Assert-Match -Content $apiDockerfile -Pattern '(?ms)^RUN --mount=type=cache,id=dify-commercial-pip-v1,target=/root/\.cache/pip\s*\\\s*\r?\n\s+pip install uv==\$\{UV_VERSION\}\s*$' -Message 'API pip download cache is persisted across Docker builds'
Assert-Match -Content $apiDockerfile -Pattern '(?m)^ENV UV_HTTP_TIMEOUT=600\s*$' -Message 'API uv read timeout supports slow customer networks'
Assert-Match -Content $apiDockerfile -Pattern '(?m)^ENV UV_HTTP_RETRIES=5\s*$' -Message 'API uv retries transient HTTP failures'
Assert-Match -Content $apiDockerfile -Pattern '(?m)^ENV UV_LINK_MODE=copy\s*$' -Message 'API uv cache mount cannot leave cache-backed links in the image'
Assert-Match -Content $apiDockerfile -Pattern '(?ms)^RUN --mount=type=cache,id=dify-commercial-uv-v1,target=/root/\.cache/uv\s*\\\s*\r?\n\s+uv sync --frozen --no-dev --no-editable\s*$' -Message 'API uv download cache is persisted across Docker builds'

Assert-Match -Content $webDockerfile -Pattern '(?m)^ENV pnpm_config_fetch_timeout=600000\s*$' -Message 'Web registry reads allow ten minutes'
Assert-Match -Content $webDockerfile -Pattern '(?m)^ENV pnpm_config_fetch_retries=5\s*$' -Message 'Web registry requests retry transient failures'
Assert-Match -Content $webDockerfile -Pattern '--mount=type=cache,id=dify-commercial-pnpm-v2,target=/pnpm/store' -Message 'Web pnpm download cache is persisted across Docker builds'

Write-Host 'Production build network resilience contract passed.'
