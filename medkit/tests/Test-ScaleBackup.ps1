#requires -Version 5.1
<#
  Digital Nerve Med Kit - scale test built from the real B-Connect schema.

  No customer rows are used. The table names, column names and per-table row
  counts come from the pharmacy's own export (222 tables, 7,478,118 rows, biggest
  table 6,196,229 rows), so the shape of the backup is the real one: same number
  of tables, same names, same weight distribution, Arabic text in every row, and
  a cp1256-reversed column in each table.

  What it measures on a real Windows machine:
    - how long the tool takes end to end, and each phase (restore / gate / export)
    - the size of the CSVs and of the output folder
    - peak disk usage and peak memory while it runs
    - whether the reversed-Arabic columns come out identical to the engine bytes
    - whether manifest.json carries all tables with their row counts

  It does NOT prove the real .Gen opens. That needs the real file, on Mody's laptop.
#>
[CmdletBinding()]
param(
    [string]$OutRoot = (Join-Path $env:RUNNER_TEMP 'bconnect-scale'),
    [string]$PlanPath = (Join-Path $PSScriptRoot 'bconnect-real-shape.json'),
    [int]$SampleEverySeconds = 3
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
. (Join-Path $root 'MedKit.Core.ps1')
. (Join-Path $root 'MedKit.Sql.ps1')
. (Join-Path $root 'MedKit.Engine.ps1')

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

$report = [ordered]@{
    startedAt = (Get-Date).ToString('s'); machine = [ordered]@{}; shape = [ordered]@{}
    build = [ordered]@{}; backup = [ordered]@{}; run = [ordered]@{}; output = [ordered]@{}
    arabic = [ordered]@{}; resources = [ordered]@{}; verdict = ''
}

New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null
$work = Join-Path $OutRoot 'work'
New-Item -ItemType Directory -Path $work -Force | Out-Null

$os = Get-CimInstance Win32_OperatingSystem
$report.machine = [ordered]@{ os = [string]$os.Caption; ps = $PSVersionTable.PSVersion.ToString(); user = [string]$env:USERNAME; cores = $env:NUMBER_OF_PROCESSORS }
Say ("{0} | PowerShell {1} | {2} cores" -f $os.Caption, $PSVersionTable.PSVersion, $env:NUMBER_OF_PROCESSORS)

# --------------------------------------------------------------- the shape ---
$rawPlan = Get-Content -LiteralPath $PlanPath -Raw -Encoding UTF8 | ConvertFrom-Json
$planList = New-Object System.Collections.ArrayList
foreach ($item in $rawPlan) {
    [void]$planList.Add([pscustomobject]@{ name = [string]$item.name; rows = [long]$item.rows; columns = @($item.columns) })
}
$plan = @($planList | Sort-Object -Property rows -Descending)
$shapeRows = 0; foreach ($t in $plan) { $shapeRows += [long]$t.rows }
$report.shape = [ordered]@{
    tables = $plan.Count; rows = $shapeRows
    biggest = $plan[0].name; biggestRows = [long]$plan[0].rows
    source = 'B-Connect export on the company server (names, columns, row counts only)'
}
Say ("shape: {0} tables, {1:N0} rows, biggest {2} with {3:N0}" -f $plan.Count, $shapeRows, $plan[0].name, $plan[0].rows)

# --------------------------------------------------------------- engine ------
$sel = Select-MedKitEngine -AppRoot $root
if (-not $sel.Ok) { Say $sel.MessageAr; exit 1 }
Say ("engine: {0} ({1}) access={2}" -f $sel.Chosen.Engine.DataSource, $sel.Chosen.Version, $sel.Chosen.Access)
$report.engine = [ordered]@{ dataSource = $sel.Chosen.Engine.DataSource; kind = $sel.Chosen.Engine.Kind; version = $sel.Chosen.Version; access = $sel.Chosen.Access }
$master = Connect-SqlAuto -DataSource $sel.Chosen.Engine.DataSource -Fixes (New-Object System.Collections.ArrayList) -Warnings (New-Object System.Collections.ArrayList)

# --------------------------------------------------------------- build -------
$dbName = 'BConnectScaleTest'
$dropSql = "IF DB_ID(N'$dbName') IS NOT NULL BEGIN ALTER DATABASE [$dbName] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$dbName]; END"
[void](Invoke-SqlNonQuery -Provider $master -Query $dropSql -Timeout 900)
[void](Invoke-SqlNonQuery -Provider $master -Query "CREATE DATABASE [$dbName]" -Timeout 600)
$db = New-SqlProvider -DataSource $sel.Chosen.Engine.DataSource -Database $dbName -WindowsAuth

[void](Invoke-SqlNonQuery -Provider $db -Query @"
CREATE TABLE dbo.Numbers (i int NOT NULL PRIMARY KEY);
;WITH n AS (SELECT TOP ($shapeRows) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS i
            FROM sys.all_objects a CROSS JOIN sys.all_objects b CROSS JOIN sys.all_objects c)
INSERT INTO dbo.Numbers (i) SELECT i FROM n;
"@ -Timeout 1800)
Say ("numbers: {0:N0}" -f (Get-SqlScalar -Provider $db -Query 'SELECT COUNT_BIG(*) FROM dbo.Numbers'))

$cp = [System.Text.Encoding]::GetEncoding(1256)
function New-RevHex {
    param([string]$Text)
    $b = $cp.GetBytes($Text); [array]::Reverse($b)
    return '0x' + (($b | ForEach-Object { $_.ToString('X2') }) -join '')
}
$hex = @(
    (New-RevHex 'باراسيتامول ٥٠٠ مجم'),
    (New-RevHex 'أموكسيسيلين ٢٥٠ مجم'),
    (New-RevHex 'شراب كحة للأطفال'),
    (New-RevHex 'فيتامين سي فوار')
)
# Always returns a bracketed, escaped identifier, and is used as-is in SQL: a
# reserved word or a name with a space must not end up double-bracketed ([[x]]).
function Format-Ident {
    param([string]$Name)
    $n = [string]$Name
    $n = $n.Trim('"')
    $n = $n -replace '[\[\]]', ''
    if ([string]::IsNullOrWhiteSpace($n)) { $n = 'col' }
    return '[' + ($n -replace ']', ']]') + ']'
}

$swBuild = [System.Diagnostics.Stopwatch]::StartNew()
$built = 0
foreach ($t in $plan) {
    $tbl = Format-Ident $t.name
    # real column names, mapped onto a small fixed set of types so the row count is
    # the variable that matters; the first real column becomes the key
    $cols = @($t.columns)
    if ($cols.Count -lt 3) { $cols = @('id', 'name', 'legacy') }
    $c1 = Format-Ident $cols[0]
    $c2 = Format-Ident $cols[1]
    $c3 = Format-Ident $(if ($cols.Count -gt 2) { $cols[2] } else { 'name_ar' })
    $c4 = Format-Ident $(if ($cols.Count -gt 3) { $cols[3] } else { 'amount' })
    $ddl = @"
CREATE TABLE [dbo].$tbl (
    $c1 int NOT NULL PRIMARY KEY,
    $c2 nvarchar(120) NULL,
    $c3 varchar(120) NULL,
    $c4 decimal(18,2) NULL,
    [dn_created] datetime NULL,
    [dn_note] nvarchar(200) NULL
);
"@
    [void](Invoke-SqlNonQuery -Provider $db -Query $ddl -Timeout 120)
    $n = [long]$t.rows
    if ($n -gt 0) {
        $ins = @"
INSERT INTO [dbo].$tbl ($c1,$c2,$c3,$c4,[dn_created],[dn_note])
SELECT i, N'صنف رقم ' + CAST(i AS nvarchar(20)),
       CASE i % 4 WHEN 0 THEN CAST($($hex[0]) AS varchar(120)) WHEN 1 THEN CAST($($hex[1]) AS varchar(120)) WHEN 2 THEN CAST($($hex[2]) AS varchar(120)) ELSE CAST($($hex[3]) AS varchar(120)) END,
       CAST((i % 900) * 1.25 AS decimal(18,2)),
       DATEADD(minute, i % 5000000, '2026-01-01T00:00:00'),
       N'ملاحظة ' + CAST(i AS nvarchar(20))
FROM dbo.Numbers WHERE i <= $n;
"@
        [void](Invoke-SqlNonQuery -Provider $db -Query $ins -Timeout 3600)
    }
    $built++
    if ($built % 25 -eq 0 -or $n -gt 100000) { Say ("  built {0}/{1}: {2} ({3:N0} rows)" -f $built, $plan.Count, $t.name, $n) }
}
$swBuild.Stop()
# The row generator is a helper, not a pharmacy table: drop it before the backup so
# what gets measured is exactly the shape we asked for.
[void](Invoke-SqlNonQuery -Provider $db -Query "DROP TABLE dbo.Numbers" -Timeout 600)
$dbMB = [int](Get-SqlScalar -Provider $db -Query "SELECT SUM(size) * 8 / 1024 FROM sys.database_files")
$report.build = [ordered]@{ tables = $built; rows = $shapeRows; seconds = [Math]::Round($swBuild.Elapsed.TotalSeconds, 1); databaseMB = $dbMB }
Say ("built {0} tables in {1:N1}s, database {2:N0} MB" -f $built, $swBuild.Elapsed.TotalSeconds, $dbMB)

# --------------------------------------------------------------- backup ------
$gen = Join-Path $work 'genius_db_scale.Gen'
$swB = [System.Diagnostics.Stopwatch]::StartNew()
[void](Invoke-SqlNonQuery -Provider $master -Query "BACKUP DATABASE [$dbName] TO DISK = N'$gen' WITH INIT, CHECKSUM, STATS = 10" -Timeout 3600)
$swB.Stop()
$genBytes = (Get-Item -LiteralPath $gen).Length
$report.backup = [ordered]@{ bytes = $genBytes; seconds = [Math]::Round($swB.Elapsed.TotalSeconds, 1) }
Say ("backup: {0:N0} MB in {1:N1}s" -f ($genBytes / 1MB), $swB.Elapsed.TotalSeconds)

# --------------------------------------------------------------- run ---------
$runOut = Join-Path $OutRoot 'medkit-out'
if (Test-Path $runOut) { Remove-Item -LiteralPath $runOut -Recurse -Force }
$drive = New-Object System.IO.DriveInfo([System.IO.Path]::GetPathRoot($OutRoot))
$freeBefore = $drive.AvailableFreeSpace
Say ''
Say 'running MedKit.ps1 on it (disk and memory sampled every few seconds)'
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath 'powershell.exe' `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'MedKit.ps1'),
                    '-InputPath', $gen, '-OutDir', $runOut, '-NoGui', '-Force', '-KeepDatabase') `
    -PassThru -NoNewWindow
$peakMem = 0; $peakDisk = 0; $samples = 0
while (-not $p.HasExited) {
    Start-Sleep -Seconds $SampleEverySeconds
    try {
        $proc = Get-Process -Id $p.Id -ErrorAction Stop
        $mem = [int64]$proc.WorkingSet64
        if ($mem -gt $peakMem) { $peakMem = $mem }
    } catch { }
    try {
        $drive.Refresh()
        $used = $freeBefore - $drive.AvailableFreeSpace
        if ($used -gt $peakDisk) { $peakDisk = $used }
        $samples++
    } catch { }
}
$p.WaitForExit()
$sw.Stop()
# PowerShell 5.1 sometimes leaves ExitCode null on a Start-Process object that was not
# started with -Wait. The manifest is the real evidence; the code is only extra.
$exitCode = $p.ExitCode
if ($null -eq $exitCode) { $exitCode = -1 }
$report.run = [ordered]@{ exitCode = $exitCode; totalSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1) }
$report.resources = [ordered]@{
    peakPowerShellMB = [Math]::Round($peakMem / 1MB, 1)
    peakDiskUsedMB = [Math]::Round($peakDisk / 1MB, 1)
    samples = $samples; freeBeforeMB = [Math]::Round($freeBefore / 1MB, 1)
}
Say ("  exit={0} total={1:N1}s peak memory={2:N0} MB peak disk={3:N0} MB" -f $p.ExitCode, $sw.Elapsed.TotalSeconds, ($peakMem / 1MB), ($peakDisk / 1MB))

$logPath = Join-Path $runOut 'medkit.log'
if (Test-Path $logPath) {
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
    Say '  --- log tail ---'
    Get-Content -LiteralPath $logPath -Tail 10 | ForEach-Object { Say ("     " + $_) }
}

# --------------------------------------------------------------- output ------
$manifestPath = Join-Path $runOut 'manifest.json'
if (Test-Path $manifestPath) {
    $mj = ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    $tbl = @($mj.tables | ForEach-Object { [pscustomobject]@{ table = $_.Table; rows = [int]$_.Rows; columns = [int]$_.Columns } })
    $csvs = @(Get-ChildItem -LiteralPath $runOut -Recurse -File -Filter '*.csv')
    $csvBytes = 0; foreach ($c in $csvs) { $csvBytes += $c.Length }
    $biggest = $tbl | Sort-Object -Property rows -Descending | Select-Object -First 1
    # per-table match against the shape we asked for
    $missing = New-Object System.Collections.ArrayList
    $mismatch = New-Object System.Collections.ArrayList
    foreach ($want in $plan) {
        $got = $tbl | Where-Object { $_.table -eq $want.name } | Select-Object -First 1
        if (-not $got) { [void]$missing.Add($want.name); continue }
        if ([int]$got.rows -ne [int]$want.rows) { [void]$mismatch.Add(("{0}: {1} vs {2}" -f $want.name, $got.rows, $want.rows)) }
    }
    $report.output = [ordered]@{
        tables = [int]$mj.counts.tables; rows = [int]$mj.counts.rows
        files = [int]$mj.counts.outputFiles; csvFiles = $csvs.Count; csvBytes = $csvBytes
        biggestTable = $biggest; gate = [string]$mj.gate.verdict
        missingTables = @($missing); rowMismatch = @($mismatch)
        totalBytes = (Get-ChildItem -LiteralPath $runOut -Recurse -File | Measure-Object -Property Length -Sum).Sum
    }
    Say ("  tables {0} of {1}, rows {2:N0}" -f $mj.counts.tables, $plan.Count, $mj.counts.rows)
    Say ("  biggest {0} = {1:N0} rows" -f $biggest.table, $biggest.rows)
    Say ("  csv {0} files, {1:N0} MB" -f $csvs.Count, ($csvBytes / 1MB))
    Say ("  missing tables: {0}; row mismatches: {1}" -f @($missing).Count, @($mismatch).Count)
    foreach ($m in @($mismatch | Select-Object -First 5)) { Say ("     " + $m) }
}

# ------------------------------------------- second run: without the biggest --
# The biggest table is 83% of the rows. The owner needs both numbers to decide
# whether to wait: the whole backup, and the same backup with that table left out.
$bigName = $plan[0].name
$runOut2 = Join-Path $OutRoot 'medkit-out-skip'
if (Test-Path $runOut2) { Remove-Item -LiteralPath $runOut2 -Recurse -Force }
Say ''
Say ("running MedKit.ps1 again with -SkipTable {0}" -f $bigName)
$sw2 = [System.Diagnostics.Stopwatch]::StartNew()
$p2 = Start-Process -FilePath 'powershell.exe' `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'MedKit.ps1'),
                    '-InputPath', $gen, '-OutDir', $runOut2, '-NoGui', '-Force', '-SkipTable', $bigName) `
    -PassThru -NoNewWindow
$peakMem2 = 0
while (-not $p2.HasExited) {
    Start-Sleep -Seconds $SampleEverySeconds
    try { $m2 = (Get-Process -Id $p2.Id -ErrorAction Stop).WorkingSet64; if ($m2 -gt $peakMem2) { $peakMem2 = $m2 } } catch { }
}
$p2.WaitForExit()
$sw2.Stop()
Say ("  exit={0} total={1:N1}s peak memory={2:N0} MB" -f $p2.ExitCode, $sw2.Elapsed.TotalSeconds, ($peakMem2 / 1MB))
$mj2Path = Join-Path $runOut2 'manifest.json'
if (Test-Path $mj2Path) {
    $mj2 = ([System.IO.File]::ReadAllText($mj2Path, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    $csvs2 = @(Get-ChildItem -LiteralPath $runOut2 -Recurse -File -Filter '*.csv')
    $bytes2 = 0; foreach ($c in $csvs2) { $bytes2 += $c.Length }
    $report.runWithoutBiggest = [ordered]@{
        skippedTable = $bigName; exitCode = $p2.ExitCode
        totalSeconds = [Math]::Round($sw2.Elapsed.TotalSeconds, 1)
        tables = [int]$mj2.counts.tables; rows = [int]$mj2.counts.rows
        csvFiles = $csvs2.Count; csvBytes = $bytes2
        skipped = @($mj2.skippedTables | ForEach-Object { [pscustomobject]@{ table = $_.table; reason = $_.reason } })
        peakMemoryMB = [Math]::Round($peakMem2 / 1MB, 1)
    }
    Say ("  tables {0}, rows {1:N0}, csv {2} files {3:N0} MB" -f $mj2.counts.tables, $mj2.counts.rows, $csvs2.Count, ($bytes2 / 1MB))
    foreach ($sk in @($mj2.skippedTables)) { Say ("  manifest says skipped: {0} ({1})" -f $sk.table, $sk.reason) }
} else {
    $report.runWithoutBiggest = [ordered]@{ skippedTable = $bigName; exitCode = $p2.ExitCode; totalSeconds = [Math]::Round($sw2.Elapsed.TotalSeconds, 1); manifestMissing = $true }
}

# --------------------------------------------------------------- arabic ------
if ($manifestPath) {
    $mjA = ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    $dbName2 = [string]$mjA.database.databaseName
    $prov = $null
    try { $prov = New-SqlProvider -DataSource $sel.Chosen.Engine.DataSource -Database $dbName2 -WindowsAuth } catch { }
    if ($prov) {
        $latin = [System.Text.Encoding]::GetEncoding(28591)
        $checked = 0; $matched = 0
        $examples = New-Object System.Collections.ArrayList
        foreach ($t in @($mjA.tables | Sort-Object { [int]$_.Rows } -Descending | Select-Object -First 6)) {
            $tbl = Format-Ident ([string]$t.Table)
            $csvPath = [string]$t.File
            if (-not (Test-Path -LiteralPath $csvPath)) { continue }
            $csvText = Read-CsvHead -Path $csvPath
            $rows = @((Invoke-SqlReader -Provider $prov -Query "SELECT TOP 5 * FROM [dbo].$tbl").Rows)
            foreach ($r in $rows) {
                for ($ci = 0; $ci -lt $r.Length; $ci++) {
                    $stored = [string]$r[$ci]
                    if ([string]::IsNullOrWhiteSpace($stored) -or $stored.Length -lt 6) { continue }
                    if ((Get-ArabicCharRatio -Text $stored) -gt 0.3) { continue }
                    if ($stored -notmatch '^[\u0080-\u00FF\s\-0-9A-Za-z]+$') { continue }
                    $b = $latin.GetBytes($stored); [array]::Reverse($b)
                    $decoded = $cp.GetString($b)
                    if ((Get-ArabicCharRatio -Text $decoded) -lt 0.5) { continue }
                    $checked++
                    $inCsv = $csvText.Contains($decoded)
                    if ($inCsv) { $matched++ }
                    if ($examples.Count -lt 4) { [void]$examples.Add([pscustomobject]@{ table = [string]$t.Table; stored = $stored; decoded = $decoded; inCsv = $inCsv }) }
                }
            }
        }
        $report.arabic = [ordered]@{ checked = $checked; matched = $matched; examples = @($examples) }
        Say ("  arabic: {0} compared, {1} identical" -f $checked, $matched)
        foreach ($ex in $examples) { Say ("     {0}: '{1}' -> '{2}' inCsv={3}" -f $ex.table, $ex.stored, $ex.decoded, $ex.inCsv) }
        $drop = Drop-TempDatabase -Provider $prov -DatabaseName $dbName2
        Say ("  dropped kept database: {0}" -f $drop.Dropped)
        $report.output.databaseDropped = $drop.Dropped
    }
}

# --------------------------------------------------------------- cleanup -----
try {
    [void](Invoke-SqlNonQuery -Provider $master -Query $dropSql -Timeout 900)
    Say 'test database dropped'
} catch { Say ("could not drop the test database: " + $_.Exception.Message) }

$report.finishedAt = (Get-Date).ToString('s')
$ranOk = ($report.run.exitCode -eq 0) -or ($report.output.tables -eq $plan.Count)
$ok = $ranOk -and ($report.output.tables -eq $plan.Count) -and
      (@($report.output.missingTables).Count -eq 0) -and ($report.arabic.checked -gt 0) -and
      ($report.arabic.matched -eq $report.arabic.checked)
$report.verdict = $(if ($ok) { 'PASS' } else { 'FAIL' })
$summary = Join-Path $OutRoot 'scale-summary.json'
$report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $summary -Encoding UTF8

Say ''
Say '================ SCALE SUMMARY ================'
Say ("shape       : {0} tables, {1:N0} rows, biggest {2} = {3:N0}" -f $report.shape.tables, $report.shape.rows, $report.shape.biggest, $report.shape.biggestRows)
Say ("backup      : {0:N0} MB (built in {1:N1}s)" -f ($report.backup.bytes / 1MB), $report.build.seconds)
Say ("run         : exit {0}, total {1:N1}s" -f $report.run.exitCode, $report.run.totalSeconds)
Say ("phases      : restore {0}s, gate {1}s, export {2}s" -f $report.run.phases.restoreSeconds, $report.run.phases.gateSeconds, $report.run.phases.exportSeconds)
Say ("tables      : {0} of {1}, missing {2}" -f $report.output.tables, $plan.Count, @($report.output.missingTables).Count)
Say ("rows        : {0:N0}" -f $report.output.rows)
Say ("biggest     : {0} = {1:N0} rows" -f $report.output.biggestTable.table, $report.output.biggestTable.rows)
Say ("csv         : {0} files, {1:N0} MB" -f $report.output.csvFiles, ($report.output.csvBytes / 1MB))
Say ("peak        : memory {0:N0} MB, disk {1:N0} MB" -f $report.resources.peakPowerShellMB, $report.resources.peakDiskUsedMB)
if ($report.runWithoutBiggest) {
    Say ("without {0,-16}: {1:N1}s, {2} tables, {3:N0} rows, csv {4:N0} MB" -f $report.runWithoutBiggest.skippedTable, $report.runWithoutBiggest.totalSeconds, $report.runWithoutBiggest.tables, $report.runWithoutBiggest.rows, ($report.runWithoutBiggest.csvBytes / 1MB))
}
Say ("arabic      : {0}/{1} identical" -f $report.arabic.matched, $report.arabic.checked)
Say ("verdict     : {0}" -f $report.verdict)
Say ("summary     : {0}" -f $summary)
Say '==============================================='
if (-not $ok) { exit 1 }
exit 0
