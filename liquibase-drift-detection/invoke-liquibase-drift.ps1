$ErrorActionPreference = 'Stop'
function Protect-DriftLog {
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
function Write-DriftLog {
    param([string]$Message)
    foreach ($line in ((Protect-DriftLog $Message) -split '\r?\n')) {
        Write-Host "Drift | $line"
    }
}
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
    candidateChangelog = $null
    candidateSha256 = $null
    error = $null
}
$outputDirectory = $env:DRIFT_OUTPUT_DIRECTORY
New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
$resultPath = Join-Path $outputDirectory "result-$($env:DRIFT_TENANT).json"
try {
    Write-DriftLog "Starting $($result.operation): $($result.environment) / $($result.tenant)."
    Write-DriftLog "PowerShell version: $($PSVersionTable.PSVersion). Output directory: $outputDirectory"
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
    Write-DriftLog 'Required connection settings and license are populated; values are not displayed.'
    $targetSchemas = @($env:DRIFT_SCHEMAS.Split(',') | ForEach-Object { $_.Trim() })
    if ($targetSchemas -contains '') {
        throw 'Schema names must be nonempty.'
    }
    $schemas = $targetSchemas -join ','
    $result.schemas = $schemas
    Write-DriftLog "Schemas: $schemas"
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
        Write-DriftLog "Production baseline identity and SHA-256 verified. Diff types: $($env:DRIFT_TYPES)"
        $baselineSearchPath = (Resolve-Path -LiteralPath $env:DRIFT_BASELINE_DIRECTORY).Path
        $snapshotUrlPath = [System.IO.Path]::GetFileName($snapshotPath)
        if ($baselineSearchPath.Contains(',')) {
            throw 'The baseline directory cannot contain a Liquibase search-path separator.'
        }
        if ($snapshotUrlPath -match '[?&#]') {
            throw 'The snapshot directory cannot contain offline-URL query delimiters.'
        }
        Write-DriftLog "Offline snapshot resource: $snapshotUrlPath. Search directory: $baselineSearchPath"
        $reportName = "$($env:DRIFT_TENANT)-drift.html"
        $textPath = Join-Path $outputDirectory "$($env:DRIFT_TENANT)-drift.txt"
        $arguments = @(
            "--search-path=$baselineSearchPath", "--output-file=$textPath", 'diff',
            "--reference-url=offline:mssql?snapshot=$snapshotUrlPath",
            "--reference-schemas=$referenceSchemas",
            "--schemas=$schemas", "--diff-types=$($env:DRIFT_TYPES)",
            '--report-enabled=true', "--report-path=$outputDirectory", "--report-name=$reportName"
        )
    }
    $commands = @([pscustomobject]@{ arguments = $arguments; name = $result.operation })
    if ($env:DRIFT_OPERATION -eq 'diff') {
        $candidateName = "$($env:DRIFT_ENVIRONMENT)-$($env:DRIFT_TENANT)-reconciliation.xml"
        $candidateDirectory = Join-Path $outputDirectory "$($env:DRIFT_TENANT)-candidate"
        New-Item -ItemType Directory -Path $candidateDirectory -Force | Out-Null
        $candidatePath = Join-Path $candidateDirectory $candidateName
        if (Test-Path -LiteralPath $candidatePath) {
            throw 'Candidate changelog already exists; use a fresh output directory.'
        }
        $commands += [pscustomobject]@{
            name = 'diff-changelog'
            arguments = @("--search-path=$baselineSearchPath", 'diff-changelog', "--changelog-file=$candidatePath",
                "--reference-url=offline:mssql?snapshot=$snapshotUrlPath",
                "--reference-schemas=$referenceSchemas", "--schemas=$schemas",
                '--include-schema=true', "--output-schemas=$schemas",
                '--report-enabled=false', "--diff-types=$($env:DRIFT_TYPES)")
        }
    }
    $previousErrorPreference = $ErrorActionPreference
    Write-DriftLog "Launching Liquibase $($result.operation). Full execution log: $logPath"
    $logWriter = [System.IO.StreamWriter]::new($logPath, $false, [System.Text.Encoding]::UTF8)
    Push-Location -LiteralPath $outputDirectory
    try {
        $ErrorActionPreference = 'Continue'
        foreach ($command in $commands) {
            Write-DriftLog "Running $($command.name). Candidate generation does not apply changes."
            $logWriter.WriteLine("Command: $($command.name)")
            $LASTEXITCODE = $null
            $commandArguments = $command.arguments
            & $liquibase @commandArguments 2>&1 | ForEach-Object {
                $logWriter.WriteLine($_.ToString())
                $logWriter.Flush()
                Write-DriftLog $_.ToString()
            }
            $liquibaseExitCode = $LASTEXITCODE
            Write-DriftLog "Liquibase exit code: $liquibaseExitCode ($($command.name))"
            if ($liquibaseExitCode -ne 0) {
                throw "Liquibase returned exit code $liquibaseExitCode during $($command.name); inspect the restricted execution log."
            }
        }
    } finally {
        $ErrorActionPreference = $previousErrorPreference
        $logWriter.Dispose()
        Pop-Location
    }
    Write-DriftLog "Liquibase exit code: $liquibaseExitCode"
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
        $candidate = New-Object System.Xml.XmlDocument
        $candidate.XmlResolver = $null
        $candidateXml = [System.IO.File]::ReadAllText($candidatePath)
        $xml11Declaration = '^(<\?xml\s+version\s*=\s*["''])1\.1(["''])'
        if ($candidateXml -match $xml11Declaration) {
            $candidateXml = [regex]::Replace($candidateXml, $xml11Declaration, '${1}1.0${2}')
            Write-DriftLog 'Validating XML 1.1 candidate using a declaration-normalized in-memory copy; artifact remains unchanged.'
        }
        $readerSettings = New-Object System.Xml.XmlReaderSettings
        $readerSettings.CheckCharacters = $true
        $readerSettings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
        $readerSettings.XmlResolver = $null
        $candidateTextReader = New-Object System.IO.StringReader($candidateXml)
        $candidateReader = [System.Xml.XmlReader]::Create($candidateTextReader, $readerSettings)
        try {
            $candidate.Load($candidateReader)
        } finally {
            $candidateReader.Dispose()
            $candidateTextReader.Dispose()
        }
        if ($candidate.DocumentElement.LocalName -ne 'databaseChangeLog') {
            throw 'Generated candidate is not a Liquibase XML changelog.'
        }
        $result.candidateChangelog = $candidateName
        $result.candidateSha256 = (Get-FileHash -LiteralPath $candidatePath -Algorithm SHA256).Hash
        Write-DriftLog "Candidate for DBA review: $candidatePath. SHA-256: $($result.candidateSha256). NOT APPROVED for deployment."
        $result.status = 'COMPLETED_REVIEW_REQUIRED'
    }
} catch {
    $result.error = 'Operation failed; inspect task details and restricted artifacts.'
    Write-DriftLog "FAILED: $($_.Exception.Message)"
    Write-DriftLog "Script location: $($_.InvocationInfo.PositionMessage)"
    Write-DriftLog "Script stack: $($_.ScriptStackTrace)"
    Write-Host '##vso[task.logissue type=error]Drift operation failed. See the diagnostic output above and execution log artifact.'
} finally {
    $result.finishedUtc = [DateTime]::UtcNow.ToString('o')
    $result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    Write-DriftLog "Result: $($result.status). Record: $resultPath"
}
if ($result.status -eq 'FAILED') { exit 1 }
Write-Host "Completed $($result.operation) for $($result.environment) / $($result.tenant)."
