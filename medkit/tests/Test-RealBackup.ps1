#requires -Version 5.1
<#
  Digital Nerve Med Kit - the real B-Connect backup, on a real Windows machine.

  Takes the pharmacy's own .Gen (1.06 GB, 221 tables, ~7 million rows), runs
  MedKit.ps1 on it exactly as the owner would, and reports what a person needs
  to decide whether the button "works" or "tries":
      tables exported, total rows, biggest table, total CSV bytes, total time,
      and whether a reversed-Arabic column came out identical to its decoded value.

  The backup itself is never modified: SHA-256 is compared before and after.
  No output from this script leaves the machine except this summary.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Gen,
    [string]$OutRoot = (Join-Path $env:RUNNER_TEMP 'bconnect-real'),
    [int]$ExpectedTables = 221,
    [int]$SampleRows = 200
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
. (Join-Path $root 'MedKit.Core.ps1')
. (Join-Path $root 'MedKit.Sql.ps1')
. (Join-Path $root 'MedKit.Engine.ps1')

$report = [ordered]@{
    startedAt = (Get-Date).ToString('s')
    backup = [ordered]@{}
    engine = [ordered]@{}
    run = [ordered]@{}
    output = [ordered]@{}
    tables = @()
    arabic = [ordered]@{}
    verdict = ''
}
function Say { param([string]$m) Write-Host $m }

function Read-CsvHead {
    # Only the beginning of a CSV: a 6-million-row table can be half a gigabyte, and
    # reading it whole just to find one Arabic value would be its own memory problem.
    param([string]$Path, [int]$MaxBytes = 20000000)
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $n = [int][Math]::Min($MaxBytes, $fs.Length)
        $buf = New-Object byte[] $n
        $read = $fs.Read($buf, 0, $n)
    } finally { $fs.Dispose() }
    return [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
}


New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null
Say "Med Kit on the real B-Connect backup"
Say ("  file: {0} ({1:N0} bytes)" -f $Gen, (Get-Item -LiteralPath $Gen).Length)

# --------------------------------------------------------------- the file ----
$shaBefore = Get-FileSha256 -Path $Gen
$sniff = Test-SqlBackupFile -Path $Gen
Say ("  sniff: sqlBackup={0} reason={1}" -f $sniff.IsSqlBackup, $sniff.Reason)
$report.backup = [ordered]@{
    path = $Gen; bytes = (Get-Item -LiteralPath $Gen).Length
    sha256 = $shaBefore; looksLikeSqlBackup = $sniff.IsSqlBackup; sniff = $sniff.Reason
}

# --------------------------------------------------------------- the engine --
$inv = Get-SqlEngineInventory -AppRoot $root
foreach ($e in @($inv.Engines)) { Say ("  engine: {0} [{1}] {2} {3}" -f $e.DataSource, $e.Kind, $e.Version, $e.State) }
Say ("  sqlcmd: found={0}" -f $inv.Sqlcmd.Found)

$sel = Select-MedKitEngine -AppRoot $root
if (-not $sel.Ok) {
    Say $sel.MessageAr
    $report.verdict = 'no usable engine: ' + $sel.MessageEn
    $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $OutRoot 'real-summary.json') -Encoding UTF8
    exit 1
}
Say ("  chosen: {0} ({1}) access={2}" -f $sel.Chosen.Engine.DataSource, $sel.Chosen.Version, $sel.Chosen.Access)
$report.engine = [ordered]@{
    dataSource = $sel.Chosen.Engine.DataSource; kind = $sel.Chosen.Engine.Kind
    version = $sel.Chosen.Version; access = $sel.Chosen.Access
    all = @($inv.Engines | ForEach-Object { [pscustomobject]@{ dataSource = $_.DataSource; kind = $_.Kind; version = $_.Version } })
}

# --------------------------------------------------------------- the run -----
$runOut = Join-Path $OutRoot 'medkit-out'
if (Test-Path $runOut) { Remove-Item -LiteralPath $runOut -Recurse -Force }
Say ''
Say 'Running MedKit.ps1 (this is the whole thing: restore, gate, export, manifest, report)'
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath 'powershell.exe' `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'MedKit.ps1'),
                    '-InputPath', $Gen, '-OutDir', $runOut, '-NoGui', '-Force', '-KeepDatabase') `
    -Wait -PassThru -NoNewWindow
$sw.Stop()
$shaAfter = Get-FileSha256 -Path $Gen
Say ("  exit={0} total={1:N1}s sourceUnchanged={2}" -f $p.ExitCode, $sw.Elapsed.TotalSeconds, ($shaBefore -eq $shaAfter))
$report.run = [ordered]@{
    exitCode = $p.ExitCode; totalSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
    sourceUnchanged = ($shaBefore -eq $shaAfter)
}

$logPath = Join-Path $runOut 'medkit.log'
if (Test-Path $logPath) {
    Say '  --- log tail ---'
    Get-Content -LiteralPath $logPath -Tail 25 | ForEach-Object { Say ("     " + $_) }
    # phase timing out of the tool's own log
    $logLines = @(Get-Content -LiteralPath $logPath -Encoding UTF8)
    $stampOf = {
        param($pattern)
        $l = $logLines | Where-Object { $_ -match $pattern } | Select-Object -First 1
        if (-not $l) { return $null }
        try { return [datetime]::ParseExact((($l -split ' ')[0]), 'HH:mm:ss', $null) } catch { return $null }
    }
    $tConn = & $stampOf 'Connected:'
    $tGate = & $stampOf 'Running the import gate'
    $tFound = & $stampOf 'Found [0-9]+ tables'
    $tDone = & $stampOf 'DONE:'
    $ph = [ordered]@{}
    if ($tConn -and $tGate) { $ph.restoreSeconds = [Math]::Round(($tGate - $tConn).TotalSeconds, 1) }
    if ($tGate -and $tFound) { $ph.gateSeconds = [Math]::Round(($tFound - $tGate).TotalSeconds, 1) }
    if ($tFound -and $tDone) { $ph.exportSeconds = [Math]::Round(($tDone - $tFound).TotalSeconds, 1) }
    $report.run.phases = $ph
    Say ("  phases: restore {0}s, gate {1}s, export {2}s" -f $ph.restoreSeconds, $ph.gateSeconds, $ph.exportSeconds)
}

# --------------------------------------------------------------- the output --
$manifestPath = Join-Path $runOut 'manifest.json'
if (Test-Path $manifestPath) {
    $mj = ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    $tbl = @($mj.tables | ForEach-Object {
        [pscustomobject]@{ table = $_.Table; rows = [int]$_.Rows; columns = [int]$_.Columns; folder = $_.Folder; file = $_.File }
    })
    $report.tables = $tbl
    $report.output = [ordered]@{
        tables = [int]$mj.counts.tables
        rows = [int]$mj.counts.rows
        files = [int]$mj.counts.outputFiles
        expectedTables = $ExpectedTables
        tablesMatchMemory = ([int]$mj.counts.tables -eq $ExpectedTables)
        gate = [string]$mj.gate.verdict
        engine = [string]$mj.database.instance
        sqlcmdFound = [bool]$mj.sqlcmd.found
    }
    $biggest = $tbl | Sort-Object -Property rows -Descending | Select-Object -First 1
    $report.output.biggestTable = $biggest
    $csvs = @(Get-ChildItem -LiteralPath $runOut -Recurse -File -Filter '*.csv' -ErrorAction SilentlyContinue)
    $csvBytes = 0
    foreach ($c in $csvs) { $csvBytes += $c.Length }
    $report.output.csvFiles = $csvs.Count
    $report.output.csvBytes = $csvBytes
    $report.output.totalBytes = (Get-ChildItem -LiteralPath $runOut -Recurse -File | Measure-Object -Property Length -Sum).Sum

    Say ''
    Say ("  tables: {0} (memory says {1})" -f $mj.counts.tables, $ExpectedTables)
    Say ("  rows:   {0}" -f $mj.counts.rows)
    if ($biggest) { Say ("  biggest: {0} with {1} rows, {2} columns" -f $biggest.table, $biggest.rows, $biggest.columns) }
    Say ("  csv:    {0} files, {1:N1} MB" -f $csvs.Count, ($csvBytes / 1MB))
    Say ("  gate:   {0}" -f $mj.gate.verdict)
    if ($tbl.Count -lt $ExpectedTables) {
        Say '  tables that came out (name, rows):'
        foreach ($t in ($tbl | Sort-Object table)) { Say ("     {0,-40} {1,10}" -f $t.table, $t.rows) }
    }
} else {
    $report.output = [ordered]@{ tables = 0; rows = 0; manifestMissing = $true }
    Say '  manifest.json is missing - the run did not get to the export'
}

# --------------------------------------------------- the Arabic round trip ---
# B-Connect stores Arabic as single-byte cp1256 written backwards. The right value
# is that byte string reversed and decoded as cp1256. The database is kept for this
# step only, so the CSV can be compared cell by cell against the engine's own bytes,
# then dropped. This is the check that says "identical", not "looks Arabic".
$dbName = ''
if (Test-Path $manifestPath) {
    $mjA = ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    $dbName = [string]$mjA.database.databaseName
}
if ($dbName) {
    $cp = [System.Text.Encoding]::GetEncoding(1256)
    $latin = [System.Text.Encoding]::GetEncoding(28591)
    $prov = $null
    try { $prov = New-SqlProvider -DataSource $sel.Chosen.Engine.DataSource -Database $dbName -WindowsAuth } catch { }
    $checked = 0; $matched = 0; $mismatched = 0
    $examples = New-Object System.Collections.ArrayList
    if ($prov) {
        $mjB = ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
        $tblInfo = @($mjB.tables)
        $tried = 0
        foreach ($t in $tblInfo) {
            if ($tried -ge 8 -or $checked -ge 40) { break }
            $tbl = [string]$t.Table
            $csvPath = [string]$t.File
            if (-not (Test-Path -LiteralPath $csvPath)) { continue }
            $tblEsc = $tbl.Replace(']', ']]')
            $colQuery = "SELECT c.name FROM sys.columns c JOIN sys.types ty ON ty.user_type_id = c.user_type_id WHERE c.object_id = OBJECT_ID(N'[dbo].[" + $tblEsc + "]') AND ty.name = 'varchar' AND c.max_length >= 20"
            $cols = @((Invoke-SqlReader -Provider $prov -Query $colQuery).Rows | ForEach-Object { [string]$_[0] })
            if ($cols.Count -eq 0) { continue }
            $tried++
            $csvText = Read-CsvHead -Path $csvPath
            foreach ($col in $cols) {
                if ($checked -ge 40) { break }
                $colEsc = $col.Replace(']', ']]')
                $q = "SELECT TOP 5 [$colEsc] FROM [dbo].[$tblEsc] WHERE [$colEsc] IS NOT NULL AND LEN([$colEsc]) > 6"
                $rows = @((Invoke-SqlReader -Provider $prov -Query $q).Rows)
                foreach ($r in $rows) {
                    $stored = [string]$r[0]
                    if ([string]::IsNullOrWhiteSpace($stored)) { continue }
                    if ((Get-ArabicCharRatio -Text $stored) -gt 0.5) { continue }
                    $b = $latin.GetBytes($stored)
                    [array]::Reverse($b)
                    $decoded = $cp.GetString($b)
                    if ((Get-ArabicCharRatio -Text $decoded) -lt 0.5) { continue }
                    $checked++
                    $inCsv = $csvText.Contains($decoded)
                    if ($inCsv) { $matched++ } else { $mismatched++ }
                    if ($examples.Count -lt 4) {
                        [void]$examples.Add([pscustomobject]@{ table = $tbl; column = $col; stored = $stored; decoded = $decoded; inCsv = $inCsv })
                    }
                }
            }
        }
        $report.arabic = [ordered]@{
            checked = $checked; matched = $matched; mismatched = $mismatched
            examples = @($examples)
            strategy = $(if ($mjB.arabic) { [string]$mjB.arabic.strategy } else { '' })
            columns = @($(if ($mjB.arabic) { $mjB.arabic.columns } else { @() }) | Select-Object -First 10)
        }
        Say ''
        Say ("  arabic: {0} values compared, {1} identical, {2} different" -f $checked, $matched, $mismatched)
        foreach ($ex in $examples) {
            Say ("     {0}.{1}: stored '{2}' -> '{3}' inCsv={4}" -f $ex.table, $ex.column, $ex.stored, $ex.decoded, $ex.inCsv)
        }
        Say ("     tool strategy: {0}" -f $report.arabic.strategy)
        foreach ($c in $report.arabic.columns) { Say ("       " + $c) }
    }
    if ($prov) {
        $drop = Drop-TempDatabase -Provider $prov -DatabaseName $dbName
        Say ("  dropped the kept database {0}: {1}" -f $dbName, $drop.Dropped)
        $report.output.databaseDropped = $drop.Dropped
    }
}

$report.finishedAt = (Get-Date).ToString('s')
$ok = ($report.run.exitCode -eq 0) -and ($report.output.tables -gt 0) -and ($report.run.sourceUnchanged)
$report.verdict = $(if ($ok) { 'PASS' } else { 'FAIL' })
$summary = Join-Path $OutRoot 'real-summary.json'
$report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $summary -Encoding UTF8

Say ''
Say '================ REAL BACKUP SUMMARY ================'
Say ("file        : {0:N1} MB" -f ($report.backup.bytes / 1MB))
Say ("engine      : {0} ({1})" -f $report.engine.dataSource, $report.engine.kind)
Say ("total time  : {0:N1} s" -f $report.run.totalSeconds)
Say ("tables      : {0} (expected {1})" -f $report.output.tables, $ExpectedTables)
Say ("rows        : {0}" -f $report.output.rows)
if ($report.output.biggestTable) { Say ("biggest     : {0} = {1} rows" -f $report.output.biggestTable.table, $report.output.biggestTable.rows) }
Say ("csv         : {0} files, {1:N1} MB" -f $report.output.csvFiles, ($report.output.csvBytes / 1MB))
Say ("gate        : {0}" -f $report.output.gate)
Say ("source kept : {0}" -f $report.run.sourceUnchanged)
Say ("verdict     : {0}" -f $report.verdict)
Say ("summary     : {0}" -f $summary)
Say '====================================================='
if (-not $ok) { exit 1 }
exit 0
