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

function New-HexSecret([int]$ByteCount = 32) {
    $bytes = [byte[]]::new($ByteCount)
    [Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    return [Convert]::ToHexString($bytes).ToLowerInvariant()
}

function New-Base64UrlSecret([int]$ByteCount = 32) {
    $bytes = [byte[]]::new($ByteCount)
    [Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Set-EnvironmentValue([string]$Text, [string]$Name, [string]$Value) {
    $pattern = '(?m)^' + [Regex]::Escape($Name) + '=.*$'
    if (-not [Regex]::IsMatch($Text, $pattern)) {
        throw "Required setting is missing from docker/.env.example: $Name"
    }
    return [Regex]::Replace($Text, $pattern, "$Name=$Value", 1)
}

$dockerRoot = Join-Path $RepositoryRoot 'docker'
$envTemplate = Join-Path $dockerRoot '.env.example'
$envPath = Join-Path $dockerRoot '.env'
$commercialTemplate = Join-Path $dockerRoot 'envs\commercial-license.env.example'
$commercialPath = Join-Path $dockerRoot 'envs\commercial-license.env'

if (-not (Test-Path -LiteralPath $envTemplate) -or -not (Test-Path -LiteralPath $commercialTemplate)) {
    throw "Commercial deployment templates were not found below: $RepositoryRoot"
}
if (Test-Path -LiteralPath $envPath) {
    throw "Refusing to overwrite existing deployment configuration: $envPath"
}
if (Test-Path -LiteralPath $commercialPath) {
    throw "Refusing to overwrite existing commercial configuration: $commercialPath"
}

$codeExecutionKey = New-HexSecret
$weaviateApiKey = New-Base64UrlSecret 32
$databasePassword = New-HexSecret
$redisPassword = New-HexSecret
$text = [IO.File]::ReadAllText($envTemplate)
$replacements = [ordered]@{
    SECRET_KEY = New-HexSecret 48
    DB_PASSWORD = $databasePassword
    REDIS_PASSWORD = $redisPassword
    CELERY_BROKER_URL = "redis://:$redisPassword@redis:6379/1"
    WEAVIATE_API_KEY = $weaviateApiKey
    WEAVIATE_AUTHENTICATION_APIKEY_ALLOWED_KEYS = $weaviateApiKey
    CODE_EXECUTION_API_KEY = $codeExecutionKey
    SANDBOX_API_KEY = $codeExecutionKey
    PLUGIN_DAEMON_KEY = New-HexSecret 48
    PLUGIN_DIFY_INNER_API_KEY = New-HexSecret 48
    DIFY_AGENT_API_TOKEN = New-Base64UrlSecret 32
    DIFY_AGENT_SERVER_SECRET_KEY = New-Base64UrlSecret 32
}
foreach ($entry in $replacements.GetEnumerator()) {
    $text = Set-EnvironmentValue -Text $text -Name $entry.Key -Value $entry.Value
}

$utf8 = [Text.UTF8Encoding]::new($false)
[IO.File]::WriteAllText($envPath, $text, $utf8)
[IO.File]::WriteAllText($commercialPath, [IO.File]::ReadAllText($commercialTemplate), $utf8)

Write-Host 'Commercial deployment configuration created with fresh local secrets.'
Write-Host "Dify configuration: $envPath"
Write-Host "License configuration: $commercialPath"
Write-Host 'These files are Git-ignored. Keep an encrypted backup and never commit them.'
