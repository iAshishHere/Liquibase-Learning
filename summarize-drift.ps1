$ErrorActionPreference = 'Stop'
$environments = @(ConvertFrom-Json $env:TARGET_ENVIRONMENTS)
Write-Host "Summary | Starting drift summary. Directory: $env:SUMMARY_DIRECTORY"
Write-Host "Summary | Selected environments: $($environments -join ', ')"
$invalidResults = @()
$records = @(Get-ChildItem -LiteralPath $env:SUMMARY_DIRECTORY -Recurse -File -Filter 'result-*.json' |
    ForEach-Object {
        $recordPath = $_.FullName
        try {
            $record = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
            if ($null -eq $record -or $record -is [array] -or
                -not $record.environment -or -not $record.tenant -or
                -not $record.operation -or -not $record.status) {
                throw 'Invalid result record.'
            }
            $record
        } catch {
            $invalidResults += $_.Exception.Message
            Write-Host "Summary | Invalid result file: $recordPath. Expected a JSON object with environment, tenant, operation, and status."
        }
    })
Write-Host "Summary | Loaded $($records.Count) valid result records; invalid files: $($invalidResults.Count)."
$expected = @([pscustomobject]@{ environment = 'PROD'; tenant = 'Multi-Tenant-MT'; operation = 'snapshot' })
if ($environments -contains 'QARELEASE' -or $environments -contains 'UAT') {
    $expected += [pscustomobject]@{ environment = 'PROD'; tenant = 'Single-Tenant-EJ'; operation = 'snapshot' }
}
foreach ($environment in $environments) {
    $expected += [pscustomobject]@{ environment = $environment; tenant = 'Multi-Tenant-MT'; operation = 'diff' }
    if ($environment -in @('QARELEASE', 'UAT')) {
        $expected += [pscustomobject]@{ environment = $environment; tenant = 'Single-Tenant-EJ'; operation = 'diff' }
    }
}
$incomplete = $invalidResults.Count -gt 0
$rows = @()
foreach ($item in $expected) {
    $matching = @($records | Where-Object {
        $_.environment -eq $item.environment -and $_.tenant -eq $item.tenant -and $_.operation -eq $item.operation
    })
    $comparisonStatus = 'NOT_RUN_OR_RESULT_MISSING'
    if ($matching.Count -eq 1) { $comparisonStatus = $matching[0].status }
    if ($matching.Count -gt 1) { $comparisonStatus = 'DUPLICATE_RESULTS' }
    $expectedStatus = if ($item.operation -eq 'snapshot') { 'CAPTURED' } else { 'COMPLETED_REVIEW_REQUIRED' }
    Write-Host "Summary | $($item.environment) / $($item.tenant) / $($item.operation): $comparisonStatus (expected $expectedStatus; matching records: $($matching.Count))."
    if ($comparisonStatus -ne $expectedStatus) { $incomplete = $true }
    $rows += [pscustomobject]@{
        environment = $item.environment
        tenant = $item.tenant
        operation = $item.operation
        status = $comparisonStatus
    }
}
$summaryPath = Join-Path $env:SUMMARY_DIRECTORY 'drift-summary.md'
$lines = @(
    '# Production-to-Lower Drift Summary', '',
    "Build: $env:BUILD_BUILDID", '',
    '| Environment | Tenant | Operation | Status |',
    '| --- | --- | --- | --- |'
)
foreach ($row in $rows) {
    $lines += "| $($row.environment) | $($row.tenant) | $($row.operation) | $($row.status) |"
}
$lines += @('', 'COMPLETED_REVIEW_REQUIRED means the comparison ran, not that no drift exists.',
    'Download the Drift-<environment> artifacts and inspect the HTML/text reports for missing, unexpected, and changed objects.',
    'No database changes were applied. Unsupported or excluded objects are not proven equal.')
if ($invalidResults.Count -gt 0) { $lines += "Invalid result files: $($invalidResults.Count). Inspect the downloaded result artifacts." }
if ($incomplete) { $lines += 'Overall result: INCOMPLETE. Failed, skipped, invalid, or missing comparisons are not zero drift.' }
$lines | Set-Content -LiteralPath $summaryPath -Encoding UTF8
ConvertTo-Json -InputObject $rows -Depth 5 | Set-Content -LiteralPath (Join-Path $env:SUMMARY_DIRECTORY 'drift-summary.json') -Encoding UTF8
Write-Host "##vso[task.uploadsummary]$summaryPath"
Write-Host "Summary | Markdown report: $summaryPath"
Write-Host "Summary | JSON report: $(Join-Path $env:SUMMARY_DIRECTORY 'drift-summary.json')"
if ($incomplete) {
    Write-Host 'Summary | Overall result: INCOMPLETE. Review the statuses above. Missing lower-environment results can follow a failed PROD capture; inspect that job first.'
    throw 'Drift detection is incomplete; inspect the consolidated summary and failed jobs.'
}
Write-Host 'Summary | Overall result: COMPLETE. All expected operations succeeded; drift reports still require review.'
