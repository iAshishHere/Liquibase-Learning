$ErrorActionPreference = 'Stop'
$summaryScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'summarize-drift.ps1'
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) "drift-summary-tests-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path $testRoot | Out-Null
$originalEnvironment = @{
    SUMMARY_DIRECTORY = $env:SUMMARY_DIRECTORY
    TARGET_DATABASES = $env:TARGET_DATABASES
    SOURCE_TENANTS = $env:SOURCE_TENANTS
    BUILD_BUILDID = $env:BUILD_BUILDID
}

function Add-Result {
    param([string]$Environment, [string]$Tenant, [string]$Operation)
    $directory = Join-Path $env:SUMMARY_DIRECTORY $Environment
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $result = @{
        environment = $Environment
        tenant = $Tenant
        operation = $Operation
        status = if ($Operation -eq 'snapshot') { 'CAPTURED' } else { 'COMPLETED_REVIEW_REQUIRED' }
    }
    if ($Operation -eq 'diff') {
        $name = "$Environment-$Tenant-reconciliation.xml"
        $candidate = Join-Path $directory $name
        Set-Content -LiteralPath $candidate -Value '<databaseChangeLog />'
        $result.candidateChangelog = $name
        $result.candidateSha256 = (Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash
    }
    $result | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $directory "result-$Tenant.json")
}

function Invoke-Case {
    param([string]$Name, [string]$Source, [string[]]$Databases, [bool]$ExpectFailure, [string[]]$ExpectedRows)
    $env:SUMMARY_DIRECTORY = Join-Path $testRoot $Name
    $env:TARGET_DATABASES = $Databases -join ','
    $env:SOURCE_TENANTS = $Source
    New-Item -ItemType Directory -Path $env:SUMMARY_DIRECTORY | Out-Null
    if ($Source.Split(',') -contains 'Multi Tenant') {
        Add-Result 'PROD' 'Multi-Tenant-MT' 'snapshot'
    }
    if ($Source.Split(',') -contains 'Single Tenant') {
        Add-Result 'PROD' 'Single-Tenant-EJ' 'snapshot'
    }
    foreach ($database in $Databases) {
        if ($database -match '^(?<environment>\S+) \((?<tenant>Single Tenant|Multi Tenant)\)$') {
            $environmentName = $Matches.environment
            $tenantType = $Matches.tenant
            $tenantLabel = if ($tenantType -eq 'Single Tenant') { 'Single-Tenant-EJ' } else { 'Multi-Tenant-MT' }
            Add-Result $environmentName $tenantLabel 'diff'
        }
    }
    if ($Name -eq 'missing-result') {
        Remove-Item -LiteralPath (Join-Path $env:SUMMARY_DIRECTORY 'QARELEASE/result-Single-Tenant-EJ.json')
    }
    $failed = $false
    try {
        & $summaryScript
    } catch {
        $failed = $true
    }
    if ($failed -ne $ExpectFailure) {
        throw "$Name had an unexpected summary outcome."
    }
    $summaryJson = Join-Path $env:SUMMARY_DIRECTORY 'drift-summary.json'
    if (-not (Test-Path -LiteralPath $summaryJson)) {
        if ($ExpectFailure) {
            Write-Host "PASS $Name"
            return
        }
        throw "$Name did not produce a summary."
    }
    $rows = @(Get-Content -Raw -LiteralPath $summaryJson | ConvertFrom-Json)
    $actualRows = @($rows | ForEach-Object { "$($_.environment)/$($_.tenant)/$($_.status)" } | Sort-Object)
    $expectedSorted = @($ExpectedRows | Sort-Object)
    if (($actualRows -join '|') -cne ($expectedSorted -join '|')) {
        throw "$Name returned unexpected rows: $($actualRows -join ', ')"
    }
    Write-Host "PASS $Name"
}

try {
    Invoke-Case 'single-tenant-qarelease' 'Single Tenant' @('QARELEASE (Single Tenant)') $false @(
        'PROD/Single-Tenant-EJ/CAPTURED',
        'QARELEASE/Single-Tenant-EJ/COMPLETED_REVIEW_REQUIRED')
    Invoke-Case 'single-tenant-uat' 'Single Tenant' @('UAT (Single Tenant)') $false @(
        'PROD/Single-Tenant-EJ/CAPTURED',
        'UAT/Single-Tenant-EJ/COMPLETED_REVIEW_REQUIRED')
    Invoke-Case 'multi-tenant-subset' 'Multi Tenant' @('QAPROD (Multi Tenant)', 'QASOW (Multi Tenant)') $false @(
        'PROD/Multi-Tenant-MT/CAPTURED',
        'QAPROD/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED',
        'QASOW/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED')
    Invoke-Case 'both-subset' 'Single Tenant,Multi Tenant' @('QAPROD (Multi Tenant)', 'UAT (Single Tenant)') $false @(
        'PROD/Single-Tenant-EJ/CAPTURED', 'PROD/Multi-Tenant-MT/CAPTURED',
        'QAPROD/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED',
        'UAT/Single-Tenant-EJ/COMPLETED_REVIEW_REQUIRED')
    Invoke-Case 'both-same-environment' 'Single Tenant,Multi Tenant' @('QARELEASE (Single Tenant)', 'QARELEASE (Multi Tenant)') $false @(
        'PROD/Single-Tenant-EJ/CAPTURED', 'PROD/Multi-Tenant-MT/CAPTURED',
        'QARELEASE/Single-Tenant-EJ/COMPLETED_REVIEW_REQUIRED',
        'QARELEASE/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED')
    Invoke-Case 'all-supported-lower-databases' 'Single Tenant,Multi Tenant' @(
        'QARELEASE (Single Tenant)', 'QARELEASE (Multi Tenant)',
        'UAT (Single Tenant)', 'UAT (Multi Tenant)',
        'QAPROD (Multi Tenant)', 'QASOW (Multi Tenant)', 'Stage (Multi Tenant)') $false @(
        'PROD/Single-Tenant-EJ/CAPTURED', 'PROD/Multi-Tenant-MT/CAPTURED',
        'QARELEASE/Single-Tenant-EJ/COMPLETED_REVIEW_REQUIRED', 'QARELEASE/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED',
        'UAT/Single-Tenant-EJ/COMPLETED_REVIEW_REQUIRED', 'UAT/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED',
        'QAPROD/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED', 'QASOW/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED',
        'Stage/Multi-Tenant-MT/COMPLETED_REVIEW_REQUIRED')
    Invoke-Case 'invalid-multi-target-for-single-source' 'Single Tenant' @('QAPROD (Multi Tenant)') $true @()
    Invoke-Case 'invalid-single-target-for-multi-source' 'Multi Tenant' @('UAT (Single Tenant)') $true @()
    Invoke-Case 'missing-result' 'Single Tenant' @('QARELEASE (Single Tenant)', 'UAT (Single Tenant)') $true @(
        'PROD/Single-Tenant-EJ/CAPTURED',
        'QARELEASE/Single-Tenant-EJ/NOT_RUN_OR_RESULT_MISSING',
        'UAT/Single-Tenant-EJ/COMPLETED_REVIEW_REQUIRED')
    foreach ($invalidSource in @('', 'Both', 'Single Tenant,Single Tenant', 'Single Tenant,', 'EJ', 'MT')) {
        $env:SOURCE_TENANTS = $invalidSource
        $failed = $false
        try {
            & $summaryScript
        } catch {
            $failed = $true
        }
        if (-not $failed) {
            throw "Invalid source selection '$invalidSource' was accepted."
        }
    }
    Write-Host 'PASS invalid-source-selections'
} finally {
    foreach ($setting in $originalEnvironment.Keys) {
        [Environment]::SetEnvironmentVariable($setting, $originalEnvironment[$setting])
    }
    Remove-Item -LiteralPath $testRoot -Recurse -Force
}
