# Keeps a copy of every save the title writes, so a crash, a bad load or a tuning run never loses
# progress. play-foxhound.ps1 starts it beside the title; every few seconds it looks at the title's
# saves and, when they change, copies the whole folder to
#   %LOCALAPPDATA%\victory\saves-backup\<yyyyMMdd-HHmmss>
# (the newest 20 are kept). The title writes saves at its own checkpoints: whatever it saved last is
# what is kept -- the layer cannot make the title save at an arbitrary instant.
#
#   .\scripts\keep-saves.ps1                  watch until stopped (what the launcher starts)
#   .\scripts\keep-saves.ps1 -List            what is kept
#   .\scripts\keep-saves.ps1 -Restore latest  put the newest snapshot back (close the title first)
#   .\scripts\keep-saves.ps1 -Restore 20261128-143000
#   .\scripts\keep-saves.ps1 -ExitWithoutGame    stop once the title is gone (the launcher passes it)
param(
    [int]$EverySeconds = 5,
    [int]$Keep = 20,
    [string]$Restore,
    [switch]$List,
    [switch]$ExitWithoutGame
)
$ErrorActionPreference = 'Stop'
$data = Join-Path $env:LOCALAPPDATA 'victory\data'
$backup = Join-Path $env:LOCALAPPDATA 'victory\saves-backup'

function Save-Roots {
    Get-ChildItem -LiteralPath $data -Directory -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName 'saves' } |
        Where-Object { Test-Path -LiteralPath $_ }
}

function Fingerprint {
    $parts = foreach ($root in Save-Roots) {
        Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
            Sort-Object FullName |
            ForEach-Object { '{0}|{1}|{2}' -f $_.FullName.Substring($data.Length), $_.Length, $_.LastWriteTimeUtc.Ticks }
    }
    $parts -join "`n"
}

function Snapshot([string]$why) {
    if (-not (Test-Path -LiteralPath $backup)) { New-Item -ItemType Directory -Force -Path $backup | Out-Null }
    $name = Get-Date -Format 'yyyyMMdd-HHmmss'
    $to = Join-Path $backup $name
    $n = 1
    while (Test-Path -LiteralPath $to) { $to = Join-Path $backup ('{0}-{1}' -f $name, $n); $n++ }
    New-Item -ItemType Directory -Force -Path $to | Out-Null
    try {
        foreach ($root in Save-Roots) {
            $user = Split-Path (Split-Path $root -Parent) -Leaf
            Copy-Item -LiteralPath $root -Destination (Join-Path $to $user) -Recurse -Force
        }
    } catch {
        # A version being renamed under us: the next look takes it whole.
        Write-Host "save copy skipped: $($_.Exception.Message)"
        Remove-Item -LiteralPath $to -Recurse -Force -ErrorAction SilentlyContinue
        return
    }
    Set-Content -LiteralPath (Join-Path $to 'why.txt') -Value ('{0} {1}' -f (Get-Date -Format o), $why)
    Get-ChildItem -LiteralPath $backup -Directory | Sort-Object Name -Descending |
        Select-Object -Skip $Keep | Remove-Item -Recurse -Force
    Write-Host "kept $to"
}

if ($List) {
    Get-ChildItem -LiteralPath $backup -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First $Keep Name, LastWriteTime
    return
}

if ($Restore) {
    $snap = if ($Restore -eq 'latest') {
        Get-ChildItem -LiteralPath $backup -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | Select-Object -First 1
    } else {
        Get-Item -LiteralPath (Join-Path $backup $Restore) -ErrorAction SilentlyContinue
    }
    if (-not $snap) { Write-Host 'nothing to restore'; return }
    foreach ($user in Get-ChildItem -LiteralPath $snap.FullName -Directory) {
        $target = Join-Path (Join-Path $data $user.Name) 'saves'
        if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
        New-Item -ItemType Directory -Force -Path (Split-Path $target -Parent) | Out-Null
        Copy-Item -LiteralPath $user.FullName -Destination $target -Recurse -Force
    }
    Write-Host "restored $($snap.FullName)"
    return
}

$seen = [bool](Get-Process victory -ErrorAction SilentlyContinue)
$last = Fingerprint
if ($last) { Snapshot 'at start' }
while ($true) {
    Start-Sleep -Seconds $EverySeconds
    $running = [bool](Get-Process victory -ErrorAction SilentlyContinue)
    if ($ExitWithoutGame) {
        if ($running) { $seen = $true } elseif ($seen) { return }
    }
    $now = Fingerprint
    if ($now -and $now -ne $last) { $last = $now; Snapshot 'changed' }
}
