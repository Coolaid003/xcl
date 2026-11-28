$ErrorActionPreference = 'Stop'
$tool = Join-Path $PSScriptRoot 'perf-compare.ps1'
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('xcl-perf-compare-test-' + [guid]::NewGuid())
$baseline = Join-Path $fixture 'baseline'
$candidate = Join-Path $fixture 'candidate'

function Write-Fixture([string]$Root, [string]$Commit, [int]$ColdMs, $WarmMs) {
    $null = New-Item -ItemType Directory -Path (Join-Path $Root 'runs\01-cold'), (Join-Path $Root 'runs\02-warm') -Force
    $manifest = [ordered]@{
        schema = 'xcl-perf-run'
        version = 1
        commit = $Commit
        dirty = $false
        build = [ordered]@{ profile = 'release' }
        workload_id = 'same-workload'
        workload_id_algorithm = 'sha256-relative-path-length-mtime-utc-ticks'
        workload_id_version = 1
        run_order = @('xcl-cold', 'xcl-warm')
        environment = [ordered]@{ XCL_PRESS_AT = '20:A' }
        runs = @(
            [ordered]@{ order = 1; cache_state = 'xcl-cold'; duration_requested_seconds = 60; startup_timeout_seconds = 120; duration_actual_ms = $ColdMs; exit_code = 0; timed_out = $false },
            [ordered]@{ order = 2; cache_state = 'xcl-warm'; duration_requested_seconds = 60; startup_timeout_seconds = 120; duration_actual_ms = $WarmMs; exit_code = $null; timed_out = $true }
        )
    }
    $manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $Root 'manifest.json') -Encoding utf8
}

try {
    Write-Fixture $baseline 'base-commit' 1000 0
    Write-Fixture $candidate 'candidate-commit' 850 0

    $json = (& $tool -Baseline $baseline -Candidate $candidate | Out-String) | ConvertFrom-Json
    if ($json.schema -ne 'xcl-perf-comparison' -or $json.version -ne 1) { throw 'wrong output schema' }
    if ($json.workload_id_algorithm -ne 'sha256-relative-path-length-mtime-utc-ticks' -or
        $json.workload_id_version -ne 1) { throw 'workload identity contract is missing from output' }
    if ($json.runs[0].duration_ms.delta -ne -150) { throw 'cold duration delta is wrong' }
    if ($json.runs[1].duration_ms.delta -ne 0) { throw 'zero durations were not compared as raw values' }
    if ($json.runs[1].exit_code.candidate -ne $null -or $json.runs[1].timed_out.candidate -ne $true) { throw 'missing exit/timeout was not preserved' }
    if (($json | ConvertTo-Json -Depth 12) -match '\b(percent|percentage|ratio|significant|significance)\b') { throw 'output invented a derived significance metric' }

    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest.workload_id = 'other-workload'
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'workload_id differs' }
    if (-not $refused) { throw 'different workloads were not refused' }

    Write-Fixture $candidate 'candidate-commit' 850 0
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest.workload_id_algorithm = 'other-algorithm'
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'workload identity algorithm differs' }
    if (-not $refused) { throw 'different workload identity algorithms were not refused' }

    Write-Fixture $candidate 'candidate-commit' 850 0
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest.workload_id_version = 2
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'workload identity version differs' }
    if (-not $refused) { throw 'different workload identity versions were not refused' }

    Write-Fixture $candidate 'candidate-commit' 850 0
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest.runs[1].cache_state = 'xcl-cold'
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'does not match run_order' }
    if (-not $refused) { throw 'mismatched run labels were not refused' }

    Write-Fixture $candidate 'candidate-commit' 850 0
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest.version = 2
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'unsupported manifest schema/version' }
    if (-not $refused) { throw 'an unsupported manifest schema was not refused' }

    Write-Fixture $candidate 'candidate-commit' 850 0
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest | Add-Member -NotePropertyName system -NotePropertyValue ([pscustomobject]@{ cpu = 'only candidate recorded this' })
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'system information differs' }
    if (-not $refused) { throw 'system information present on only one side was not refused' }

    Write-Fixture $baseline 'base-commit' 1000 0
    Write-Fixture $candidate 'candidate-commit' 850 0
    $baselineManifest = Get-Content -LiteralPath (Join-Path $baseline 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $baselineManifest.runs[0] | Add-Member -NotePropertyName gpu -NotePropertyValue 'GPU A'
    $candidateManifest.runs[0] | Add-Member -NotePropertyName gpu -NotePropertyValue 'GPU B'
    $baselineManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $baseline 'manifest.json') -Encoding utf8
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'xcl-cold GPU differs' }
    if (-not $refused) { throw 'different GPUs were not refused' }

    Write-Fixture $baseline 'base-commit' 1000 0
    Write-Fixture $candidate 'candidate-commit' 850 0
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest.runs[1] | Add-Member -NotePropertyName gpu_driver -NotePropertyValue 'only candidate recorded this'
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'xcl-warm GPU driver differs' }
    if (-not $refused) { throw 'GPU driver present on only one side was not refused' }

    Write-Fixture $baseline 'base-commit' 1000 0
    Write-Fixture $candidate 'candidate-commit' 850 0
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest.runs[0].startup_timeout_seconds = 7200
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'xcl-cold startup timeout differs' }
    if (-not $refused) { throw 'different startup timeouts were not refused' }

    # XCL settings are case-sensitive: XCL_DIRECT_DXIL=all enables direct translation, ALL does not.
    Write-Fixture $baseline 'base-commit' 1000 0
    Write-Fixture $candidate 'candidate-commit' 850 0
    $baselineManifest = Get-Content -LiteralPath (Join-Path $baseline 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $candidateManifest = Get-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $baselineManifest.environment | Add-Member -NotePropertyName XCL_DIRECT_DXIL -NotePropertyValue 'all'
    $candidateManifest.environment | Add-Member -NotePropertyName XCL_DIRECT_DXIL -NotePropertyValue 'ALL'
    $baselineManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $baseline 'manifest.json') -Encoding utf8
    $candidateManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $candidate 'manifest.json') -Encoding utf8
    $refused = $false
    try { $null = & $tool -Baseline $baseline -Candidate $candidate } catch { $refused = $_.Exception.Message -match 'runtime environment differs' }
    if (-not $refused) { throw 'environments differing only in case were not refused' }

    Write-Host 'perf-compare tests: all assertions passed'
} finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
