$ErrorActionPreference = 'Stop'
$result = [ordered]@{
    environment = $env:DRIFT_ENVIRONMENT
    tenant = $env:DRIFT_TENANT
    operation = $env:DRIFT_OPERATION
    status = 'FAILED'
    startedUtc = [DateTime]::UtcNow.ToString('o')
    finishedUtc = $null
    schemas = $env:DRIFT_SCHEMAS
    referenceSchemas = $env:DRIFT_REFERENCE_SCHEMAS
    diffTypes = $env:DRIFT_TYPES
    baselineSha256 = $null
    report = $null
    error = $null
}
$outputDirectory = $env:DRIFT_OUTPUT_DIRECTORY
New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
$resultPath = Join-Path $outputDirectory "result-$($env:DRIFT_TENANT).json"
try {
    if ($env:DRIFT_OPERATION -notin @('snapshot', 'diff')) {
        throw 'Operation must be snapshot or diff.'
    }
    $liquibase = Join-Path $env:DRIFT_INSTALL_DIRECTORY 'liquibase.bat'
    if (-not (Test-Path -LiteralPath $liquibase)) {
        throw 'Liquibase executable is unavailable; check the installation step.'
    }
    foreach ($setting in @('LIQUIBASE_COMMAND_URL', 'LIQUIBASE_COMMAND_USERNAME', 'LIQUIBASE_COMMAND_PASSWORD', 'LIQUIBASE_LICENSE_KEY', 'DRIFT_SCHEMAS')) {
        $value = [Environment]::GetEnvironmentVariable($setting)
        if ([string]::IsNullOrWhiteSpace($value) -or $value -match '^\$\(.+\)$') {
            throw "Required setting $setting is missing or unresolved."
        }
    }
    $targetSchemas = @($env:DRIFT_SCHEMAS.Split(',') | ForEach-Object { $_.Trim() })
    if ($targetSchemas -contains '') {
        throw 'Schema names must be nonempty.'
    }
    $schemas = $targetSchemas -join ','
    $result.schemas = $schemas
    $logPath = Join-Path $outputDirectory "$($env:DRIFT_TENANT)-execution.log"
    if ($env:DRIFT_OPERATION -eq 'snapshot') {
        $snapshotPath = Join-Path $outputDirectory "$($env:DRIFT_TENANT).json"
        $arguments = @(
            "--output-file=$snapshotPath", 'snapshot',
            "--schemas=$schemas", '--snapshot-format=json'
        )
    } else {
        if ([string]::IsNullOrWhiteSpace($env:DRIFT_TYPES)) {
            throw 'An explicit, engine-validated diff type list is required.'
        }
        $sourceSchemas = @($env:DRIFT_REFERENCE_SCHEMAS.Split(',') | ForEach-Object { $_.Trim() })
        if ($sourceSchemas.Count -ne $targetSchemas.Count -or $sourceSchemas -contains '' -or $targetSchemas -contains '') {
            throw 'Reference and target schemas must have matching, nonempty mappings.'
        }
        $referenceSchemas = $sourceSchemas -join ','
        $result.referenceSchemas = $referenceSchemas
        $snapshotPath = Join-Path $env:DRIFT_BASELINE_DIRECTORY "$($env:DRIFT_TENANT).json"
        $baselineResultPath = Join-Path $env:DRIFT_BASELINE_DIRECTORY "result-$($env:DRIFT_TENANT).json"
        $baselineResult = Get-Content -LiteralPath $baselineResultPath -Raw | ConvertFrom-Json
        if ($baselineResult.status -ne 'CAPTURED' -or $baselineResult.operation -ne 'snapshot' -or
            $baselineResult.environment -ne 'PROD' -or $baselineResult.tenant -ne $env:DRIFT_TENANT -or
            $baselineResult.schemas -cne $referenceSchemas) {
            throw 'The production baseline capture record does not match the requested tenant and schemas.'
        }
        $result.baselineSha256 = (Get-FileHash -LiteralPath $snapshotPath -Algorithm SHA256).Hash
        if ($result.baselineSha256 -ne $baselineResult.baselineSha256) {
            throw 'The production snapshot hash does not match the capture record.'
        }
        $snapshotUrlPath = $snapshotPath.Replace('\', '/')
        if ($snapshotUrlPath -match '[?&#]') {
            throw 'The snapshot directory cannot contain offline-URL query delimiters.'
        }
        $reportName = "$($env:DRIFT_TENANT)-drift.html"
        $textPath = Join-Path $outputDirectory "$($env:DRIFT_TENANT)-drift.txt"
        $arguments = @(
            "--output-file=$textPath", 'diff',
            "--reference-url=offline:mssql?snapshot=$snapshotUrlPath",
            "--reference-schemas=$referenceSchemas",
            "--schemas=$schemas", "--diff-types=$($env:DRIFT_TYPES)",
            '--report-enabled=true', "--report-path=$outputDirectory", "--report-name=$reportName"
        )
    }
    $previousErrorPreference = $ErrorActionPreference
    Push-Location -LiteralPath $outputDirectory
    try {
        $ErrorActionPreference = 'Continue'
        $LASTEXITCODE = $null
        & $liquibase @arguments > $logPath 2>&1
        $liquibaseExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorPreference
        Pop-Location
    }
    if ($liquibaseExitCode -ne 0) {
        throw "Liquibase returned exit code $liquibaseExitCode; inspect the restricted execution log."
    }
    if ($env:DRIFT_OPERATION -eq 'snapshot') {
        $snapshot = Get-Content -LiteralPath $snapshotPath -Raw | ConvertFrom-Json
        if ($null -eq $snapshot.snapshot) {
            throw 'Liquibase did not produce a valid JSON snapshot.'
        }
        $result.baselineSha256 = (Get-FileHash -LiteralPath $snapshotPath -Algorithm SHA256).Hash
        $result.status = 'CAPTURED'
    } else {
        if (-not (Test-Path -LiteralPath (Join-Path $outputDirectory $reportName)) -or
            -not (Test-Path -LiteralPath $textPath)) {
            throw 'A required drift report is missing; check Secure licensing and version support.'
        }
        $result.report = $reportName
        $result.status = 'COMPLETED_REVIEW_REQUIRED'
    }
} catch {
    $result.error = 'Operation failed; inspect task details and restricted artifacts.'
    Write-Host "##vso[task.logissue type=error]$($_.Exception.Message)"
} finally {
    $result.finishedUtc = [DateTime]::UtcNow.ToString('o')
    $result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $resultPath -Encoding UTF8
}
if ($result.status -eq 'FAILED') { exit 1 }
Write-Host "Completed $($result.operation) for $($result.environment) / $($result.tenant)."
