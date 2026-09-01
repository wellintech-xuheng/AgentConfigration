[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$script:Failures = [Collections.Generic.List[string]]::new()
$script:Passes = [Collections.Generic.List[string]]::new()
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$installerPath = Join-Path $repoRoot 'commercial-license\scripts\Install-WindowsAgent.ps1'
$machineCodePath = Join-Path $repoRoot 'commercial-license\scripts\Get-MachineCode.ps1'
$upgradePath = Join-Path $repoRoot 'commercial-license\scripts\Upgrade-WindowsAgent.ps1'
$migrationPath = Join-Path $repoRoot 'commercial-license\scripts\Migrate-UnactivatedWindowsAgent.ps1'
$payloadHelperPath = Join-Path $repoRoot 'commercial-license\scripts\WindowsAgentPayload.ps1'
$builderPath = Join-Path $repoRoot 'commercial-license\scripts\Build-WindowsAgentPayload.ps1'
$gatewayDockerfilePath = Join-Path $repoRoot 'commercial-license\Dockerfile.gateway'
$lockPaths = @(
    (Join-Path $repoRoot 'commercial-license\src\CommercialLicense.Core\packages.lock.json'),
    (Join-Path $repoRoot 'commercial-license\src\CommercialLicense.WindowsAgent\packages.lock.json'),
    (Join-Path $repoRoot 'commercial-license\src\CommercialLicense.WindowsAgent.Host\packages.lock.json')
)

function Assert-True([bool]$Condition, [string]$Message) {
    if ($Condition) {
        $script:Passes.Add($Message)
    }
    else {
        $script:Failures.Add($Message)
    }
}

function Add-Failure([string]$Message) {
    $script:Failures.Add($Message)
}

function Read-PowerShellSource([string]$Path, [string]$Label) {
    Assert-True -Condition (Test-Path -LiteralPath $Path -PathType Leaf) -Message "$Label exists"
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }

    $source = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
    $tokens = $null
    $parseErrors = $null
    [void][Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$parseErrors)
    Assert-True -Condition ($parseErrors.Count -eq 0) -Message "$Label parses as PowerShell"
    return $source
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Assert-Manifest([string]$PayloadRoot) {
    $manifestPath = Join-Path $PayloadRoot 'manifest.json'
    $executablePath = Join-Path $PayloadRoot 'CommercialLicense.WindowsAgent.Host.exe'
    Assert-True -Condition (Test-Path -LiteralPath $manifestPath -PathType Leaf) -Message 'Payload builder emits manifest.json'
    Assert-True -Condition (Test-Path -LiteralPath $executablePath -PathType Leaf) -Message 'Payload builder emits the precompiled Agent executable'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $executablePath -PathType Leaf)) {
        return
    }

    try {
        $manifest = [IO.File]::ReadAllText($manifestPath, [Text.UTF8Encoding]::new($false, $true)) | ConvertFrom-Json
        $topLevelNames = @($manifest.PSObject.Properties.Name | Sort-Object)
        $expectedTopLevelNames = @('entryPoint', 'files', 'product', 'runtime', 'schemaVersion') | Sort-Object
        Assert-True -Condition (($topLevelNames -join "`n") -ceq ($expectedTopLevelNames -join "`n")) -Message 'Payload manifest has only the frozen top-level fields'
        Assert-True -Condition ([int]$manifest.schemaVersion -eq 1) -Message 'Payload manifest schemaVersion is 1'
        Assert-True -Condition ([string]$manifest.product -ceq 'dify-commercial-windows-agent') -Message 'Payload manifest product is frozen'
        Assert-True -Condition ([string]$manifest.runtime -ceq 'win-x64') -Message 'Payload manifest runtime is win-x64'
        Assert-True -Condition ([string]$manifest.entryPoint -ceq 'CommercialLicense.WindowsAgent.Host.exe') -Message 'Payload manifest entryPoint is frozen'
        Assert-True -Condition (@($manifest.files).Count -eq 1) -Message 'Payload manifest contains exactly one file'
        if (@($manifest.files).Count -eq 1) {
            $file = @($manifest.files)[0]
            $fileNames = @($file.PSObject.Properties.Name | Sort-Object)
            $expectedFileNames = @('path', 'sha256', 'size') | Sort-Object
            Assert-True -Condition (($fileNames -join "`n") -ceq ($expectedFileNames -join "`n")) -Message 'Payload file record has only path, size and sha256'
            Assert-True -Condition ([string]$file.path -ceq 'CommercialLicense.WindowsAgent.Host.exe') -Message 'Payload file record names the Agent executable'
            Assert-True -Condition ([long]$file.size -eq (Get-Item -LiteralPath $executablePath).Length) -Message 'Payload file size matches the executable'
            Assert-True -Condition ([string]$file.sha256 -cmatch '^[0-9a-f]{64}$') -Message 'Payload file hash is lowercase SHA-256'
            Assert-True -Condition ([string]$file.sha256 -ceq (Get-Sha256 -Path $executablePath)) -Message 'Payload file hash matches the executable bytes'
        }
    }
    catch {
        Add-Failure -Message "Payload manifest is strict valid JSON: $($_.Exception.Message)"
    }
}

function Assert-RejectsUnexpectedPayloadEntries(
    [string]$CaseName,
    [scriptblock]$AddUnexpectedEntry
) {
    $temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $fixtureRoot = Join-Path $temporaryBase ('dify-commercial-payload-negative-' + [guid]::NewGuid().ToString('N'))
    $payloadRoot = Join-Path $fixtureRoot 'payload'
    $stagingRoot = Join-Path $fixtureRoot 'staging'
    try {
        New-Item -ItemType Directory -Path $payloadRoot, $stagingRoot | Out-Null
        $executablePath = Join-Path $payloadRoot 'CommercialLicense.WindowsAgent.Host.exe'
        $executableBytes = [byte[]](1..64)
        [IO.File]::WriteAllBytes($executablePath, $executableBytes)
        $manifest = [ordered]@{
            schemaVersion = 1
            product = 'dify-commercial-windows-agent'
            runtime = 'win-x64'
            entryPoint = 'CommercialLicense.WindowsAgent.Host.exe'
            files = @(
                [ordered]@{
                    path = 'CommercialLicense.WindowsAgent.Host.exe'
                    size = $executableBytes.Length
                    sha256 = Get-Sha256 -Path $executablePath
                }
            )
        }
        [IO.File]::WriteAllText(
            (Join-Path $payloadRoot 'manifest.json'),
            ($manifest | ConvertTo-Json -Depth 4) + "`n",
            [Text.UTF8Encoding]::new($false)
        )
        & $AddUnexpectedEntry $payloadRoot

        $rejected = $false
        try {
            Copy-ValidatedWindowsAgentPayload -PayloadRoot $payloadRoot -StagingRoot $stagingRoot | Out-Null
        }
        catch {
            $rejected = $true
        }
        Assert-True -Condition $rejected -Message "Payload validator rejects $CaseName"
    }
    finally {
        if (Test-Path -LiteralPath $fixtureRoot) {
            $resolvedFixtureRoot = [IO.Path]::GetFullPath($fixtureRoot)
            if (-not $resolvedFixtureRoot.StartsWith($temporaryBase, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Refusing to clean payload fixture outside the temporary directory: $resolvedFixtureRoot"
            }
            Remove-Item -LiteralPath $resolvedFixtureRoot -Recurse -Force
        }
    }
}

function Assert-CustomerPayloadConsumer(
    [string]$Source,
    [string]$Label
) {
    Assert-True -Condition ($Source -notmatch '(?im)^\s*&?\s*dotnet(?:\.exe)?\s+(?:restore|publish)\b') -Message "$Label never restores or publishes .NET projects on the customer machine"
    Assert-True -Condition ($Source -match "(?i)'payload[\\/]windows-agent'") -Message "$Label resolves the release-root payload directory"
    Assert-True -Condition ($Source -match '(?im)^\s*\.\s+\$payloadHelper\s*$') -Message "$Label dot-sources the shared payload validator"

    $tokens = $null
    $parseErrors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Source, [ref]$tokens, [ref]$parseErrors)
    $validatorCalls = @($ast.FindAll({
        param($node)
        if ($node -isnot [Management.Automation.Language.CommandAst] -or
            $node.GetCommandName() -cne 'Copy-ValidatedWindowsAgentPayload') {
            return $false
        }
        $parent = $node.Parent
        while ($null -ne $parent) {
            if ($parent -is [Management.Automation.Language.FunctionDefinitionAst]) { return $false }
            $parent = $parent.Parent
        }
        return $true
    }, $true)) | Select-Object -First 1
    Assert-True -Condition ($null -ne $validatorCalls) -Message "$Label invokes the shared payload validator"

    $persistentMutations = @($ast.FindAll({
        param($node)
        if ($node -isnot [Management.Automation.Language.CommandAst]) { return $false }
        $parent = $node.Parent
        while ($null -ne $parent) {
            if ($parent -is [Management.Automation.Language.FunctionDefinitionAst]) { return $false }
            $parent = $parent.Parent
        }
        $name = $node.GetCommandName()
        $text = $node.Extent.Text
        return (
            ($name -ceq 'New-Item' -and $text -match '(?i)\$(?:InstallRoot|StateRoot|dockerSecrets|backupRoot|transactionRoot)') -or
            $name -in @('Copy-Item', 'Write-UpgradeManifest', 'New-SelfSignedCertificate', 'New-Service', 'New-NetFirewallRule', 'Stop-Service')
        )
    }, $true))
    $validatorCall = $validatorCalls | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1
    $persistentMutation = $persistentMutations | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1
    $validatorCallIndex = if ($null -ne $validatorCall) { $validatorCall.Extent.StartOffset } else { -1 }
    $persistentMutationIndex = if ($null -ne $persistentMutation) { $persistentMutation.Extent.StartOffset } else { -1 }
    Assert-True -Condition ($null -ne $validatorCall -and $null -ne $persistentMutation -and $validatorCallIndex -lt $persistentMutationIndex) -Message "$Label validates manifest, size and hash before its first persistent mutation"
}

$payloadHelper = Read-PowerShellSource -Path $payloadHelperPath -Label 'Shared Windows Agent payload validator'
if ($null -ne $payloadHelper) {
    $helperTokens = $null
    $helperParseErrors = $null
    $helperAst = [Management.Automation.Language.Parser]::ParseInput($payloadHelper, [ref]$helperTokens, [ref]$helperParseErrors)
    $validator = @($helperAst.FindAll({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Name -ceq 'Copy-ValidatedWindowsAgentPayload'
    }, $true)) | Select-Object -First 1
    Assert-True -Condition ($null -ne $validator) -Message 'Shared helper defines Copy-ValidatedWindowsAgentPayload'
    if ($null -ne $validator) {
        $body = $validator.Body.Extent.Text
        foreach ($requiredText in @('manifest.json', 'schemaVersion', 'dify-commercial-windows-agent', 'win-x64', 'entryPoint', 'CommercialLicense.WindowsAgent.Host.exe', 'files', 'size', 'sha256', 'Get-FileHash')) {
            Assert-True -Condition ($body.Contains($requiredText, [StringComparison]::OrdinalIgnoreCase)) -Message "Payload validator enforces $requiredText"
        }
        Assert-True -Condition ($body -match '(?i)(?:GetArrayLength\(\)|files[^\r\n]*(?:Count|\.count))[^\r\n]*(?:-ne|-eq)\s*1') -Message 'Payload validator requires exactly one manifest file record'
        Assert-True -Condition ($body -match '(?i)(?:Get-Item|FileInfo|\.Length)') -Message 'Payload validator checks the declared file size'
    }

    . $payloadHelperPath
    Assert-RejectsUnexpectedPayloadEntries -CaseName 'an extra physical file' -AddUnexpectedEntry {
        param($payloadRoot)
        [IO.File]::WriteAllText(
            (Join-Path $payloadRoot 'unexpected.txt'),
            'unexpected',
            [Text.UTF8Encoding]::new($false)
        )
    }
    Assert-RejectsUnexpectedPayloadEntries -CaseName 'an extra physical subdirectory' -AddUnexpectedEntry {
        param($payloadRoot)
        New-Item -ItemType Directory -Path (Join-Path $payloadRoot 'unexpected-directory') | Out-Null
    }
}

$installer = Read-PowerShellSource -Path $installerPath -Label 'Windows Agent installer'
if ($null -ne $installer) {
    Assert-CustomerPayloadConsumer -Source $installer -Label 'Installer'

    $installerTokens = $null
    $installerParseErrors = $null
    $installerAst = [Management.Automation.Language.Parser]::ParseInput(
        $installer,
        [ref]$installerTokens,
        [ref]$installerParseErrors
    )
    $targetGuard = @($installerAst.FindAll({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Name -match '(?i)Assert-.*Install.*Targets.*Absent'
    }, $true)) | Select-Object -First 1
    Assert-True -Condition ($null -ne $targetGuard) -Message 'Installer defines a pre-existing target-file guard'
    if ($null -ne $targetGuard) {
        $guardBody = $targetGuard.Body.Extent.Text
        Assert-True -Condition ($guardBody -match '(?i)Test-Path\s+-LiteralPath\s+\$path' -and
            $guardBody -match '(?i)throw') -Message 'Installer target guard rejects every pre-existing literal target path'

        $guardCall = @($installerAst.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -ceq $targetGuard.Name
        }, $true)) | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1
        $payloadCopyCall = @($installerAst.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -ceq 'Copy-ValidatedWindowsAgentPayload'
        }, $true)) | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1
        $guardCallText = if ($null -ne $guardCall) { $guardCall.Extent.Text } else { '' }
        foreach ($targetName in @(
            'CommercialLicense.WindowsAgent.Host.exe',
            'agent-ca.cer',
            'gateway-client.pfx',
            'gateway-client-password'
        )) {
            Assert-True -Condition $guardCallText.Contains($targetName, [StringComparison]::Ordinal) -Message "Installer target guard covers pre-existing $targetName"
        }
        Assert-True -Condition ($null -ne $guardCall -and $null -ne $payloadCopyCall -and
            $guardCall.Extent.StartOffset -lt $payloadCopyCall.Extent.StartOffset) -Message 'Installer rejects pre-existing target files before payload copying or persistent mutation'
    }

    $aclFunction = @($installerAst.FindAll({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Name -ceq 'Set-PrivateDirectoryAcl'
    }, $true)) | Select-Object -First 1
    $aclBody = if ($null -ne $aclFunction) { $aclFunction.Body.Extent.Text } else { '' }
    $icaclsCallCount = [regex]::Matches($aclBody, '(?i)\bicacls\.exe\b').Count
    $icaclsExitCheckCount = [regex]::Matches($aclBody, '(?i)\$LASTEXITCODE\s+-ne\s+0').Count
    Assert-True -Condition ($icaclsCallCount -gt 0 -and
        $icaclsExitCheckCount -eq $icaclsCallCount -and
        [regex]::Matches($aclBody, '(?i)throw').Count -ge $icaclsCallCount) -Message 'Installer checks every icacls exit code and fails closed before continuing'

    $installCopyIndex = $installer.IndexOf('Copy-Item -LiteralPath $stagedExecutable', [StringComparison]::Ordinal)
    $provisionIndex = $installer.IndexOf('& $executable provision', [StringComparison]::Ordinal)
    $postCopyPreProvision = if ($installCopyIndex -ge 0 -and $provisionIndex -gt $installCopyIndex) {
        $installer.Substring($installCopyIndex, $provisionIndex - $installCopyIndex)
    }
    else { '' }
    Assert-True -Condition ($postCopyPreProvision -match '(?is)Get-FileHash.{0,160}\$stagedExecutable' -and
        $postCopyPreProvision -match '(?is)Get-FileHash.{0,160}(?:\$installedExecutable|\$executable|CommercialLicense\.WindowsAgent\.Host\.exe)' -and
        $postCopyPreProvision -match '(?i)SHA256' -and
        $postCopyPreProvision -match '(?i)throw') -Message 'Installer verifies the installed Agent SHA-256 against the staged payload before provisioning'
}
$machineCode = Read-PowerShellSource -Path $machineCodePath -Label 'Machine code request tool'
if ($null -ne $machineCode) {
    Assert-True -Condition ($machineCode -match '(?i)WindowsPrincipal' -and
        $machineCode -match '(?i)WindowsBuiltInRole.*Administrator' -and
        $machineCode -match '(?i)elevated.*pwsh') -Message 'Machine code tool fails early with an explicit elevated-pwsh requirement'
    $elevationCheckIndex = $machineCode.IndexOf('WindowsPrincipal', [StringComparison]::Ordinal)
    $protectedExecutableCheckIndex = $machineCode.IndexOf('Test-Path -LiteralPath $executable', [StringComparison]::Ordinal)
    Assert-True -Condition ($elevationCheckIndex -ge 0 -and
        $protectedExecutableCheckIndex -gt $elevationCheckIndex) -Message 'Machine code tool checks elevation before probing the protected Agent executable'
}
$upgrade = Read-PowerShellSource -Path $upgradePath -Label 'Windows Agent upgrade tool'
if ($null -ne $upgrade) {
    Assert-CustomerPayloadConsumer -Source $upgrade -Label 'Upgrade tool'
}
$migration = Read-PowerShellSource -Path $migrationPath -Label 'Unactivated Windows Agent migration tool'
if ($null -ne $migration) {
    Assert-CustomerPayloadConsumer -Source $migration -Label 'Unactivated migration tool'
}

$gatewayDockerfileExists = Test-Path -LiteralPath $gatewayDockerfilePath -PathType Leaf
Assert-True -Condition $gatewayDockerfileExists -Message 'Gateway Dockerfile exists'
if ($gatewayDockerfileExists) {
    $gatewayDockerfile = [IO.File]::ReadAllText($gatewayDockerfilePath, [Text.UTF8Encoding]::new($false, $true))
    Assert-True -Condition ($gatewayDockerfile -match '(?im)^COPY\s+src/CommercialLicense\.Core/\s+src/CommercialLicense\.Core/\s*$') -Message 'Gateway Docker context reads the repository Core project and lock file'
    Assert-True -Condition ($gatewayDockerfile -match '(?im)^RUN\s+dotnet\s+restore\s+src/CommercialLicense\.Gateway/CommercialLicense\.Gateway\.csproj\s+--locked-mode\s*$') -Message 'Gateway restore remains locked against the repository lock files'
}

$allLocksExist = $true
$beforeHashes = @{}
foreach ($lockPath in $lockPaths) {
    $exists = Test-Path -LiteralPath $lockPath -PathType Leaf
    Assert-True -Condition $exists -Message "Source lock file exists: $lockPath"
    if ($exists) {
        $beforeHashes[$lockPath] = Get-Sha256 -Path $lockPath
    }
    else {
        $allLocksExist = $false
    }
}

$builder = Read-PowerShellSource -Path $builderPath -Label 'Windows Agent payload builder'
if ($null -ne $builder -and $allLocksExist) {
    Assert-True -Condition ($builder -match '(?i)OutputRoot') -Message 'Payload builder accepts an isolated release output root'
    $sourceItemsBlock = [regex]::Match($builder, '(?is)\$sourceItems\s*=\s*@\((?<items>.*?)\)')
    Assert-True -Condition ($sourceItemsBlock.Success -and
        $sourceItemsBlock.Groups['items'].Value -match "(?im)^\s*'global\.json'\s*,?\s*$") -Message 'Payload builder copies commercial-license/global.json into the isolated source root'
    Assert-True -Condition ($builder -match '(?i)isolatedHostProject') -Message 'Payload builder defines an isolated Host project path'
    Assert-True -Condition ($builder -match '(?im)^\s*&\s+[^\r\n]+\s+restore\s+\$isolatedHostProject\b') -Message 'Payload restore runs only against the isolated Host project'
    Assert-True -Condition ($builder -match '(?im)^\s*&\s+[^\r\n]+\s+publish\s+\$isolatedHostProject\b') -Message 'Payload publish runs only against the isolated Host project'
    Assert-True -Condition ($builder -notmatch '(?im)^\s*&\s+[^\r\n]+\s+(?:restore|publish)\s+\$hostProject\b') -Message 'Payload build never restores or publishes the repository Host project'
    $pushLocationIndex = $builder.IndexOf('Push-Location $isolatedSourceRoot', [StringComparison]::OrdinalIgnoreCase)
    $effectiveSdkIndex = $builder.IndexOf('--version', [StringComparison]::OrdinalIgnoreCase)
    $restoreIndex = $builder.IndexOf('restore $isolatedHostProject', [StringComparison]::OrdinalIgnoreCase)
    Assert-True -Condition ($pushLocationIndex -ge 0 -and $effectiveSdkIndex -gt $pushLocationIndex -and
        $restoreIndex -gt $effectiveSdkIndex) -Message 'Payload builder selects and verifies the effective SDK from inside the isolated source root before restore'
    Assert-True -Condition ($builder -match '(?is)--version.*?\^8\\\.' -or
        $builder -match '(?is)--version.*?StartsWith\([^\r\n]*8\.') -Message 'Payload builder requires the effective isolated SDK to be .NET 8'
    Assert-True -Condition ($builder -match '(?is)finally\s*\{.*?Pop-Location') -Message 'Payload builder reliably restores the caller location after isolated SDK selection'
    $temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $outputRoot = Join-Path $temporaryBase ('dify-commercial-release-contract-' + [guid]::NewGuid().ToString('N'))
    try {
        & $builderPath -RepositoryRoot $repoRoot -OutputRoot $outputRoot
        Assert-Manifest -PayloadRoot (Join-Path $outputRoot 'payload\windows-agent')
    }
    catch {
        Add-Failure -Message "Payload builder completes without administrator privileges: $($_.Exception.Message)"
    }
    finally {
        foreach ($lockPath in $lockPaths) {
            if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) {
                Add-Failure -Message "Payload build removed source lock file: $lockPath"
                continue
            }
            Assert-True -Condition ((Get-Sha256 -Path $lockPath) -ceq $beforeHashes[$lockPath]) -Message "Payload build leaves source lock bytes unchanged: $lockPath"
        }
        if (Test-Path -LiteralPath $outputRoot) {
            $resolvedOutputRoot = [IO.Path]::GetFullPath($outputRoot)
            if (-not $resolvedOutputRoot.StartsWith($temporaryBase, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Refusing to clean a test output outside the temporary directory: $resolvedOutputRoot"
            }
            Remove-Item -LiteralPath $resolvedOutputRoot -Recurse -Force
        }
    }
}

foreach ($message in $script:Passes) {
    Write-Host "[PASS] $message"
}
foreach ($message in $script:Failures) {
    Write-Host "[FAIL] $message"
}

Write-Host "Windows Agent release payload contract: $($script:Passes.Count) passed, $($script:Failures.Count) failed."
if ($script:Failures.Count -gt 0) {
    exit 1
}
exit 0
