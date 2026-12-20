#requires -Version 5.1
<#
  Digital Nerve Med Kit - real-Windows test for "open a B-Connect backup".

  What this does on the machine it runs on (never on a customer's):
    1. reports every SQL engine it can find (service instances + LocalDB) and sqlcmd
    2. optionally installs SQL Server Express 2019 so the "service instance" path is
       exercised exactly like Mody's laptop
    3. builds a throw-away database with two Arabic tables and backs it up to a .Gen
    4. runs MedKit.ps1 on that .Gen and measures the whole restore + export
    5. checks the output: manifest.json counts, UTF-8 BOM bytes, Arabic round-trip
    6. runs three broken inputs and records what the user would read
    7. writes summary.json next to everything else

  No customer data, no pharmacy, no production SQL Server: the database is created
  and dropped by this script.
#>
[CmdletBinding()]
param(
    [string]$OutRoot = (Join-Path $env:RUNNER_TEMP 'bconnect-engine'),
    [switch]$InstallExpress,
    [string]$ExpressUrl = 'https://go.microsoft.com/fwlink/?linkid=866658',
    [int]$ItemRows = 300,
    [int]$InvoiceRows = 150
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
    machine = [ordered]@{}
    steps = New-Object System.Collections.ArrayList
    engine = [ordered]@{}
    backup = [ordered]@{}
    run = [ordered]@{}
    output = [ordered]@{}
    negative = New-Object System.Collections.ArrayList
    verdict = ''
}

function Add-Step {
    param([string]$Name, [string]$Status, [string]$Detail = '', [double]$Seconds = 0, [long]$Bytes = 0)
    [void]$report.steps.Add([pscustomobject]@{ name = $Name; status = $Status; detail = $Detail; seconds = [Math]::Round($Seconds, 2); bytes = $Bytes })
    $line = "  [{0}] {1}{2}" -f $Status.ToUpperInvariant(), $Name, $(if ($Detail) { " - $Detail" } else { '' })
    Write-Host $line
}

function Measure-Block {
    param([scriptblock]$Block)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $value = & $Block
    $sw.Stop()
    return [pscustomobject]@{ Value = $value; Seconds = $sw.Elapsed.TotalSeconds }
}

function Get-DirSize {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $sum = 0
    Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $sum += $_.Length }
    return [int64]$sum
}

New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null
$work = Join-Path $OutRoot 'work'
New-Item -ItemType Directory -Path $work -Force | Out-Null
Write-Host "Med Kit B-Connect engine test"
Write-Host "output: $OutRoot"

# ---------------------------------------------------------------- machine ----
$os = Get-CimInstance Win32_OperatingSystem
$isAdmin = $false
try {
    $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object System.Security.Principal.WindowsPrincipal($id)
    $isAdmin = $pr.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }
$report.machine = [ordered]@{
    os = [string]$os.Caption
    version = [string]$os.Version
    ps = $PSVersionTable.PSVersion.ToString()
    user = [string]$env:USERNAME
    admin = $isAdmin
    temp = $env:RUNNER_TEMP
}
Write-Host ("  {0} {1} | PowerShell {2} | admin={3}" -f $os.Caption, $os.Version, $PSVersionTable.PSVersion, $isAdmin)

# ------------------------------------------------------------- 1 inventory ---
Write-Host ''
Write-Host '1) engine inventory'
$inv = Measure-Block { Get-SqlEngineInventory -AppRoot $root }
$inventory = $inv.Value
Add-Step -Name 'engine inventory' -Status 'pass' -Detail ("{0} engine(s); sqlcmd found={1}" -f @($inventory.Engines).Count, $inventory.Sqlcmd.Found) -Seconds $inv.Seconds
foreach ($e in @($inventory.Engines)) {
    Write-Host ("     - {0} [{1}] version {2} state {3}" -f $e.DataSource, $e.Kind, $e.Version, $e.State)
}
Write-Host ("     sqlcmd: found={0} path={1}" -f $inventory.Sqlcmd.Found, $inventory.Sqlcmd.Path)
Write-Host ("     localdb tool: found={0} instances={1} note={2}" -f $inventory.LocalDb.ToolFound, @($inventory.LocalDb.Instances).Count, $inventory.LocalDb.Note)
$report.engine.inventory = @($inventory.Engines | ForEach-Object { [pscustomobject]@{ kind = $_.Kind; dataSource = $_.DataSource; version = $_.Version; state = $_.State } })
$report.engine.sqlcmd = [pscustomobject]@{ found = $inventory.Sqlcmd.Found; path = $inventory.Sqlcmd.Path; version = $inventory.Sqlcmd.Version }
$report.engine.localdb = [pscustomobject]@{ toolFound = $inventory.LocalDb.ToolFound; instances = @($inventory.LocalDb.Instances).Count; note = $inventory.LocalDb.Note }

# -------------------------------------------------------- 2 make an engine ----
if ($InstallExpress) {
    Write-Host ''
    Write-Host '2) install SQL Server Express 2019 (service instance path)'
    $media = Join-Path $work 'sqlmedia'
    New-Item -ItemType Directory -Path $media -Force | Out-Null
    $boot = Join-Path $work 'SQL2019-SSEI-Expr.exe'
    $dl = Measure-Block {
        Invoke-WebRequest -Uri $ExpressUrl -OutFile $boot -UseBasicParsing
        (Get-Item -LiteralPath $boot).Length
    }
    Add-Step -Name 'download Express bootstrapper' -Status 'pass' -Detail ("{0:N1} MB" -f ($dl.Value / 1MB)) -Seconds $dl.Seconds -Bytes ([long]$dl.Value)
    $report.engine.expressBootstrapperBytes = [long]$dl.Value

    $dl2 = Measure-Block {
        $p = Start-Process -FilePath $boot -ArgumentList @('/ACTION=Download', '/MEDIATYPE=Core', '/QUIET', "/MEDIAPATH=$media") -Wait -PassThru
        $p.ExitCode
    }
    Add-Step -Name 'download Express media' -Status $(if ($dl2.Value -eq 0) { 'pass' } else { 'fail' }) -Detail ("exit {0}" -f $dl2.Value) -Seconds $dl2.Seconds
    $mediaBytes = Get-DirSize -Path $media
    $report.engine.expressMediaBytes = $mediaBytes
    Write-Host ("     media on disk: {0:N1} MB" -f ($mediaBytes / 1MB))

    $setup = Get-ChildItem -LiteralPath $media -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ieq 'SETUP.EXE' } | Select-Object -First 1
    if (-not $setup) {
        $setup = Get-ChildItem -LiteralPath $media -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -imatch '^SQLEXPR.*[.]exe$' } | Select-Object -First 1
    }
    if (-not $setup) {
        $found = @(Get-ChildItem -LiteralPath $media -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) -join ', '
        throw ("Express media has no SETUP.EXE and no SQLEXPR*.exe. Files: " + $found)
    }
    Write-Host ("     installer: " + $setup.FullName + " (" + [Math]::Round($setup.Length / 1MB, 1) + " MB)")
    $before = Get-DirSize -Path 'C:\Program Files\Microsoft SQL Server'
    $install = Measure-Block {
        $installArgs = @(
            '/Q', '/ACTION=Install', '/FEATURES=SQLEngine', '/INSTANCENAME=DNEXP',
            '/SQLSYSADMINACCOUNTS=BUILTIN\Administrators', '/SECURITYMODE=SQL', '/SAPWD=Dn!Test#2026',
            '/TCPENABLED=1', '/NPENABLED=0', '/IACCEPTSQLSERVERLICENSETERMS',
            '/SUPPRESSPRIVACYSTATEMENTNOTICE', '/UPDATEENABLED=0'
        )
        $p = Start-Process -FilePath $setup.FullName -ArgumentList $installArgs -Wait -PassThru
        $p.ExitCode
    }
    $after = Get-DirSize -Path 'C:\Program Files\Microsoft SQL Server'
    $report.engine.expressInstall = [ordered]@{
        exitCode = $install.Value; seconds = [Math]::Round($install.Seconds, 1)
        programFilesBeforeBytes = $before; programFilesAfterBytes = $after
        installedBytes = ($after - $before)
    }
    Add-Step -Name 'install Express (silent)' -Status $(if ($install.Value -eq 0 -or $install.Value -eq 3010) { 'pass' } else { 'fail' }) `
        -Detail ("exit {0}; {1:N0} MB on disk; {2:N1} min" -f $install.Value, (($after - $before) / 1MB), ($install.Seconds / 60)) -Seconds $install.Seconds -Bytes ($after - $before)
} else {
    Write-Host ''
    Write-Host '2) LocalDB path (no service install)'
    if (-not $inventory.LocalDb.ToolFound) {
        Add-Step -Name 'LocalDB runtime' -Status 'fail' -Detail 'sqllocaldb.exe not found; cannot test the LocalDB path on this image'
    } elseif (@($inventory.LocalDb.Instances).Count -eq 0) {
        $t = Measure-Block {
            & $inventory.LocalDb.ToolPath create DNMEDKIT | Out-Null
            & $inventory.LocalDb.ToolPath start DNMEDKIT | Out-Null
        }
        Add-Step -Name 'create LocalDB instance DNMEDKIT' -Status 'pass' -Detail 'created and started' -Seconds $t.Seconds
    } else {
        Add-Step -Name 'LocalDB instance present' -Status 'pass' -Detail ((@($inventory.LocalDb.Instances) | ForEach-Object { $_.Name }) -join ', ')
    }
}

# ------------------------------------------------------------ 3 selection ----
Write-Host ''
Write-Host '3) engine selection (the decision MedKit makes)'
$sel = Measure-Block { Select-MedKitEngine -AppRoot $root }
$selection = $sel.Value
foreach ($c in @($selection.Candidates)) {
    Write-Host ("     candidate {0}: access={1} version={2}" -f $c.Engine.DataSource, $c.Access, $c.Version)
}
Write-Host ("     chosen: {0}" -f $selection.MessageEn)
Add-Step -Name 'engine selection' -Status $(if ($selection.Ok) { 'pass' } else { 'fail' }) -Detail $selection.MessageEn -Seconds $sel.Seconds
if (-not $selection.Ok) {
    Write-Host $selection.MessageAr
    $report.verdict = 'no usable engine: ' + $selection.MessageEn
    $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $OutRoot 'summary.json') -Encoding UTF8
    throw $selection.MessageEn
}
$chosen = $selection.Chosen
$report.engine.chosen = [ordered]@{
    kind = $chosen.Engine.Kind; dataSource = $chosen.Engine.DataSource
    version = $chosen.Version; edition = $chosen.Edition; access = $chosen.Access; login = $chosen.Login
}
$master = Connect-SqlAuto -DataSource $chosen.Engine.DataSource -Fixes (New-Object System.Collections.ArrayList) -Warnings (New-Object System.Collections.ArrayList)

# --------------------------------------------------------- 4 test database ----
Write-Host ''
Write-Host '4) build the throw-away database with two Arabic tables'
$dbName = 'BConnectGenTest'
$sqlDrop = "IF DB_ID(N'$dbName') IS NOT NULL BEGIN ALTER DATABASE [$dbName] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$dbName]; END"
[void](Invoke-SqlNonQuery -Provider $master -Query $sqlDrop -Timeout 300)

$ddl = @"
CREATE DATABASE [$dbName];
"@
[void](Invoke-SqlNonQuery -Provider $master -Query $ddl -Timeout 300)
$db = New-SqlProvider -DataSource $chosen.Engine.DataSource -Database $dbName -WindowsAuth

$ddl2 = @"
CREATE TABLE [dbo].[الأصناف] (
    [كود] int NOT NULL PRIMARY KEY,
    [الاسم] nvarchar(120) NOT NULL,
    [الاسم_مقلوب] varchar(120) NULL,
    [السعر] decimal(18,2) NOT NULL,
    [الباركود] varchar(30) NULL
);
CREATE TABLE [dbo].[الفواتير] (
    [رقم] int NOT NULL PRIMARY KEY,
    [التاريخ] datetime NOT NULL,
    [الإجمالي] money NOT NULL,
    [ملاحظات] nvarchar(200) NULL,
    [اسم_الصيدلي] nvarchar(60) NULL
);
"@
[void](Invoke-SqlNonQuery -Provider $db -Query $ddl2 -Timeout 120)

$words = @('باراسيتامول', 'أموكسيسيلين', 'فولتارين', 'كونجستال', 'أوميبرازول', 'ميتفورمين', 'إنسولين', 'فيتامين سي', 'شراب كحة', 'مرهم جروح', 'قطرة عين', 'أقراص ضغط', 'لبوس أطفال', 'محلول ملح', 'شاش طبي')
$cp1256 = [System.Text.Encoding]::GetEncoding(1256)
$latin1 = [System.Text.Encoding]::GetEncoding(28591)

function New-ReversedVarcharHex {
    param([string]$Text)
    $b = $cp1256.GetBytes($Text)
    [array]::Reverse($b)
    return '0x' + (($b | ForEach-Object { $_.ToString('X2') }) -join '')
}

$build = Measure-Block {
    $batch = New-Object System.Text.StringBuilder
    $n = 0
    for ($i = 1; $i -le $ItemRows; $i++) {
        $w = $words[($i - 1) % $words.Count]
        $name = "$w $i مجم"
        $hex = New-ReversedVarcharHex -Text $name
        $price = [Math]::Round(5 + ($i % 97) * 1.25, 2)
        $barcode = ('6221{0:D8}' -f $i)
        [void]$batch.AppendLine("INSERT INTO [dbo].[الأصناف] ([كود],[الاسم],[الاسم_مقلوب],[السعر],[الباركود]) VALUES ($i, N'$name', CAST($hex AS varchar(120)), $price, '$barcode');")
        $n++
        if ($n % 50 -eq 0) {
            [void](Invoke-SqlNonQuery -Provider $db -Query $batch.ToString() -Timeout 300)
            [void]$batch.Clear()
        }
    }
    if ($batch.Length -gt 0) { [void](Invoke-SqlNonQuery -Provider $db -Query $batch.ToString() -Timeout 300); [void]$batch.Clear() }

    $n = 0
    $base = Get-Date '2026-12-01 09:00:00'
    for ($i = 1; $i -le $InvoiceRows; $i++) {
        $when = $base.AddMinutes(37 * $i).ToString('yyyy-MM-dd HH:mm:ss')
        $total = [Math]::Round(50 + ($i * 7.35), 2)
        $note = "فاتورة نقدية رقم $i - خصم 5%"
        [void]$batch.AppendLine("INSERT INTO [dbo].[الفواتير] ([رقم],[التاريخ],[الإجمالي],[ملاحظات],[اسم_الصيدلي]) VALUES ($i, '$when', $total, N'$note', N'محمد حمدي');")
        $n++
        if ($n % 50 -eq 0) {
            [void](Invoke-SqlNonQuery -Provider $db -Query $batch.ToString() -Timeout 300)
            [void]$batch.Clear()
        }
    }
    if ($batch.Length -gt 0) { [void](Invoke-SqlNonQuery -Provider $db -Query $batch.ToString() -Timeout 300); [void]$batch.Clear() }
}
Add-Step -Name 'create 2 Arabic tables and fill them' -Status 'pass' -Detail ("{0} items + {1} invoices" -f $ItemRows, $InvoiceRows) -Seconds $build.Seconds

# ------------------------------------------------------------- 5 backup ------
Write-Host ''
Write-Host '5) back the database up to a .Gen file (what B-Connect leaves behind)'
$bakPath = Join-Path $work 'genius_db_test.bak'
$genPath = Join-Path $work 'genius_db_202612200000.Gen'
$backup = Measure-Block {
    $q = "BACKUP DATABASE [$dbName] TO DISK = N'$bakPath' WITH INIT, CHECKSUM, STATS = 25"
    [void](Invoke-SqlNonQuery -Provider $master -Query $q -Timeout 900)
    Copy-Item -LiteralPath $bakPath -Destination $genPath -Force
    (Get-Item -LiteralPath $genPath).Length
}
Add-Step -Name 'BACKUP DATABASE -> .Gen' -Status 'pass' -Detail ("{0:N1} MB" -f ($backup.Value / 1MB)) -Seconds $backup.Seconds -Bytes ([long]$backup.Value)
$report.backup = [ordered]@{
    path = $genPath; bytes = [long]$backup.Value; seconds = [Math]::Round($backup.Seconds, 2)
    sha256 = (Get-FileSha256 -Path $genPath)
}

# ------------------------------------------------------- 6 run the Med Kit ---
Write-Host ''
Write-Host '6) run MedKit.ps1 on the .Gen (restore + export + manifest)'
$runOut = Join-Path $OutRoot 'medkit-out'
if (Test-Path $runOut) { Remove-Item -LiteralPath $runOut -Recurse -Force }
$shaBefore = (Get-FileSha256 -Path $genPath)
$run = Measure-Block {
    $p = Start-Process -FilePath 'powershell.exe' `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'MedKit.ps1'),
                        '-InputPath', $genPath, '-OutDir', $runOut, '-NoGui', '-Force') `
        -Wait -PassThru -NoNewWindow
    $p.ExitCode
}
$shaAfter = (Get-FileSha256 -Path $genPath)
Add-Step -Name 'MedKit end-to-end run' -Status $(if ($run.Value -eq 0) { 'pass' } else { 'fail' }) -Detail ("exit {0}; {1:N1} s" -f $run.Value, $run.Seconds) -Seconds $run.Seconds
$report.run = [ordered]@{
    exitCode = $run.Value; seconds = [Math]::Round($run.Seconds, 2)
    sourceUnchanged = ($shaBefore -eq $shaAfter)
}
# phase timings straight out of the log the tool wrote
$phase = [ordered]@{ restoreSeconds = $null; gateSeconds = $null; exportSeconds = $null }
if (Test-Path (Join-Path $runOut 'medkit.log')) {
    $logLines = @(Get-Content -LiteralPath (Join-Path $runOut 'medkit.log') -Encoding UTF8)
    $stampOf = {
        param($pattern)
        $l = $logLines | Where-Object { $_ -match $pattern } | Select-Object -First 1
        if (-not $l) { return $null }
        $t = ($l -split ' ')[0]
        try { return [datetime]::ParseExact($t, 'HH:mm:ss', $null) } catch { return $null }
    }
    $tConn = & $stampOf 'Connected:'
    $tGate = & $stampOf 'Running the import gate'
    $tFound = & $stampOf 'Found [0-9]+ tables'
    $tDone = & $stampOf 'DONE:'
    if ($tConn -and $tGate) { $phase.restoreSeconds = [Math]::Round(($tGate - $tConn).TotalSeconds, 1) }
    if ($tGate -and $tFound) { $phase.gateSeconds = [Math]::Round(($tFound - $tGate).TotalSeconds, 1) }
    if ($tFound -and $tDone) { $phase.exportSeconds = [Math]::Round(($tDone - $tFound).TotalSeconds, 1) }
    $report.run.phases = $phase
    Write-Host ("     phases: restore {0}s, gate {1}s, export {2}s" -f $phase.restoreSeconds, $phase.gateSeconds, $phase.exportSeconds)
}
if (Test-Path (Join-Path $runOut 'medkit.log')) {
    Write-Host '  --- medkit.log (last 40 lines) ---'
    Get-Content -LiteralPath (Join-Path $runOut 'medkit.log') -Tail 40 | ForEach-Object { Write-Host "     $_" }
}

# ------------------------------------------------------------ 7 validate -----
Write-Host ''
Write-Host '7) check what came out'
$manifestPath = Join-Path $runOut 'manifest.json'
$csvs = @()
if (Test-Path -LiteralPath $runOut) {
    $csvs = @(Get-ChildItem -LiteralPath $runOut -Recurse -File -Filter '*.csv')
}
$outputBytes = Get-DirSize -Path $runOut
$checks = [ordered]@{}

if (Test-Path -LiteralPath $manifestPath) {
    $raw = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)
    $mj = $raw | ConvertFrom-Json
    $checks.manifestExists = $true
    $checks.manifestTables = [int]$mj.counts.tables
    $checks.manifestRows = [int]$mj.counts.rows
    $checks.manifestEngine = [string]$mj.database.instance
    $checks.manifestTableNames = @($mj.tables | ForEach-Object { $_.Table })
    $checks.manifestPerTable = @($mj.tables | ForEach-Object { [pscustomobject]@{ table = $_.Table; rows = $_.Rows; columns = $_.Columns } })
    $checks.manifestHasColumns = [bool](@($mj.tables | Where-Object { $_.Columns -gt 0 }).Count -eq @($mj.tables).Count)
    Write-Host ("     manifest: {0} tables, {1} rows, engine {2}" -f $mj.counts.tables, $mj.counts.rows, $mj.database.instance)
    foreach ($t in @($mj.tables)) { Write-Host ("       {0}: {1} rows, {2} columns" -f $t.Table, $t.Rows, $t.Columns) }
} else {
    $checks.manifestExists = $false
    Write-Host '     manifest.json MISSING'
}

# first bytes of the biggest CSV: BOM or not
$biggest = $csvs | Sort-Object Length -Descending | Select-Object -First 1
if ($biggest) {
    $bytes = [System.IO.File]::ReadAllBytes($biggest.FullName)
    $head = @($bytes[0..([Math]::Min(5, $bytes.Length - 1))] | ForEach-Object { $_.ToString('X2') }) -join ' '
    $checks.csvCount = $csvs.Count
    $checks.csvBiggest = $biggest.Name
    $checks.csvBiggestBytes = $biggest.Length
    $checks.csvFirstBytes = $head
    $checks.csvHasUtf8Bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    Write-Host ("     biggest CSV: {0} ({1:N0} bytes) first bytes: {2}" -f $biggest.Name, $biggest.Length, $head)
    Write-Host ("     UTF-8 BOM present: {0}" -f $checks.csvHasUtf8Bom)

    $text = [System.IO.File]::ReadAllText($biggest.FullName, [System.Text.Encoding]::UTF8)
    $checks.csvHasArabic = ($text -match '[\u0600-\u06FF]')
    $probe = 'باراسيتامول'
    $checks.csvRoundTripArabic = $text.Contains($probe)
    Write-Host ("     Arabic letters in the CSV: {0}; '{1}' found: {2}" -f $checks.csvHasArabic, $probe, $checks.csvRoundTripArabic)

    # the reversed single-byte column should have been decoded, not left as mojibake
    $checks.csvMojibakeLeft = ($text -match '[\u00C0-\u00FF]{4,}')
    Write-Host ("     leftover mojibake-looking runs: {0}" -f $checks.csvMojibakeLeft)
}

# was the temp database cleaned up?
$left = Invoke-SqlReader -Provider $master -Query "SELECT name FROM sys.databases WHERE name LIKE 'MedKit[_]%'"
$checks.leftoverDatabases = @($left.Rows | ForEach-Object { [string]$_[0] })
Write-Host ("     leftover MedKit databases: {0}" -f $(if ($checks.leftoverDatabases.Count) { $checks.leftoverDatabases -join ', ' } else { 'none' }))

$checks.outputBytes = $outputBytes
$checks.sourceUnchanged = ($shaBefore -eq $shaAfter)
$report.output = [pscustomobject]$checks

$outputOk = $checks.manifestExists -and $checks.manifestTables -eq 2 -and $checks.manifestRows -eq ($ItemRows + $InvoiceRows) -and $checks.csvHasUtf8Bom -and $checks.csvRoundTripArabic -and $checks.sourceUnchanged
Add-Step -Name 'output validation' -Status $(if ($outputOk) { 'pass' } else { 'fail' }) -Detail ("tables={0} rows={1} bom={2} arabic={3} sourceUnchanged={4}" -f $checks.manifestTables, $checks.manifestRows, $checks.csvHasUtf8Bom, $checks.csvRoundTripArabic, $checks.sourceUnchanged) -Bytes $outputBytes

# ------------------------------------------------------------ 8 negatives ----
Write-Host ''
Write-Host '8) broken inputs: what the user reads'
function Invoke-MedKitCase {
    param([string]$Name, [string]$Path, [string]$Expect)
    $out = Join-Path $OutRoot ("case-" + ($Name -replace '[^a-zA-Z0-9]', '-'))
    if (Test-Path $out) { Remove-Item -LiteralPath $out -Recurse -Force }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath 'powershell.exe' `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'MedKit.ps1'),
                        '-InputPath', $Path, '-OutDir', $out, '-NoGui', '-Force') `
        -Wait -PassThru -NoNewWindow
    $sw.Stop()
    $msg = ''
    $log = Join-Path $out 'medkit.log'
    if (Test-Path $log) {
        $msg = (Get-Content -LiteralPath $log -Encoding UTF8 | Where-Object { $_ -match 'STOPPED|ERROR' } | Select-Object -First 1)
    }
    $arabic = ($msg -match '[\u0600-\u06FF]')
    $rec = [pscustomobject]@{
        name = $Name; exitCode = $p.ExitCode; seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
        message = $msg; arabic = $arabic; expected = $Expect
        ok = ($p.ExitCode -ne 0 -and $arabic)
    }
    [void]$report.negative.Add($rec)
    Add-Step -Name ("negative: " + $Name) -Status $(if ($rec.ok) { 'pass' } else { 'fail' }) -Detail ("exit {0}; {1}" -f $p.ExitCode, $(if ($msg) { $msg.Trim() } else { 'no message' }))
    return $rec
}

# a) not a backup at all
$junk = Join-Path $work 'notabackup.Gen'
[System.IO.File]::WriteAllText($junk, ('This is a text file pretending to be a backup. ' * 200), (New-Object System.Text.UTF8Encoding($false)))
[void](Invoke-MedKitCase -Name 'not a backup' -Path $junk -Expect 'Arabic message naming the file as not a backup')

# b) a real backup cut in half
$trunc = Join-Path $work 'truncated.Gen'
$src = [System.IO.File]::OpenRead($genPath)
$dst = [System.IO.File]::Create($trunc)
try {
    $buf = New-Object byte[] (2MB)
    $read = $src.Read($buf, 0, $buf.Length)
    $dst.Write($buf, 0, $read)
} finally { $src.Dispose(); $dst.Dispose() }
[void](Invoke-MedKitCase -Name 'truncated backup' -Path $trunc -Expect 'Arabic message naming the restore error')

# c) an encrypted backup whose certificate is gone (closest thing to a locked backup)
$encPath = Join-Path $work 'encrypted.Gen'
try {
    $q = @"
IF NOT EXISTS (SELECT 1 FROM sys.symmetric_keys WHERE name = '##MS_DatabaseMasterKey##')
    CREATE MASTER KEY ENCRYPTION BY PASSWORD = 'MedKit!Test#2026';
IF NOT EXISTS (SELECT 1 FROM sys.certificates WHERE name = 'MedKitTestCert')
    CREATE CERTIFICATE MedKitTestCert WITH SUBJECT = 'MedKit test';
BACKUP DATABASE [$dbName] TO DISK = N'$encPath' WITH INIT, ENCRYPTION (ALGORITHM = AES_256, SERVER CERTIFICATE = MedKitTestCert);
"@
    [void](Invoke-SqlNonQuery -Provider $master -Query $q -Timeout 900)
    [void](Invoke-SqlNonQuery -Provider $master -Query "DROP CERTIFICATE MedKitTestCert" -Timeout 120)
    [void](Invoke-MedKitCase -Name 'encrypted backup without its certificate' -Path $encPath -Expect 'Arabic message naming the encryption problem')
} catch {
    Add-Step -Name 'negative: encrypted backup' -Status 'skip' -Detail $_.Exception.Message
}

# the failed runs above must not leave a temporary database behind either
$left2 = Invoke-SqlReader -Provider $master -Query "SELECT name FROM sys.databases WHERE name LIKE 'MedKit[_]%'"
$leftNames = @($left2.Rows | ForEach-Object { [string]$_[0] })
Add-Step -Name 'no temporary database left after the failed runs' -Status $(if ($leftNames.Count -eq 0) { 'pass' } else { 'fail' }) -Detail $(if ($leftNames.Count) { $leftNames -join ', ' } else { 'none' })

# --------------------------------------------------- 9 no-engine message -----
Write-Host ''
Write-Host '9) the sentence for a machine with no SQL Server at all'
$empty = Select-MedKitEngine -Inventory @() -AppRoot $root
$noEngineOk = ($empty.MessageAr -match '[\u0600-\u06FF]') -and ($empty.MessageAr -match 'SQL Server')
$report.engine.noEngineMessage = $empty.MessageAr
Add-Step -Name 'no-engine Arabic message' -Status $(if ($noEngineOk) { 'pass' } else { 'fail' }) -Detail (($empty.MessageAr -split "`n")[0])

# ---------------------------------------------------------- 10 selection -----
Write-Host ''
Write-Host '10) wrong-instance message'
$wrong = Select-MedKitEngine -Prefer 'NOSUCHINSTANCE' -AppRoot $root
$wrongOk = ($wrong.MessageAr -match '[\u0600-\u06FF]') -and (-not $wrong.Ok)
Add-Step -Name 'requested instance not present' -Status $(if ($wrongOk) { 'pass' } else { 'fail' }) -Detail (($wrong.MessageAr -split "`n")[0])

# ------------------------------------------------------------- cleanup -------
Write-Host ''
Write-Host '11) cleanup'
try {
    [void](Invoke-SqlNonQuery -Provider $master -Query $sqlDrop -Timeout 300)
    Add-Step -Name 'drop the test database' -Status 'pass' -Detail $dbName
} catch {
    Add-Step -Name 'drop the test database' -Status 'fail' -Detail $_.Exception.Message
}

# ------------------------------------------------------------- summary -------
$failed = @($report.steps | Where-Object { $_.status -eq 'fail' })
$report.finishedAt = (Get-Date).ToString('s')
$report.verdict = $(if ($failed.Count -eq 0) { 'PASS' } else { 'FAIL: ' + (($failed | ForEach-Object { $_.name }) -join ', ') })
$summaryPath = Join-Path $OutRoot 'summary.json'
$report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $summaryPath -Encoding UTF8

Write-Host ''
Write-Host '================ SUMMARY ================'
Write-Host ("engine      : {0} ({1})" -f $report.engine.chosen.dataSource, $report.engine.chosen.kind)
Write-Host ("engine ver  : {0} | access {1}" -f $report.engine.chosen.version, $report.engine.chosen.access)
Write-Host ("sqlcmd      : found={0}" -f $report.engine.sqlcmd.found)
Write-Host ("backup      : {0:N1} MB, backup+copy {1:N1}s" -f ($report.backup.bytes / 1MB), $report.backup.seconds)
Write-Host ("medkit run  : exit {0}, {1:N1}s total" -f $report.run.exitCode, $report.run.seconds)
Write-Host ("output      : {0} tables, {1} rows, {2:N1} MB, {3} CSV files" -f $report.output.manifestTables, $report.output.manifestRows, ($report.output.outputBytes / 1MB), $report.output.csvCount)
Write-Host ("csv bytes   : {0} (BOM={1})" -f $report.output.csvFirstBytes, $report.output.csvHasUtf8Bom)
Write-Host ("verdict     : {0}" -f $report.verdict)
Write-Host "summary.json: $summaryPath"
Write-Host '========================================='
if ($failed.Count -gt 0) { exit 1 }
exit 0
