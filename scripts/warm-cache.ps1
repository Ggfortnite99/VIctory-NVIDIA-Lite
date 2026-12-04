# Keeps the host pipeline cache warm.
#
# The title creates about 100,000 pipelines and draws with a few thousand of them. Each one the driver has not
# compiled before is compiled inside the frame that first binds it: `slow-pipelines.txt` in the cache folder has
# 7,652 of them at a mean 2.6 ms and a worst of 39 ms, which is 19.7 s of the frame's own time spent in the
# compiler across a few hours. `victory warm` makes them ahead of a run, in processes of their own, so a draw
# that asks for one finds it already made.
#
# This is run by `play-foxhound.ps1` when the title stops, hidden and at idle priority, so the pipelines that run
# met for the first time are made before the next one starts. It is also the way to fill the cache by hand:
#
#   .\scripts\warm-cache.ps1              the pipelines earlier runs drew with (a few minutes, the first time)
#   .\scripts\warm-cache.ps1 -All         every pipeline the title ever created (much longer)
#   .\scripts\warm-cache.ps1 -Wait        in this window, and wait for it
#
# It goes on where it was stopped: what is already made is skipped (`warm-done.txt`), so a second run costs
# seconds. A change of the translator or of the driver starts it over, which is correct: the old pipelines
# cannot be used with the new code.
param(
    [ValidateSet('diag', 'release')][string]$Build = 'release',
    # Every pipeline the title ever created, not only the ones earlier runs drew with.
    [switch]$All,
    # Run in this window and wait, instead of starting a hidden process.
    [switch]$Wait,
    [switch]$Quiet
)
$repo = Split-Path $PSScriptRoot -Parent
$victory = Join-Path $repo "target\$Build\victory.exe"
if (-not (Test-Path -LiteralPath $victory)) {
    if (-not $Quiet) { Write-Host "No ${victory}; build it first (README)." }
    return
}
# Not while the title runs: the compiler would take the cores a frame needs. The launcher starts this when the
# title stops, so this is only for a hand run.
$running = @(Get-Process victory -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID })
if ($running.Count -gt 0) {
    if (-not $Quiet) { Write-Host "victory is running (pid $($running[0].Id)); the pipeline cache waits until it stops." }
    return
}
$warmArgs = @('warm')
if (-not $All) { $warmArgs += '--used' }
if ($Wait) {
    & $victory @warmArgs
    return
}
$process = Start-Process -FilePath $victory -ArgumentList $warmArgs -WindowStyle Hidden -PassThru
if ($process) {
    # Below normal: whatever else the machine is doing comes first.
    try { $process.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::Idle } catch { }
    if (-not $Quiet) { Write-Host "Making the pipelines earlier runs drew with, hidden (victory $($process.Id))." }
}
