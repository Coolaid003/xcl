# Compare two version-1 perf-run artifact folders without changing either one. Concise text goes
# to the host; the success stream is one machine-readable JSON document.
param(
    [Parameter(Mandatory = $true)][string]$Baseline,
    [Parameter(Mandatory = $true)][string]$Candidate
)
$ErrorActionPreference = 'Stop'

function Read-Json([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "missing artifact: $Path" }
    try {
        return Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json
    } catch {
        throw "invalid JSON in $($Path): $($_.Exception.Message)"
    }
}

function Has-Property($Object, [string]$Name) {
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}

function Require-Same-Property($Before, $After, [string]$Name, [string]$Description) {
    $beforeHas = Has-Property $Before $Name
    $afterHas = Has-Property $After $Name
    if ($beforeHas -ne $afterHas) { throw "$Description differs; runs are incomparable" }
    if ($beforeHas) {
        $beforeValue = $Before.$Name | ConvertTo-Json -Compress -Depth 6
        $afterValue = $After.$Name | ConvertTo-Json -Compress -Depth 6
        if ($beforeValue -ne $afterValue) { throw "$Description differs; runs are incomparable" }
    }
}

function Read-Manifest([string]$Root, [string]$Side) {
    $manifest = Read-Json (Join-Path $Root 'manifest.json')
    if ($manifest.schema -ne 'xcl-perf-run' -or [int]$manifest.version -ne 1) {
        throw "$Side has unsupported manifest schema/version"
    }
    if ($manifest.dirty -ne $false -or $manifest.build.profile -ne 'release') {
        throw "$Side is not a clean release run"
    }
    if ([string]::IsNullOrWhiteSpace([string]$manifest.commit) -or -not (Has-Property $manifest 'environment')) {
        throw "$Side manifest is missing commit/environment"
    }
    if ([string]::IsNullOrWhiteSpace([string]$manifest.workload_id)) {
        throw "$Side has no workload_id"
    }
    if ([string]::IsNullOrWhiteSpace([string]$manifest.workload_id_algorithm) -or
        -not (Has-Property $manifest 'workload_id_version') -or ([int]$manifest.workload_id_version -lt 1)) {
        throw "$Side has no valid workload identity algorithm/version"
    }
    $labels = @($manifest.run_order)
    if ($labels.Count -ne 2 -or $labels[0] -ne 'xcl-cold' -or $labels[1] -ne 'xcl-warm') {
        throw "$Side run_order must be xcl-cold, xcl-warm"
    }
    $runs = @($manifest.runs)
    if ($runs.Count -ne 2) { throw "$Side must contain exactly two run records" }
    for ($i = 0; $i -lt 2; $i++) {
        if ([int]$runs[$i].order -ne $i + 1 -or $runs[$i].cache_state -ne $labels[$i]) {
            throw "$Side run record $($i + 1) does not match run_order"
        }
        if (-not (Has-Property $runs[$i] 'duration_requested_seconds') -or $null -eq $runs[$i].duration_requested_seconds) {
            throw "$Side run record $($i + 1) has no requested duration"
        }
    }
    return $manifest
}

function Number-Or-Null($Object, [string]$Name) {
    if ($null -eq $Object -or -not (Has-Property $Object $Name) -or $null -eq $Object.$Name) { return $null }
    return [long]$Object.$Name
}

function Delta-Or-Null($Before, $After) {
    if ($null -eq $Before -or $null -eq $After) { return $null }
    return [long]$After - [long]$Before
}

function Bool-Or-Null($Object, [string]$Name) {
    if ($null -eq $Object -or -not (Has-Property $Object $Name) -or $null -eq $Object.$Name) { return $null }
    return [bool]$Object.$Name
}

function Display-Value($Value, [string]$Suffix) {
    if ($null -eq $Value) { return 'missing' }
    return "$Value$Suffix"
}

$baselineRoot = [IO.Path]::GetFullPath($Baseline)
$candidateRoot = [IO.Path]::GetFullPath($Candidate)
$beforeManifest = Read-Manifest $baselineRoot 'baseline'
$afterManifest = Read-Manifest $candidateRoot 'candidate'

if ($beforeManifest.workload_id -cne $afterManifest.workload_id) { throw 'workload_id differs; runs are incomparable' }
if ($beforeManifest.workload_id_algorithm -cne $afterManifest.workload_id_algorithm) {
    throw 'workload identity algorithm differs; runs are incomparable'
}
if ([int]$beforeManifest.workload_id_version -ne [int]$afterManifest.workload_id_version) {
    throw 'workload identity version differs; runs are incomparable'
}
if ((@($beforeManifest.run_order) -join ',') -ne (@($afterManifest.run_order) -join ',')) { throw 'run order differs; runs are incomparable' }
Require-Same-Property $beforeManifest $afterManifest 'system' 'system information'
if (($beforeManifest.environment | ConvertTo-Json -Compress -Depth 6) -cne ($afterManifest.environment | ConvertTo-Json -Compress -Depth 6)) {
    throw 'runtime environment differs; runs are incomparable'
}

$comparisons = @()
for ($i = 0; $i -lt 2; $i++) {
    $beforeRun = @($beforeManifest.runs)[$i]
    $afterRun = @($afterManifest.runs)[$i]
    Require-Same-Property $beforeRun $afterRun 'gpu' "$($beforeRun.cache_state) GPU"
    Require-Same-Property $beforeRun $afterRun 'gpu_driver' "$($beforeRun.cache_state) GPU driver"
    if ([long]$beforeRun.duration_requested_seconds -ne [long]$afterRun.duration_requested_seconds) {
        throw "$($beforeRun.cache_state) requested duration differs; runs are incomparable"
    }
    Require-Same-Property $beforeRun $afterRun 'startup_timeout_seconds' "$($beforeRun.cache_state) startup timeout"
    $beforeDuration = Number-Or-Null $beforeRun 'duration_actual_ms'
    $afterDuration = Number-Or-Null $afterRun 'duration_actual_ms'

    $comparison = [ordered]@{
        label = $beforeRun.cache_state
        duration_ms = [ordered]@{
            baseline = $beforeDuration
            candidate = $afterDuration
            delta = Delta-Or-Null $beforeDuration $afterDuration
        }
        exit_code = [ordered]@{
            baseline = Number-Or-Null $beforeRun 'exit_code'
            candidate = Number-Or-Null $afterRun 'exit_code'
        }
        timed_out = [ordered]@{
            baseline = Bool-Or-Null $beforeRun 'timed_out'
            candidate = Bool-Or-Null $afterRun 'timed_out'
        }
    }
    $comparisons += $comparison

    Write-Host "$($comparison.label): duration $(Display-Value $beforeDuration ' ms') -> $(Display-Value $afterDuration ' ms'); delta $(Display-Value $comparison.duration_ms.delta ' ms')"
    Write-Host "  exit: $(Display-Value $comparison.exit_code.baseline '') -> $(Display-Value $comparison.exit_code.candidate ''); timeout: $(Display-Value $comparison.timed_out.baseline '') -> $(Display-Value $comparison.timed_out.candidate '')"
}

[ordered]@{
    schema = 'xcl-perf-comparison'
    version = 1
    workload_id = $beforeManifest.workload_id
    workload_id_algorithm = $beforeManifest.workload_id_algorithm
    workload_id_version = [int]$beforeManifest.workload_id_version
    run_order = @($beforeManifest.run_order)
    baseline = [ordered]@{ commit = $beforeManifest.commit; path = $baselineRoot }
    candidate = [ordered]@{ commit = $afterManifest.commit; path = $candidateRoot }
    runs = $comparisons
} | ConvertTo-Json -Depth 12
