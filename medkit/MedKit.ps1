#requires -Version 5.1
<#
  Digital Nerve Med Kit - stage 1
  One button: pick a B-Connect backup, get organised data out.

  Modes
    (default)      full run: read the backup, restore it into SQL Server, export every table
    -Simulate      run the whole pipeline on a fixture instead of a real SQL Server (used by tests)
    -SelfTest      run the built-in assertions, no files needed
    -DnDiag        Digital Nerve diagnostics: owner account, device id, version-number check
    -FilesOnly     take a complete backup of the pharmacy's B-Connect files, no database work
    -ScanDevice    read-only scan: what this machine has, what it is missing, one verdict line
#>
[CmdletBinding()]
param(
    [string]$InputPath,
    [string]$OutDir,
    [string]$Fixture,
    [string]$SqlInstance,
    [string]$SqlUser,
    [string]$SqlPassword,
    [string]$DnRoot = 'C:\ProgramData\DigitalNerve',
    [string]$InstalledVersion,
    [string]$CandidateVersion,
    [switch]$Simulate,
    [switch]$SelfTest,
    [switch]$DnDiag,
    [switch]$FilesOnly,
    [switch]$ScanDevice,
    [switch]$NoGui,
    [switch]$KeepDatabase,
    [string[]]$SkipTable = @(),
    [int]$SkipTablesOverRows = 0,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$script:Here = $PSScriptRoot
if (-not $script:Here) { $script:Here = Split-Path -Parent $MyInvocation.MyCommand.Path }
. (Join-Path $script:Here 'MedKit.Core.ps1')
. (Join-Path $script:Here 'MedKit.Sql.ps1')
. (Join-Path $script:Here 'MedKit.Dn.ps1')
. (Join-Path $script:Here 'MedKit.Report.ps1')
. (Join-Path $script:Here 'MedKit.Gate.ps1')
. (Join-Path $script:Here 'MedKit.Env.ps1')
. (Join-Path $script:Here 'MedKit.Engine.ps1')

$script:IsWin = $true
if ($PSVersionTable.PSVersion.Major -ge 6) { $script:IsWin = $IsWindows }
$script:LogPath = $null

$script:ConsoleLatinOnly = $false

function Set-ConsoleEncoding {
    <#
      cmd starts in an OEM code page, so Arabic written by a UTF-8 script comes
      out as garbage. Ask for UTF-8 first; if the console still is not UTF-8,
      switch the console to English-only lines instead of printing mojibake.
    #>
    if (-not $script:IsWin) { return }
    try {
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        [Console]::OutputEncoding = $utf8
        [Console]::InputEncoding = $utf8
    } catch { }
    try {
        $script:ConsoleLatinOnly = ([Console]::OutputEncoding.CodePage -ne 65001)
    } catch { $script:ConsoleLatinOnly = $true }
}

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO', [string]$En)
    $stamp = Get-Date -Format 'HH:mm:ss'
    $line = '{0} [{1}] {2}' -f $stamp, $Level, $Message
    $consoleLine = $line
    if ($script:ConsoleLatinOnly) {
        if ($En) { $consoleLine = '{0} [{1}] {2}' -f $stamp, $Level, $En }
        else { $consoleLine = '{0} [{1}] (Arabic line: see the log file or the window)' -f $stamp, $Level }
    }
    Write-Host $consoleLine
    if ($script:LogPath) {
        try { Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 } catch { }
    }
}

Set-ConsoleEncoding

function Test-IsAdmin {
    if (-not $script:IsWin) { return $false }
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $p = New-Object System.Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-FreeSpaceMB {
    param([string]$Path)
    try {
        $root = [System.IO.Path]::GetPathRoot((Resolve-Path $Path).Path)
        $d = New-Object System.IO.DriveInfo $root
        return [Math]::Round($d.AvailableFreeSpace / 1MB)
    } catch { return -1 }
}

function Show-InputDialog {
    param([string]$Title = 'الميديكال كيت - اختار ملف النسخة الاحتياطية')
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = $Title
        $dlg.Filter = 'نسخ بي-كونكت (*.Gen;*.bak)|*.Gen;*.gen;*.bak;*.dat|كل الملفات (*.*)|*.*'
        $dlg.CheckFileExists = $true
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $dlg.FileName }
        return $null
    } catch { return $null }
}

function Find-BackupFiles {
    param([int]$Max = 10)
    $roots = New-Object System.Collections.ArrayList
    foreach ($p in @('C:\BConnect', 'D:\BConnect', 'E:\BConnect', 'C:\Program Files\BConnect', 'C:\Program Files (x86)\BConnect', 'D:\Mody\Digital N\mody\Backup', 'D:\Mody\Digital N\mody', 'D:\Mody')) {
        if (Test-Path $p) { [void]$roots.Add($p) }
    }
    if ($env:ProgramData) { $q = Join-Path $env:ProgramData 'BConnect'; if (Test-Path $q) { [void]$roots.Add($q) } }
    if ($env:LOCALAPPDATA) { $q = Join-Path $env:LOCALAPPDATA 'BConnect'; if (Test-Path $q) { [void]$roots.Add($q) } }
    $files = New-Object System.Collections.ArrayList
    foreach ($r in $roots) {
        try {
            Get-ChildItem -LiteralPath $r -Recurse -Include *.Gen, *.gen, *.bak -ErrorAction SilentlyContinue -File |
                Sort-Object -Property LastWriteTime -Descending |
                Select-Object -First $Max |
                ForEach-Object { [void]$files.Add($_) }
        } catch { }
    }
    return @($files | Sort-Object -Property LastWriteTime -Descending | Select-Object -First $Max)
}

function Expand-InputIfZip {
    param([string]$Path, [string]$WorkDir, [System.Collections.ArrayList]$Fixes)
    $target = Join-Path $WorkDir 'unpacked'
    if (-not (Test-Path $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null }
    Expand-Archive -LiteralPath $Path -DestinationPath $target -Force
    $cand = Get-ChildItem -LiteralPath $target -Recurse -File -Include *.Gen, *.gen, *.bak -ErrorAction SilentlyContinue |
        Sort-Object -Property Length -Descending | Select-Object -First 1
    if (-not $cand) { throw "The archive does not contain a .Gen/.bak backup file." }
    [void]$Fixes.Add("The chosen file was an archive; unpacked it and used $($cand.Name).")
    return $cand.FullName
}

function Get-BConnectRoots {
    $roots = New-Object System.Collections.ArrayList
    foreach ($p in @('C:\BConnect', 'D:\BConnect', 'E:\BConnect', 'C:\Program Files\BConnect', 'C:\Program Files (x86)\BConnect')) {
        if (Test-Path $p) { [void]$roots.Add($p) }
    }
    if ($env:ProgramData) { $q = Join-Path $env:ProgramData 'BConnect'; if (Test-Path $q) { [void]$roots.Add($q) } }
    if ($env:LOCALAPPDATA) { $q = Join-Path $env:LOCALAPPDATA 'BConnect'; if (Test-Path $q) { [void]$roots.Add($q) } }
    if ($script:IsWin) {
        foreach ($k in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
            try {
                Get-ItemProperty $k -ErrorAction SilentlyContinue |
                    Where-Object { $_.DisplayName -match '(?i)(b-?connect|eplus|e-plus)' -and $_.InstallLocation } |
                    ForEach-Object { if (Test-Path $_.InstallLocation) { [void]$roots.Add($_.InstallLocation) } }
            } catch { }
        }
    }
    return @($roots | Select-Object -Unique)
}

function Backup-CustomerFiles {
    param([string]$OutRoot, [System.Collections.ArrayList]$Fixes, [System.Collections.ArrayList]$Warnings)
    $folder = Join-Path $OutRoot '10-نسخة-ملفات-العميل'
    if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $roots = Get-BConnectRoots
    if ($roots.Count -eq 0) {
        [void]$Warnings.Add('No B-Connect program folder was found on this machine, so only the database backup was kept.')
        return $null
    }
    $index = New-Object System.Collections.ArrayList
    foreach ($r in $roots) {
        try {
            Get-ChildItem -LiteralPath $r -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
                $sha = ''
                if ($_.Length -lt 200MB) { try { $sha = Get-FileSha256 -Path $_.FullName } catch { } }
                [void]$index.Add([pscustomobject]@{ path = $_.FullName; size = $_.Length; modified = $_.LastWriteTime.ToString('s'); sha256 = $sha })
            }
        } catch { }
    }
    $zip = Join-Path $folder ("bconnect-files-{0}.zip" -f (Get-Date -Format 'yyyyMMdd-HHmm'))
    try {
        Compress-Archive -Path $roots -DestinationPath $zip -CompressionLevel Optimal -Force
        [void]$Fixes.Add("Took a complete copy of the pharmacy's B-Connect files: $zip")
    } catch {
        [void]$Warnings.Add("Could not compress the B-Connect folders: $($_.Exception.Message). The file list is still saved.")
    }
    $rows = New-Object System.Collections.ArrayList
    foreach ($it in $index) { [void]$rows.Add(@($it.path, $it.size, $it.modified, $it.sha256)) }
    Write-CsvFile -Path (Join-Path $folder 'files-index.csv') -Columns @('path', 'size', 'modified', 'sha256') -Rows @($rows)
    return $zip
}

function Get-DomainSummary {
    param([object[]]$TableIndex)
    $agg = @{}
    foreach ($t in $TableIndex) {
        if (-not $agg.ContainsKey($t.Folder)) { $agg[$t.Folder] = [pscustomobject]@{ Folder = $t.Folder; Tables = 0; Rows = 0 } }
        $agg[$t.Folder].Tables = $agg[$t.Folder].Tables + 1
        $agg[$t.Folder].Rows = $agg[$t.Folder].Rows + [int]$t.Rows
    }
    return @($agg.Values | Sort-Object -Property Folder)
}

function Invoke-MedKit {
    param(
        [string]$InputPath, [string]$OutDir, [string]$Fixture,
        [string]$SqlInstance, [string]$SqlUser, [string]$SqlPassword,
        [switch]$Simulate, [switch]$FilesOnly, [switch]$NoGui, [switch]$KeepDatabase,
        [string[]]$SkipTable = @(), [int]$SkipTablesOverRows = 0,
        [switch]$Force
    )

    $ctx = [pscustomobject]@{
        StartedAt = (Get-Date); Mode = 'real'
        InputPath = ''; InputSize = 0; InputSha = ''; InputKind = ''; InputNote = ''
        Instance = ''; DatabaseName = ''; EngineVersion = ''; AuthMode = ''
        Tables = @(); TotalRows = 0; OutputFiles = 0
        DomainSummary = @(); TableIndex = @()
        Fixes = (New-Object System.Collections.ArrayList)
        Warnings = (New-Object System.Collections.ArrayList)
        ArabicStrategy = 'as-is'; ArabicColumns = @()
        OutRoot = ''
        GateResults = @(); GateVerdict = ''; Gate = $null; ImportWritten = $false; ImportNote = ''
        EngineKind = ''; EngineAccess = ''; SqlcmdFound = $false; SqlcmdPath = ''; EngineInventory = @()
        SkippedTables = @()
        TableRowCounts = @{}
    }

    if ($Simulate) { $ctx.Mode = 'simulate' }
    elseif ($FilesOnly) { $ctx.Mode = 'files-only' }

    if (-not $OutDir) {
        $desktop = [Environment]::GetFolderPath('Desktop')
        if (-not $desktop -or -not (Test-Path $desktop)) { $desktop = (Get-Location).Path }
        $OutDir = Join-Path $desktop ("MedKit-{0}" -f (Get-Date -Format 'yyyyMMdd-HHmm'))
    }
    if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
    $ctx.OutRoot = $OutDir
    $script:LogPath = Join-Path $OutDir 'medkit.log'
    Write-Log "Med Kit $script:MedKitVersion started in mode $($ctx.Mode)"
    Write-Log "Output folder: $OutDir"

    # ---- 0. pre-flight: which SQL engine will do the work -------------------
    # Mody's rule: say "no SQL Server / no sqlcmd" before touching the file, not
    # after half of it has been unpacked. The answer is decided once here and
    # reused when the database step starts.
    $engineSelection = $null
    if (-not $Simulate -and -not $FilesOnly) {
        $engineSelection = Select-MedKitEngine -Prefer $SqlInstance -User $SqlUser -Password $SqlPassword -AppRoot $script:Here
        $pf = Format-EnginePreflight -Selection $engineSelection
        foreach ($line in $pf.Lines) { Write-Log $line }
        $ctx.EngineInventory = @($engineSelection.Inventory)
        $ctx.SqlcmdFound = [bool]($engineSelection.Sqlcmd -and $engineSelection.Sqlcmd.Found)
        $ctx.SqlcmdPath = [string]$(if ($engineSelection.Sqlcmd) { $engineSelection.Sqlcmd.Path } else { '' })
        if (-not $ctx.SqlcmdFound) {
            [void]$ctx.Warnings.Add('sqlcmd مش موجود على الجهاز. التصدير مش محتاجه، بس أي إصلاح يدوي بيه هيتأجل لحد ما SQL Server Client Tools يتسطب.')
        }
        if (-not $engineSelection.Ok) {
            throw $engineSelection.MessageAr
        }
        Write-Log "Engine pre-flight: $($engineSelection.MessageEn)"
    }

    $provider = $null
    $work = Join-Path ([System.IO.Path]::GetTempPath()) ("medkit-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $work -Force | Out-Null

    try {
        # ---- 1. input -----------------------------------------------------
        if ($Simulate) {
            if (-not $Fixture) { throw 'Simulation needs -Fixture.' }
            $InputPath = $Fixture
        }
        if (-not $FilesOnly) {
            if (-not $InputPath) {
                if (-not $NoGui -and $script:IsWin) { $InputPath = Show-InputDialog }
                if (-not $InputPath) {
                    $found = Find-BackupFiles -Max 1
                    if ($found.Count -gt 0) {
                        $InputPath = $found[0].FullName
                        Write-Log "No file chosen; using the newest backup found on this machine: $InputPath"
                        [void]$ctx.Fixes.Add("Found the newest B-Connect backup by itself: $InputPath")
                    } else { throw 'No backup file was chosen and none was found on this machine.' }
                }
            }
            if (-not (Test-Path $InputPath)) { throw "Input file not found: $InputPath" }

            $ctx.InputPath = (Resolve-Path $InputPath).Path
            $ctx.InputSize = (Get-Item $ctx.InputPath).Length
            Write-Log "Reading $($ctx.InputPath) ($([Math]::Round($ctx.InputSize / 1MB, 1)) MB)"
            $ctx.InputSha = Get-FileSha256 -Path $ctx.InputPath

            $sniff = Test-SqlBackupFile -Path $ctx.InputPath
            $ctx.InputKind = if ($sniff.IsZip) { 'zip' } elseif ($sniff.IsSqlBackup) { 'sqlbackup' } else { 'unknown' }
            $ctx.InputNote = $sniff.Reason
            if ($sniff.IsZip) { $ctx.InputPath = Expand-InputIfZip -Path $ctx.InputPath -WorkDir $work -Fixes $ctx.Fixes }
            if (-not $sniff.IsSqlBackup -and -not $sniff.IsZip -and -not $Simulate) {
                if ($sniff.TapeOffset -lt 0 -and -not $Force) {
                    $fname = [System.IO.Path]::GetFileName($ctx.InputPath)
                    throw (New-MedKitStop `
                        -Ar ("الملف '$fname' مش نسخة SQL Server — أول بايتاته مش بصمة نسخة SQL (TAPE)، ومفيش أي باك أب جوّاه. الملف ما اتفتحش ولا اتعدل. لو الملف مضغوط، اختار ملف الـzip نفسه وهنفكه لوحدنا. ولو انت متأكد إنه نسخة صحيحة، شغّل بـ-Force وهنحاول على مسؤوليتك.") `
                        -En "The file does not look like a SQL Server backup (no MTF/TAPE header). Use -Force to try anyway." `
                        -Detail $sniff.Reason)
                }
                [void]$ctx.Warnings.Add("The file does not look like a SQL Server backup ($($sniff.Reason)). Trying anyway.")
            }
            if ($Simulate) { $ctx.InputKind = 'fixture'; $ctx.InputNote = 'simulation fixture (no SQL Server used)' }
        } else {
            $ctx.InputNote = 'files-only run: no backup file needed'
        }

        # ---- 2. the pharmacy's own files ----------------------------------
        if (-not $Simulate) { [void](Backup-CustomerFiles -OutRoot $OutDir -Fixes $ctx.Fixes -Warnings $ctx.Warnings) }

        if ($FilesOnly) {
            Write-Log 'Files-only mode: no database work requested.'
            $ctx.Tables = @()
            $ctx.TotalRows = 0
        } else {
            # ---- 3. database ----------------------------------------------
            if ($Simulate) {
                $provider = New-SimProvider -FixturePath $InputPath
                $ctx.Instance = 'simulation'
                $ctx.EngineVersion = 'fixture'
                $ctx.AuthMode = 'none'
                $ctx.DatabaseName = 'sim'
            } else {
                if (-not $script:IsWin) { throw 'The real extraction path runs on Windows only.' }
                # The engine was chosen in the pre-flight (step 0). Nothing here
                # guesses an instance name: it is the one the machine reported.
                $chosen = $engineSelection.Chosen
                if (-not $chosen) { throw $engineSelection.MessageAr }
                Write-Log "SQL Server: $($chosen.Engine.DataSource) ($($chosen.Version)) · access $($chosen.Access)"
                foreach ($n in $engineSelection.Preflight) { Write-Log $n }
                $provider = Connect-SqlAuto -DataSource $chosen.Engine.DataSource -User $SqlUser -Password $SqlPassword -Fixes $ctx.Fixes -Warnings $ctx.Warnings
                $ctx.Instance = $chosen.Engine.DataSource
                $ctx.EngineKind = $chosen.Engine.Kind
                $ctx.EngineAccess = $chosen.Access
                $ctx.AuthMode = if ($provider.WindowsAuth) { 'Windows' } else { "SQL login $($provider.User)" }
                try {
                    $v = [string](Get-SqlScalar -Provider $provider -Query 'SELECT @@VERSION')
                    $ctx.EngineVersion = ($v -split "`n")[0].Trim()
                } catch { $ctx.EngineVersion = 'unknown' }
                Write-Log "Connected: $($ctx.EngineVersion)"

                $dbName = 'MedKit_' + (Get-Date -Format 'yyyyMMdd_HHmmss')
                $staging = Join-Path $env:ProgramData 'DigitalNerveMedKit\staging'
                $ctx.DatabaseName = Restore-BackupToDatabase -Provider $provider -BackupPath $ctx.InputPath -DatabaseName $dbName -StagingDir $staging -Fixes $ctx.Fixes -Warnings $ctx.Warnings
                $provider = New-SqlProvider -DataSource $chosen.Engine.DataSource -Database $ctx.DatabaseName -User $SqlUser -Password $SqlPassword -WindowsAuth:$provider.WindowsAuth
            }

            # ---- 3b. import gate -------------------------------------------
            Write-Log 'Running the import gate (GATE-01..GATE-10)'
            $gate = Invoke-GateChecks -Provider $provider -Fixes $ctx.Fixes
            $ctx.Gate = $gate
            $ctx.GateResults = @($gate.Results)
            $ctx.GateVerdict = Get-GateVerdict -Results $gate.Results
            Write-Log "Gate verdict: $($ctx.GateVerdict)"
            foreach ($g in $gate.Results) {
                if ($g.status -ne 'pass') { Write-Log ("  {0} [{1}] {2}" -f $g.id, $g.status, $g.title) 'WARN' }
            }

            # ---- 4. export -------------------------------------------------
            $tables = @(Get-ProviderTables -Provider $provider)
            Write-Log "Found $($tables.Count) tables"

            # ---- 3c. the big table decision ---------------------------------
            # One table can be most of the pharmacy's rows (Item_Daily_Stock is 83%).
            # Count first, then let the person decide whether to wait for it, and say
            # in the manifest exactly what was left out.
            $rowCounts = @{}
            $countSw = [System.Diagnostics.Stopwatch]::StartNew()
            foreach ($t in $tables) {
                try {
                    $rowCounts[$t.Name] = [int64](Get-SqlScalar -Provider $provider -Query ("SELECT COUNT_BIG(*) FROM [$($t.Schema)].[$($t.Name)]") -Timeout 600)
                } catch { $rowCounts[$t.Name] = -1 }
            }
            $countSw.Stop()
            $totalKnown = 0
            foreach ($k in $rowCounts.Keys) { if ($rowCounts[$k] -gt 0) { $totalKnown += $rowCounts[$k] } }
            Write-Log ("Counted {0} tables in {1:N1}s: {2:N0} rows in total" -f $tables.Count, $countSw.Elapsed.TotalSeconds, $totalKnown)
            $ctx.TableRowCounts = $rowCounts

            if (-not $SkipTable -and $SkipTablesOverRows -le 0) {
                $bigOnes = @($tables | Where-Object { $rowCounts[$_.Name] -ge 1500000 } | Sort-Object -Property @{ Expression = { $rowCounts[$_.Name] } } -Descending)
                if ($bigOnes.Count -gt 0) {
                    $desc = ($bigOnes | ForEach-Object { "$($_.Name) ($('{0:N0}' -f $rowCounts[$_.Name]) صف)" }) -join ' · '
                    $canAsk = (-not $NoGui) -and $script:IsWin
                    if ($canAsk) { try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop } catch { $canAsk = $false } }
                    if ($canAsk) {
                        $answer = [System.Windows.Forms.MessageBox]::Show(
                            ("فيه جداول كبيرة: $desc`n`nتحب تستناهم وتصدّرهم؟`n`nلو قلت «لأ» هيتم استثناؤهم، والتقرير هيقول إنهم اتستثنوا."),
                            'الميديكال كيت - الجداول الكبيرة',
                            [System.Windows.Forms.MessageBoxButtons]::YesNo,
                            [System.Windows.Forms.MessageBoxIcon]::Question)
                        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) {
                            $SkipTable = @($bigOnes | ForEach-Object { $_.Name })
                            Write-Log ("User chose to skip: " + ($SkipTable -join ', ')) 'WARN'
                        }
                    } else {
                        Write-Log ("Big tables in this backup: $desc (use -SkipTable <name> to leave them out)") 'WARN'
                    }
                }
            }
            $index = New-Object System.Collections.ArrayList
            $total = 0
            $n = 0
            $skipped = New-Object System.Collections.ArrayList
            foreach ($t in $tables) {
                $n++
                # The biggest table is 83% of the pharmacy's rows; a screen that sits
                # still on it looks broken. Every table announces itself before it starts.
                Write-Log ("[{0}/{1}] {2}" -f $n, $tables.Count, $t.Name)
                try { Write-Progress -Activity 'Exporting tables' -Status ("{0}/{1} {2}" -f $n, $tables.Count, $t.Name) -PercentComplete ([int](100 * $n / [Math]::Max(1, $tables.Count))) } catch { }

                $skipReason = ''
                if ($SkipTable -contains $t.Name) { $skipReason = 'مستثنى بطلب من المستخدم (SkipTable)' }
                elseif ($SkipTablesOverRows -gt 0) {
                    try {
                        $rowCount = [int64](Get-SqlScalar -Provider $provider -Query ("SELECT COUNT_BIG(*) FROM [$($t.Schema)].[$($t.Name)]") -Timeout 600)
                        if ($rowCount -gt $SkipTablesOverRows) { $skipReason = ("أكبر من الحد ({0:N0} صف > {1:N0})" -f $rowCount, $SkipTablesOverRows) }
                    } catch { }
                }
                if ($skipReason) {
                    [void]$skipped.Add([pscustomobject]@{ Table = $t.Name; Reason = $skipReason })
                    Write-Log ("  SKIPPED {0}: {1}" -f $t.Name, $skipReason) 'WARN'
                    [void]$ctx.Warnings.Add("الجدول $($t.Name) اتستثنى من التصدير: $skipReason")
                    continue
                }
                $cols = @(Get-ProviderColumns -Provider $provider -Schema $t.Schema -Table $t.Name)
                $domain = Resolve-TableDomain -TableName $t.Name -Columns $cols
                $folder = Join-Path $OutDir $domain.Folder
                if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }

                $decodeMap = @{}
                $sample = Get-ProviderTableSample -Provider $provider -Schema $t.Schema -Table $t.Name -Limit 40
                for ($ci = 0; $ci -lt $sample.Columns.Count; $ci++) {
                    $colName = [string]$sample.Columns[$ci]
                    $vals = @($sample.Rows | ForEach-Object { $_[$ci] } | Where-Object { $_ -is [string] -and -not [string]::IsNullOrWhiteSpace($_) })
                    if ($vals.Count -eq 0) { continue }
                    $res = Resolve-TextColumnStrategy -Samples $vals
                    if ($res.Strategy -ne 'as-is') {
                        $decodeMap[$colName] = $res.Strategy
                        if ($ctx.ArabicStrategy -eq 'as-is') { $ctx.ArabicStrategy = $res.Strategy }
                        $ctx.ArabicColumns = @($ctx.ArabicColumns) + @("$($t.Name).$colName -> $($res.Strategy) ($($res.Evidence))")
                    }
                }

                $baseName = if ($t.Schema -and $t.Schema -ne 'dbo') { "$($t.Schema).$($t.Name)" } else { $t.Name }
                $file = Join-Path $folder ((New-SafeFileName $baseName) + '.csv')
                $rows = 0
                try {
                    $rows = Export-TableToCsv -Provider $provider -Schema $t.Schema -Table $t.Name -Columns $cols -Path $file -DecodeMap $decodeMap
                } catch {
                    [void]$ctx.Warnings.Add("Table $($t.Name) could not be exported: $($_.Exception.Message)")
                    Write-Log "FAILED $($t.Name): $($_.Exception.Message)" 'WARN'
                }
                $total = $total + $rows
                if ($rows -eq 0) { [void]$ctx.Warnings.Add("Table $($t.Name) is empty in this backup.") }
                [void]$index.Add([pscustomobject]@{
                    Table = $t.Name; Folder = $domain.Folder; File = $file
                    Rows = $rows; Columns = $cols.Count; Reason = $domain.Reason
                })
                Write-Log ("{0,-28} {1,8} rows -> {2}" -f $t.Name, $rows, $domain.Folder)
            }
            try { Write-Progress -Activity 'Exporting tables' -Completed } catch { }

            $ctx.Tables = $tables
            $ctx.SkippedTables = @($skipped)
            $ctx.TotalRows = $total
            $ctx.TableIndex = @($index)
            $ctx.DomainSummary = @(Get-DomainSummary -TableIndex $index)

            $idxRows = New-Object System.Collections.ArrayList
            foreach ($r in $index) { [void]$idxRows.Add(@($r.Table, $r.Folder, $r.File, $r.Rows, $r.Columns, $r.Reason)) }
            Write-CsvFile -Path (Join-Path $OutDir 'فهرس-الجداول.csv') `
                -Columns @('الجدول', 'المجلد', 'الملف', 'الصفوف', 'الأعمدة', 'السبب') `
                -Rows @($idxRows)

            # ---- 4b. gate outputs -----------------------------------------
            [void](Write-GateResults -Results $ctx.GateResults -OutDir $OutDir -SourceKind $(if ($Simulate) { 'fixture' } else { 'sql' }) `
                -Instance $ctx.Instance -DatabaseName $ctx.DatabaseName -Verdict $ctx.GateVerdict -Force:$Force)
            [void](Write-GateFolder -Results $ctx.GateResults -OutDir $OutDir -Verdict $ctx.GateVerdict -Force:$Force)
            if ((Test-GateClearsImport $ctx.GateVerdict) -or $Force) {
                $bundle = New-ImportBundle -OutDir $OutDir -Index @($index) -Gate $ctx.Gate -Force:$Force
                $ctx.ImportWritten = $true
                $ctx.ImportNote = $bundle.Note
                Write-Log "Import folder: $($bundle.Files) files"
            } else {
                $ctx.ImportNote = 'البوابة منعت تكوين مجلد import: ' + $ctx.GateVerdict + '. كل الملفات موجودة للتشخيص، بس مفيش ملف استيراد.'
                Write-Log "Import folder NOT written: the gate did not clear it ($($ctx.GateVerdict))." 'WARN'
            }

            if (-not $Simulate -and -not $KeepDatabase) {
                $drop = Drop-TempDatabase -Provider $provider -DatabaseName $ctx.DatabaseName
                if ($drop.Dropped) {
                    Write-Log "Dropped the temporary database $($ctx.DatabaseName) (verified: DB_ID is gone)"
                } else {
                    Write-Log "Could not drop the temporary database $($ctx.DatabaseName) after $($drop.Attempts) attempts: $($drop.Error)" 'WARN'
                    [void]$ctx.Warnings.Add("قاعدة العمل المؤقتة $($ctx.DatabaseName) لسه موجودة على SQL Server — امسحها بإيدك من Management Studio لما تخلص، أو ادي الأداة صلاحية تانية.")
                }
            }
        }

        # ---- 5. reports ---------------------------------------------------
        $files = @(Get-ChildItem -LiteralPath $OutDir -Recurse -File -ErrorAction SilentlyContinue)
        # the three files written below are part of the output too
        $ctx.OutputFiles = $files.Count + 3
        Write-Manifest -Context $ctx -Path (Join-Path $OutDir 'manifest.json')
        Write-ReportHtml -Context $ctx -Path (Join-Path $OutDir 'report.html')
        Write-ReadMeAr -Context $ctx -Path (Join-Path $OutDir 'اقرأني.txt')

        Write-Log ''
        Write-Log ("DONE: {0} tables, {1} rows, {2} files" -f $ctx.Tables.Count, $ctx.TotalRows, $ctx.OutputFiles)
        Write-Log "Output: $OutDir"
        foreach ($f in $ctx.Fixes) { Write-Log "  fixed: $f" }
        foreach ($w in $ctx.Warnings) { Write-Log "  check: $w" 'WARN' }
        if ($script:IsWin -and -not $NoGui) { try { Start-Process explorer.exe $OutDir } catch { } }
        return $ctx
    } catch {
        $stopAr = Get-StopText -ErrorRecord $_
        $stopEn = Get-StopText -ErrorRecord $_ -English
        Write-Log ("STOPPED: " + $stopAr) 'ERROR'
        Write-Log ("STOPPED (en): " + $stopEn) 'ERROR'
        if ($provider -and $ctx.DatabaseName -and -not $KeepDatabase) {
            try {
                $drop2 = Drop-TempDatabase -Provider $provider -DatabaseName $ctx.DatabaseName
                if ($drop2.Dropped) { Write-Log "Cleaned up the temporary database $($ctx.DatabaseName) after the stop" }
                else { Write-Log "Temporary database $($ctx.DatabaseName) is still there: $($drop2.Error)" 'WARN' }
            } catch { }
        }
        $ctx.Warnings = @($ctx.Warnings) + @("Stopped: $stopEn")
        try {
            Write-Manifest -Context $ctx -Path (Join-Path $OutDir 'manifest.json')
            Write-ReportHtml -Context $ctx -Path (Join-Path $OutDir 'report.html')
        } catch { }
        throw
    } finally {
        try { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}

# ---- entry ---------------------------------------------------------------
if ($SelfTest) {
    . (Join-Path $script:Here 'MedKit.SelfTest.ps1')
    $failed = Invoke-SelfTest
    if ($failed -gt 0) { exit 1 } else { exit 0 }
}

if ($ScanDevice) {
    $report = Get-DeviceRequirements -AppRoot $script:Here
    Write-Host ''
    Write-Host (Format-DeviceRequirements -Report $report)
    Write-Host ''
    if (-not $script:ConsoleLatinOnly) {
        foreach ($i in $report.Items) { Write-Host ("    {0}: {1}" -f $i.Name, $i.Detail) }
    }
    if ($OutDir) {
        if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
        $jsonPath = Join-Path $OutDir 'device-requirements.json'
        $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
        Write-Host "Wrote: $jsonPath"
    }
    exit 0
}

if ($DnDiag) {
    $diag = Invoke-DnDiagnostics -Root $DnRoot -InstalledVersion $InstalledVersion -CandidateVersion $CandidateVersion
    Write-Host ''
    Write-Host "Data folder : $($diag.DataDir)"
    Write-Host "Device id   : $($diag.DeviceId)"
    Write-Host "Owner names : $($diag.OwnerCandidates -join ', ')"
    foreach ($e in $diag.Evidence) { Write-Host "  evidence: $e" }
    foreach ($n in $diag.Notes) { Write-Host "  note: $n" }
    if ($diag.VersionAdvice) { Write-Host "Version     : $($diag.VersionAdvice)" }
    if ($OutDir) {
        if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
        $p = New-DnPasswordRequest -Diag $diag -OutPath (Join-Path $OutDir 'password-request.json')
        Write-Host "Wrote: $p"
    }
    exit 0
}

try {
    Invoke-MedKit -InputPath $InputPath -OutDir $OutDir -Fixture $Fixture `
        -SqlInstance $SqlInstance -SqlUser $SqlUser -SqlPassword $SqlPassword `
        -Simulate:$Simulate -FilesOnly:$FilesOnly -NoGui:$NoGui -KeepDatabase:$KeepDatabase -SkipTable $SkipTable -SkipTablesOverRows $SkipTablesOverRows -Force:$Force | Out-Null
    exit 0
} catch {
    Write-Host ''
    $stopAr = Get-StopText -ErrorRecord $_
    $stopEn = Get-StopText -ErrorRecord $_ -English
    if ($script:ConsoleLatinOnly) {
        Write-Host 'Med Kit stopped before finishing.' -ForegroundColor Red
        Write-Host ("Reason: " + $stopEn) -ForegroundColor Red
    } else {
        Write-Host 'الميديكال كيت وقف قبل ما يخلص.' -ForegroundColor Red
        Write-Host ("السبب: " + $stopAr) -ForegroundColor Red
    }
    Write-Host 'التفاصيل الكاملة في medkit.log جنب الناتج، والتقرير اتكتب برضه.'
    if ($OutDir) { Write-Host "المجلد: $OutDir" }
    exit 2
}
