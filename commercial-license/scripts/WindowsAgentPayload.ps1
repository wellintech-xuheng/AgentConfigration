Set-StrictMode -Version Latest

function Assert-WindowsAgentPayloadJsonProperties {
    param(
        [Parameter(Mandatory)]
        [System.Text.Json.JsonElement]$JsonObject,
        [Parameter(Mandatory)]
        [string[]]$ExpectedProperties,
        [Parameter(Mandatory)]
        [string]$Context
    )

    if ($JsonObject.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
        throw "$Context must be a JSON object."
    }

    $actualProperties = @($JsonObject.EnumerateObject() | ForEach-Object { $_.Name })
    foreach ($propertyName in $actualProperties) {
        if (-not ($ExpectedProperties -ccontains $propertyName)) {
            throw "$Context contains an unsupported property: $propertyName"
        }
    }
    foreach ($propertyName in $ExpectedProperties) {
        if (@($actualProperties | Where-Object { $_ -ceq $propertyName }).Count -ne 1) {
            throw "$Context must contain exactly one '$propertyName' property."
        }
    }
}

function Copy-ValidatedWindowsAgentPayload {
    param(
        [Parameter(Mandatory)]
        [string]$PayloadRoot,
        [Parameter(Mandatory)]
        [string]$StagingRoot
    )

    if (-not (Test-Path -LiteralPath $PayloadRoot -PathType Container)) {
        throw "Windows Agent payload directory not found: $PayloadRoot"
    }
    if (-not (Test-Path -LiteralPath $StagingRoot -PathType Container)) {
        throw "Windows Agent staging directory not found: $StagingRoot"
    }
    foreach ($directory in @($PayloadRoot, $StagingRoot)) {
        $directoryItem = Get-Item -LiteralPath $directory -Force
        if (($directoryItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Windows Agent payload processing refuses a reparse-point directory: $directory"
        }
    }

    $expectedPayloadEntries = @(
        'CommercialLicense.WindowsAgent.Host.exe',
        'manifest.json'
    )
    $payloadEntries = @(Get-ChildItem -LiteralPath $PayloadRoot -Force)
    if ($payloadEntries.Count -ne $expectedPayloadEntries.Count) {
        throw 'Windows Agent payload directory must contain exactly the executable and manifest.json.'
    }
    foreach ($payloadEntry in $payloadEntries) {
        if ($payloadEntry.PSIsContainer -or -not ($expectedPayloadEntries -ccontains $payloadEntry.Name)) {
            throw "Windows Agent payload directory contains an unsupported entry: $($payloadEntry.Name)"
        }
    }

    $manifestPath = Join-Path $PayloadRoot 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "Windows Agent payload manifest not found: $manifestPath"
    }

    $manifestItem = Get-Item -LiteralPath $manifestPath -Force
    if (($manifestItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'Windows Agent payload manifest must not be a symbolic link or reparse point.'
    }
    if ($manifestItem.Length -le 0 -or $manifestItem.Length -gt 65536) {
        throw 'Windows Agent payload manifest size is invalid.'
    }

    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    try {
        $manifestText = $utf8.GetString([IO.File]::ReadAllBytes($manifestPath))
        $jsonOptions = [System.Text.Json.JsonDocumentOptions]::new()
        $jsonOptions.AllowTrailingCommas = $false
        $jsonOptions.CommentHandling = [System.Text.Json.JsonCommentHandling]::Disallow
        $jsonOptions.MaxDepth = 8
        $manifestDocument = [System.Text.Json.JsonDocument]::Parse($manifestText, $jsonOptions)
    }
    catch {
        throw "Windows Agent payload manifest is not strict UTF-8 JSON: $($_.Exception.Message)"
    }

    try {
        $manifest = $manifestDocument.RootElement
        Assert-WindowsAgentPayloadJsonProperties -JsonObject $manifest `
            -ExpectedProperties @('schemaVersion', 'product', 'runtime', 'entryPoint', 'files') `
            -Context 'Windows Agent payload manifest'

        $schemaVersion = 0
        if (-not $manifest.GetProperty('schemaVersion').TryGetInt32([ref]$schemaVersion) -or $schemaVersion -ne 1) {
            throw 'Windows Agent payload manifest schemaVersion must be the integer 1.'
        }
        if ($manifest.GetProperty('product').ValueKind -ne [System.Text.Json.JsonValueKind]::String -or
            $manifest.GetProperty('product').GetString() -cne 'dify-commercial-windows-agent') {
            throw "Windows Agent payload manifest product must be 'dify-commercial-windows-agent'."
        }
        if ($manifest.GetProperty('runtime').ValueKind -ne [System.Text.Json.JsonValueKind]::String -or
            $manifest.GetProperty('runtime').GetString() -cne 'win-x64') {
            throw "Windows Agent payload manifest runtime must be 'win-x64'."
        }

        $executableName = 'CommercialLicense.WindowsAgent.Host.exe'
        if ($manifest.GetProperty('entryPoint').ValueKind -ne [System.Text.Json.JsonValueKind]::String -or
            $manifest.GetProperty('entryPoint').GetString() -cne $executableName) {
            throw "Windows Agent payload manifest entryPoint must be '$executableName'."
        }

        $files = $manifest.GetProperty('files')
        if ($files.ValueKind -ne [System.Text.Json.JsonValueKind]::Array -or $files.GetArrayLength() -ne 1) {
            throw 'Windows Agent payload manifest files must contain exactly one file.'
        }
        $file = @($files.EnumerateArray())[0]
        Assert-WindowsAgentPayloadJsonProperties -JsonObject $file `
            -ExpectedProperties @('path', 'size', 'sha256') `
            -Context 'Windows Agent payload manifest file entry'

        if ($file.GetProperty('path').ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
            throw 'Windows Agent payload file path must be a string.'
        }
        $relativePath = $file.GetProperty('path').GetString()
        if ($relativePath -cne $executableName -or
            [IO.Path]::IsPathRooted($relativePath) -or
            $relativePath -match '[\\/]' -or
            $relativePath -in @('.', '..')) {
            throw "Windows Agent payload file path must be the relative file name '$executableName'."
        }

        $expectedSize = [long]0
        if (-not $file.GetProperty('size').TryGetInt64([ref]$expectedSize) -or $expectedSize -le 0) {
            throw 'Windows Agent payload file size must be a positive integer.'
        }
        if ($file.GetProperty('sha256').ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
            throw 'Windows Agent payload file sha256 must be a string.'
        }
        $expectedHash = $file.GetProperty('sha256').GetString()
        if ($expectedHash -cnotmatch '^[0-9a-f]{64}$') {
            throw 'Windows Agent payload file sha256 must be 64 lowercase hexadecimal characters.'
        }

        $sourcePath = Join-Path $PayloadRoot $relativePath
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
            throw "Windows Agent payload file not found: $sourcePath"
        }
        $sourceItem = Get-Item -LiteralPath $sourcePath -Force
        if (($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'Windows Agent payload executable must not be a symbolic link or reparse point.'
        }
        if ($sourceItem.Length -ne $expectedSize) {
            throw "Windows Agent payload executable size mismatch. Expected $expectedSize, found $($sourceItem.Length)."
        }
        $sourceHash = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($sourceHash -cne $expectedHash) {
            throw 'Windows Agent payload executable SHA-256 mismatch.'
        }

        $stagedPath = Join-Path $StagingRoot $relativePath
        Copy-Item -LiteralPath $sourcePath -Destination $stagedPath
        $stagedItem = Get-Item -LiteralPath $stagedPath -Force
        $stagedHash = (Get-FileHash -LiteralPath $stagedPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($stagedItem.Length -ne $expectedSize -or $stagedHash -cne $expectedHash) {
            throw 'Windows Agent staged executable failed integrity verification.'
        }

        return $stagedPath
    }
    finally {
        if ($null -ne $manifestDocument) {
            $manifestDocument.Dispose()
        }
    }
}
