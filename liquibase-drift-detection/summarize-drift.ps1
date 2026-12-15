$ErrorActionPreference = 'Stop'
$sourceSelection = $env:SOURCE_TENANTS
if ([string]::IsNullOrWhiteSpace($sourceSelection)) {
    throw 'Select at least one production source tenant: Single Tenant or Multi Tenant.'
}
$sourceTenants = @($sourceSelection.Split(',') | ForEach-Object { $_.Trim() })
if (@($sourceTenants | Where-Object { $_ -notin @('Single Tenant', 'Multi Tenant') }).Count -gt 0 -or
    @($sourceTenants | Select-Object -Unique).Count -ne $sourceTenants.Count) {
    throw 'SOURCE_TENANTS must contain Single Tenant, Multi Tenant, or both, without duplicates.'
}
$targetDatabaseSelection = $env:TARGET_DATABASES
if ([string]::IsNullOrWhiteSpace($targetDatabaseSelection)) {
    throw 'No lower environment databases were selected.'
}
$targetDatabaseNames = @($targetDatabaseSelection.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($targetDatabaseNames.Count -eq 0) {
    throw 'No lower environment databases were selected.'
}
$lowerDatabaseMap = @{
    'QARELEASE (Single Tenant)' = [pscustomobject]@{ environment = 'QARELEASE'; tenant = 'Single-Tenant-EJ' }
    'QARELEASE (Multi Tenant)' = [pscustomobject]@{ environment = 'QARELEASE'; tenant = 'Multi-Tenant-MT' }
    'UAT (Single Tenant)' = [pscustomobject]@{ environment = 'UAT'; tenant = 'Single-Tenant-EJ' }
    'UAT (Multi Tenant)' = [pscustomobject]@{ environment = 'UAT'; tenant = 'Multi-Tenant-MT' }
    'QAPROD (Multi Tenant)' = [pscustomobject]@{ environment = 'QAPROD'; tenant = 'Multi-Tenant-MT' }
    'QASOW (Multi Tenant)' = [pscustomobject]@{ environment = 'QASOW'; tenant = 'Multi-Tenant-MT' }
    'Stage (Multi Tenant)' = [pscustomobject]@{ environment = 'Stage'; tenant = 'Multi-Tenant-MT' }
}
if (@($targetDatabaseNames | Where-Object { -not $lowerDatabaseMap.ContainsKey($_) }).Count -gt 0) {
    throw "Unsupported lower environment databases: $($targetDatabaseNames -join ', ')."
}
if (@($targetDatabaseNames | Select-Object -Unique).Count -ne $targetDatabaseNames.Count) {
    throw 'Duplicate lower environment databases were selected.'
}
$targets = @($targetDatabaseNames | ForEach-Object { $lowerDatabaseMap[$_] })
$incompatibleTargets = @($targetDatabaseNames | Where-Object {
    $targetTenant = $lowerDatabaseMap[$_].tenant
    ($targetTenant -eq 'Single-Tenant-EJ' -and $sourceTenants -notcontains 'Single Tenant') -or
    ($targetTenant -eq 'Multi-Tenant-MT' -and $sourceTenants -notcontains 'Multi Tenant')
})
if ($incompatibleTargets.Count -gt 0) {
    throw "The selected lower tenant types must also be selected for PROD. Incompatible lower databases: $($incompatibleTargets -join ', ')."
}
if ($targetDatabaseNames.Count -eq 0) {
    throw 'No lower environment databases were selected.'
}
Write-Host "Summary | Starting drift summary. Directory: $env:SUMMARY_DIRECTORY"
Write-Host "Summary | Selected production source: $($sourceTenants -join ', ')"
Write-Host "Summary | Selected lower databases: $($targetDatabaseNames -join ', ')"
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
$includeMT = $sourceTenants -contains 'Multi Tenant'
$includeEJ = $sourceTenants -contains 'Single Tenant'
$expected = @()
if ($includeMT) {
    $expected += [pscustomobject]@{ environment = 'PROD'; tenant = 'Multi-Tenant-MT'; operation = 'snapshot' }
}
if ($includeEJ) {
    $expected += [pscustomobject]@{ environment = 'PROD'; tenant = 'Single-Tenant-EJ'; operation = 'snapshot' }
}
foreach ($target in $targets) {
    $expected += [pscustomobject]@{ environment = $target.environment; tenant = $target.tenant; operation = 'diff' }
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
    $candidateName = ''
    if ($item.operation -eq 'diff' -and $matching.Count -eq 1 -and $comparisonStatus -eq $expectedStatus) {
        $candidateName = "$($item.environment)-$($item.tenant)-reconciliation.xml"
        $candidateFiles = @(Get-ChildItem -LiteralPath $env:SUMMARY_DIRECTORY -Recurse -File -Filter $candidateName)
        if ($matching[0].candidateChangelog -cne $candidateName -or
            -not $matching[0].candidateSha256 -or $candidateFiles.Count -ne 1) {
            $comparisonStatus = 'CANDIDATE_MISSING_OR_INVALID'
        } elseif ((Get-FileHash -LiteralPath $candidateFiles[0].FullName -Algorithm SHA256).Hash -ne $matching[0].candidateSha256) {
            $comparisonStatus = 'CANDIDATE_HASH_MISMATCH'
        }
    }
    Write-Host "Summary | $($item.environment) / $($item.tenant) / $($item.operation): $comparisonStatus (expected $expectedStatus; matching records: $($matching.Count))."
    if ($comparisonStatus -ne $expectedStatus) { $incomplete = $true }
    $rows += [pscustomobject]@{
        environment = $item.environment
        tenant = $item.tenant
        operation = $item.operation
        status = $comparisonStatus
        candidateChangelog = $candidateName
    }
}
$summaryPath = Join-Path $env:SUMMARY_DIRECTORY 'drift-summary.md'
$lines = @(
    '# Production-to-Lower Drift Summary', '',
    "Build: $env:BUILD_BUILDID", '',
    "Production source: $($sourceTenants -join ', ')", '',
    '| Environment | Tenant | Operation | Status | Candidate Changelog |',
    '| --- | --- | --- | --- | --- |'
)
foreach ($row in $rows) {
    $lines += "| $($row.environment) | $($row.tenant) | $($row.operation) | $($row.status) | $($row.candidateChangelog) |"
}
$lines += @('', 'COMPLETED_REVIEW_REQUIRED means the comparison ran, not that no drift exists.',
    'Reconciliation XML files are unapproved generated candidates, included in Drift-Summary and the respective Drift-<environment> artifact. DBA review is required, especially for destructive changes and unreleased lower-environment work.',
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
