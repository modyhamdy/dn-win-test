param([string]$OutDir = '')
# One double-click entry point. Runs the real engine and the screenshot step in a
# separate process under a hard 60 second watchdog, so nothing can hang
# unattended on a working machine. Read only: it writes nothing outside out\.
$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
if (-not $OutDir) { $OutDir = Join-Path $Here 'out' }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir | Out-Null }
$stage  = Join-Path $OutDir 'stage.txt'
$status = Join-Path $OutDir 'screenshot-status.txt'
Remove-Item -LiteralPath $stage, $status -ErrorAction SilentlyContinue
Set-Content -LiteralPath $stage -Value 'starting' -Encoding UTF8

$exe = (Get-Process -Id $PID).Path
$childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Here 'MedKit.UiProof.ps1'), '-OutDir', $OutDir)
Write-Host '[heartbeat] 0s - starting'
$p = Start-Process -FilePath $exe -ArgumentList $childArgs -PassThru -NoNewWindow
$limit = 60
$waited = 0
while (-not $p.HasExited -and $waited -lt $limit) {
    Start-Sleep -Seconds 1
    $waited++
    if ($waited % 5 -eq 0) {
        $now = (Get-Content -LiteralPath $stage -ErrorAction SilentlyContinue | Select-Object -Last 1)
        Write-Host ("[heartbeat] {0}s - {1}" -f $waited, $now)
    }
}
if (-not $p.HasExited) {
    try { $p.Kill() } catch { }
    $now = (Get-Content -LiteralPath $stage -ErrorAction SilentlyContinue | Select-Object -Last 1)
    $msg = "screenshot step timed out after 60s, reason: still at stage '$now'"
    Set-Content -LiteralPath $status -Value $msg -Encoding UTF8
    Write-Host $msg
    exit 2
}
if ($p.ExitCode -ne 0) {
    Set-Content -LiteralPath $status -Value ("child exited with code " + $p.ExitCode) -Encoding UTF8
    Write-Host ("child failed, exit code " + $p.ExitCode)
    exit $p.ExitCode
}
Set-Content -LiteralPath $status -Value 'completed' -Encoding UTF8
Write-Host 'done'
exit 0
