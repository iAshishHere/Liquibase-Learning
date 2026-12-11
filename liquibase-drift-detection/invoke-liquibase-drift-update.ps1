$ErrorActionPreference = 'Stop'

function Protect-UpdateLog {
    param([string]$Message)
    $sensitiveValues = @('LIQUIBASE_COMMAND_URL', 'LIQUIBASE_COMMAND_PASSWORD', 'LIQUIBASE_LICENSE_KEY', 'LIQUIBASE_COMMAND_USERNAME') |
        ForEach-Object { [Environment]::GetEnvironmentVariable($_) } |
        Where-Object { -not [string]::IsNullOrEmpty($_) } |
        Sort-Object -Property Length -Descending
    foreach ($sensitiveValue in $sensitiveValues) {
        $Message = $Message.Replace($sensitiveValue, '[REDACTED]')
    }
    $Message -replace '(?i)jdbc:[^\s\x22\x27]+', '[REDACTED JDBC URL]'
}

foreach ($setting in @('LIQUIBASE_COMMAND_URL', 'LIQUIBASE_COMMAND_USERNAME', 'LIQUIBASE_COMMAND_PASSWORD', 'LIQUIBASE_LICENSE_KEY', 'UPDATE_ENVIRONMENT', 'UPDATE_TENANT', 'UPDATE_CHANGELOG', 'UPDATE_INSTALL_DIRECTORY', 'UPDATE_OUTPUT_DIRECTORY')) {
    $value = [Environment]::GetEnvironmentVariable($setting)
    if ([string]::IsNullOrWhiteSpace($value) -or $value -match '^\$\(.+\)$') {
        throw "Required setting $setting is missing or unresolved."
    }
}

$liquibase = Join-Path $env:UPDATE_INSTALL_DIRECTORY 'liquibase.bat'
if (-not (Test-Path -LiteralPath $liquibase)) {
    throw 'Liquibase executable is unavailable; check the installation step.'
}

New-Item -ItemType Directory -Path $env:UPDATE_OUTPUT_DIRECTORY -Force | Out-Null
$changelogPath = Resolve-Path -LiteralPath $env:UPDATE_CHANGELOG
$changelogDirectory = $changelogPath.Path | Split-Path -Parent
$changelogName = $changelogPath.Path | Split-Path -Leaf

$reportsDirectory = Split-Path -LiteralPath $changelogDirectory -Parent
$resultPath = Join-Path $reportsDirectory "result-$($env:UPDATE_TENANT).json"
if (-not (Test-Path -LiteralPath $resultPath)) {
    throw 'The reconciliation result record is missing.'
}
$candidateResult = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
if ($candidateResult.environment -ne $env:UPDATE_ENVIRONMENT -or
    $candidateResult.tenant -ne $env:UPDATE_TENANT -or
    $candidateResult.operation -ne 'diff' -or
    $candidateResult.status -ne 'COMPLETED_REVIEW_REQUIRED' -or
    [string]::IsNullOrWhiteSpace($candidateResult.candidateChangelog) -or
    [string]::IsNullOrWhiteSpace($candidateResult.candidateSha256)) {
    throw 'The reconciliation result record is invalid for this environment and tenant.'
}
if ($changelogName -cne $candidateResult.candidateChangelog) {
    throw 'The reconciliation changelog filename does not match the reviewed result record.'
}
$actualSha256 = (Get-FileHash -LiteralPath $changelogPath -Algorithm SHA256).Hash
if ($actualSha256 -cne $candidateResult.candidateSha256) {
    throw 'The reconciliation changelog SHA-256 does not match the reviewed result record.'
}
Write-Host "Update | Verified reconciliation changelog identity and SHA-256: $actualSha256"

$previewPath = Join-Path $env:UPDATE_OUTPUT_DIRECTORY "$($env:UPDATE_TENANT)-update-sql.txt"
$historyPath = Join-Path $env:UPDATE_OUTPUT_DIRECTORY "$($env:UPDATE_TENANT)-history.txt"

Push-Location -LiteralPath $changelogDirectory
try {
    $commands = @(
        [pscustomobject]@{ Name = 'validate'; Arguments = @("--changelog-file=$changelogName", 'validate') },
        [pscustomobject]@{ Name = 'update-sql'; Arguments = @("--changelog-file=$changelogName", '--output-file=' + $previewPath, 'update-sql') },
        [pscustomobject]@{ Name = 'update'; Arguments = @("--changelog-file=$changelogName", 'update') },
        [pscustomobject]@{ Name = 'history'; Arguments = @("--changelog-file=$changelogName", '--output-file=' + $historyPath, 'history') }
    )

    foreach ($command in $commands) {
        Write-Host "Update | $($env:UPDATE_ENVIRONMENT) / $($env:UPDATE_TENANT) / $($command.Name)"
        $commandArguments = $command.Arguments
        & $liquibase @commandArguments 2>&1 | ForEach-Object {
            $message = Protect-UpdateLog $_.ToString()
            Write-Host "Update | $message"
        }
        if ($LASTEXITCODE -ne 0) {
            throw "Liquibase returned exit code $LASTEXITCODE during $($command.Name)."
        }
    }
} finally {
    Pop-Location
}

Write-Host "Update | Completed $($env:UPDATE_ENVIRONMENT) / $($env:UPDATE_TENANT)."
