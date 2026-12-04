# One measured run of the title under a given switch file.
#
#   .\scripts\measure.ps1 -Label lite-a -EnvFile .\measure\A-lite.env -Samples 60
#
# Starts the title the way the launchers do, waits until it has produced -Samples
# gameplay intervals (3,000 draws/frame or more, so menus and loading do not count),
# stops it, and prints the frame-time distribution. Results also go to
# measure\results.txt. Nothing here changes the saved profile or the saves.
param(
    [Parameter(Mandatory)][string]$Label,
    [Parameter(Mandatory)][string]$EnvFile,
    [string]$Exe = 'C:\Users\brody\Downloads\GTA\game_scarlett_master.exe',
    [ValidateSet('release', 'diag')][string]$Build = 'release',
    [int]$Samples = 60,
    [int]$TimeoutSeconds = 420,
    [int]$MinDraws = 3000,
    [switch]$NoKill
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$victory = Join-Path $repo "target\$Build\victory.exe"
if (-not (Test-Path $victory)) { throw "No $victory" }
$logs = Join-Path $env:LOCALAPPDATA 'victory\logs'
New-Item -ItemType Directory -Force $logs | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$out = Join-Path $logs "measure-$Label-$stamp.out.log"
$err = Join-Path $logs "measure-$Label-$stamp.err.log"

# Only path settings survive; every other VICTORY_* comes from the file.
$keep = @('VICTORY_CONFIG', 'VICTORY_GAME_DIR', 'VICTORY_CACHE_DIR', 'VICTORY_DATA_DIR', 'VICTORY_STREAMLINE_DIR', 'VICTORY_LOG')
Get-ChildItem Env:VICTORY_* -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin $keep } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
foreach ($line in Get-Content -LiteralPath $EnvFile) {
    if ($line -match '^\s*(VICTORY_[A-Z0-9_]+)\s*=(.*)$') {
        $k = $Matches[1]; $v = $Matches[2].Trim()
        if ($v) { Set-Item "Env:$k" $v } else { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
    }
}

Get-Process victory -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 2

function Get-Samples([string]$a, [string]$b) {
    $rows = New-Object System.Collections.ArrayList
    foreach ($f in @($a, $b)) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try { $text = Get-Content -LiteralPath $f -Raw -ErrorAction Stop } catch { continue }
        if (-not $text) { continue }
        foreach ($line in ($text -split "`n")) {
            if ($line -notmatch ' ms/frame') { continue }
            $m = [regex]::Match($line, '([\d.]+) ms/frame')
            $d = [regex]::Match($line, '(\d+) draws/frame')
            if ($m.Success -and $d.Success) {
                [void]$rows.Add([pscustomobject]@{ ms = [double]$m.Groups[1].Value; draws = [double]$d.Groups[1].Value })
            }
        }
    }
    return $rows
}

Write-Host "measure: $Label -> $out"
$p = Start-Process -FilePath $victory -ArgumentList @('run', $Exe, '--console', 'series-s', '--execute') `
    -WorkingDirectory $repo -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
$started = Get-Date
$rows = @()
while (((Get-Date) - $started).TotalSeconds -lt $TimeoutSeconds) {
    Start-Sleep -Seconds 3
    $rows = @(Get-Samples $out $err | Where-Object { $_.draws -ge $MinDraws })
    if ($rows.Count -ge $Samples) { break }
    if ($p.HasExited) { Write-Host "measure: the title exited on its own (code $($p.ExitCode))"; break }
}
if (-not $NoKill) {
    Get-Process victory -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 1
}

$rows = @(Get-Samples $out $err | Where-Object { $_.draws -ge $MinDraws })
$report = New-Object System.Text.StringBuilder
function Add-Line([string]$s) { Write-Host $s; [void]$report.AppendLine($s) }

Add-Line ("=== {0}  ({1:yyyy-MM-dd HH:mm})  samples={2}  wall={3:N0}s" -f $Label, (Get-Date), $rows.Count, ((Get-Date) - $started).TotalSeconds)
if ($rows.Count -eq 0) {
    Add-Line "  no gameplay intervals: the title did not get in-game within the timeout"
} else {
    $ms = @($rows.ms | Sort-Object)
    $dr = @($rows.draws | Sort-Object)
    $perK = @($rows | ForEach-Object { $_.ms / ($_.draws / 1000) } | Sort-Object)
    $hitch = @($rows | Where-Object { $_.ms -ge 150 })
    $q = { param($arr, $f) $arr[[int][math]::Min($arr.Count - 1, [math]::Floor($arr.Count * $f))] }
    Add-Line ("  ms/frame  p10={0:N1}  median={1:N1}  p75={2:N1}  p90={3:N1}  max={4:N1}" -f (& $q $ms 0.1), (& $q $ms 0.5), (& $q $ms 0.75), (& $q $ms 0.9), $ms[-1])
    Add-Line ("  draws     median={0:N0}  p90={1:N0}" -f (& $q $dr 0.5), (& $q $dr 0.9))
    Add-Line ("  ms per 1000 draws  median={0:N1}" -f (& $q $perK 0.5))
    Add-Line ("  intervals >=150 ms: {0} of {1} ({2:N1} %)" -f $hitch.Count, $rows.Count, (100.0 * $hitch.Count / $rows.Count))
    Add-Line ("  implied rendered fps at median: {0:N1}  (with frame gen 2x: {1:N1} shown)" -f (1000.0 / (& $q $ms 0.5)), (2000.0 / (& $q $ms 0.5)))
    # What the driver's compiler cost this run. Each `first bind` is a pipeline the driver had not made before, and
    # each library save serialises the whole library while new pipelines wait for it (`pipeline::library::save`).
    $logs = @($out, $err) | Where-Object { Test-Path -LiteralPath $_ }
    $binds = @(Select-String -Path $logs -Pattern 'first bind' -ErrorAction SilentlyContinue).Count
    $saves = @(Select-String -Path $logs -Pattern 'host pipeline library saved' -ErrorAction SilentlyContinue)
    $saveBytes = 0L
    foreach ($s in $saves) {
        $b = [regex]::Match($s.Line, 'bytes=(\d+)')
        if ($b.Success) { $saveBytes += [int64]$b.Groups[1].Value }
    }
    Add-Line ("  pipelines  first binds={0}  library saves={1} ({2:N0} MB written)" -f $binds, $saves.Count, ($saveBytes / 1MB))
}
$results = Join-Path $repo 'measure\results.txt'
New-Item -ItemType Directory -Force (Split-Path $results) | Out-Null
Add-Content -LiteralPath $results -Value $report.ToString()
